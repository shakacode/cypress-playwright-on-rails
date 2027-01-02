# frozen_string_literal: true

require 'json'
require 'net/http'
require 'socket'
require 'uri'
require 'cypress_on_rails/configuration'

# Diagnoses a host Rails/Rack application's CypressOnRails setup.
# Runs inside `bin/rails cypress_on_rails:doctor` or standalone without Rails.
class CypressOnRails::Doctor
  AUTO_DETECT = Object.new.freeze
  ICONS = { ok: '✅', warn: '⚠️', fail: '❌' }.freeze
  CONFIG_EXTENSIONS = %w[js ts mjs cjs mts cts].freeze

  Result = Struct.new(:id, :name, :status, :message, :fix, :details, keyword_init: true) do
    def ok? = status == :ok
    def warn? = status == :warn
    def fail? = status == :fail
    def icon = ICONS.fetch(status)

    def to_h
      { id: id.to_s, name: name, status: status.to_s, message: message, fix: fix, details: details || {} }
    end
  end

  def self.json_output?(argv: ARGV, env: ENV, format: nil)
    %w[json --json].include?(format.to_s.strip.downcase) ||
      %w[1 true yes].include?(env['DOCTOR_JSON'].to_s.strip.downcase) ||
      Array(argv).include?('--json')
  end

  def self.strip_ruby_comment(line)
    result = +''
    quote = nil
    escaped = false
    line.each_char do |char|
      if escaped
        result << char
        escaped = false
      elsif quote
        result << char
        if char == '\\' && quote == '"' then escaped = true
        elsif char == quote then quote = nil
        end
      elsif char == '#'
        break
      else
        quote = char if ['"', "'"].include?(char)
        result << char
      end
    end
    result
  end

  def self.first_line(text)
    text.to_s.lines.first.to_s.strip
  end

  def self.path_within_root?(path, root)
    expanded = File.expand_path(path)
    expanded_root = File.expand_path(root)
    expanded == expanded_root || expanded.start_with?("#{expanded_root}#{File::SEPARATOR}")
  end

  def self.relative_subpath(path, base)
    expanded = File.expand_path(path)
    expanded_base = File.expand_path(base)
    return '' if expanded == expanded_base

    prefix = "#{expanded_base}#{File::SEPARATOR}"
    expanded.start_with?(prefix) ? expanded.delete_prefix(prefix) : expanded
  end

  def self.display_path(path, root)
    return path unless path_within_root?(path, root)

    rel = relative_subpath(path, root)
    rel.empty? ? '.' : rel
  end

  # Scans E2E framework directories inside an install folder for active VCR usage,
  # distinguishing explicit insert/eject endpoint calls, generated example files,
  # and generic E2E VCR support references.
  class VcrScanner
    SCAN_EXTENSIONS = %w[.js .jsx .ts .tsx .mjs .cjs].freeze
    SKIP_DIRS = %w[
      node_modules fixtures vcr_cassettes videos screenshots downloads
      playwright-report test-results .git vendor tmp log storage public
    ].freeze
    E2E_SUBDIRS = %w[cypress playwright e2e].freeze

    INSERT_EJECT_PATTERN = %r{
      \.vcr_(?:insert|eject)_cassette\b |
      \bappVcr(?:Insert|Eject)Cassette\s*\( |
      /__e2e__/vcr/(?:insert|eject) | /__cypress__/vcr/(?:insert|eject)
    }x

    GENERIC_VCR_PATTERN = %r{
      cypress-on-rails/support(?:/index)?
    }x

    JS_COMMENT_OR_STRING = %r{
      "(?:\\.|[^"\\\n])*" |
      '(?:\\.|[^'\\\n])*' |
      `(?:\\.|[^`\\])*` |
      /\*.*?\*/ |
      //[^\n]*
    }mx

    def initialize(install_path:, app_root:)
      @install_path = install_path
      @app_root = app_root
    end

    def scan
      found = { insert_eject: [], generic: [], example_insert_eject: [] }
      return found unless @install_path && Dir.exist?(@install_path)

      scan_roots.each { |root| walk(root, found) }
      found.transform_values { |list| list.uniq.sort }
    end

    private

    # Scan only E2E framework subdirectories so unit-test helpers (e.g. test/test_helper.rb,
    # spec/spec_helper.rb) and direct Ruby VCR helpers under app_commands/ are never misclassified.
    def scan_roots
      return [@install_path] if %w[cypress playwright].include?(File.basename(@install_path))

      E2E_SUBDIRS.map { |dir| File.join(@install_path, dir) }.select { |dir| Dir.exist?(dir) }
    end

    def walk(dir, found)
      Dir.children(dir).sort.each do |entry|
        full = File.join(dir, entry)
        next if File.symlink?(full)

        if File.directory?(full)
          walk(full, found) unless SKIP_DIRS.include?(entry)
        elsif File.file?(full) && scannable?(full)
          classify(full, found)
        end
      end
    rescue SystemCallError
      nil
    end

    def scannable?(path)
      return false unless SCAN_EXTENSIONS.include?(File.extname(path).downcase)

      rel = CypressOnRails::Doctor.relative_subpath(path, @install_path)
      !%r{\A(?:playwright/)?support/on-rails\.[jt]sx?\z}i.match?(rel)
    end

    def generated_vcr_example?(path)
      rel = CypressOnRails::Doctor.relative_subpath(path, @install_path)
      %r{\A(?:(?:cypress|playwright)/)?e2e/rails_examples/using_vcr\.(?:cy|spec)\.[jt]s\z}i.match?(rel)
    end

    def classify(path, found)
      stripped = strip_comments(File.read(path, encoding: 'UTF-8').scrub(''))
      shown = CypressOnRails::Doctor.display_path(path, @app_root)
      if INSERT_EJECT_PATTERN.match?(stripped)
        bucket = generated_vcr_example?(path) ? :example_insert_eject : :insert_eject
        found[bucket] << shown
      elsif GENERIC_VCR_PATTERN.match?(stripped)
        found[:generic] << shown
      end
    rescue SystemCallError
      nil
    end

    def strip_comments(content)
      content.gsub(JS_COMMENT_OR_STRING) { |token| token.start_with?('//', '/*') ? '' : token }
    end
  end

  # Evaluates VCR middleware configuration consistency against detected VCR usage.
  class VcrChecker
    def initialize(doctor:, app_root:, configuration:, env:, **context)
      @doctor = doctor
      @app_root = app_root
      @configuration = configuration
      @env = env
      @install_path = context[:install_path]
      @rails_env = context[:rails_env]
      @middleware_stack = context[:middleware_stack]
      @boot_error = context[:boot_error]
    end

    def call
      use_insert = ![nil, false].include?(@configuration.use_vcr_middleware?)
      use_cassette = ![nil, false].include?(@configuration.use_vcr_use_cassette_middleware?)
      scanned = VcrScanner.new(install_path: @install_path, app_root: @app_root).scan
      usage_files = (scanned[:insert_eject] + scanned[:generic]).uniq.sort
      details = {
        use_vcr_middleware: use_insert, use_vcr_use_cassette_middleware: use_cassette,
        usage_files: usage_files, insert_eject_files: scanned[:insert_eject],
        example_files: scanned[:example_insert_eject]
      }

      return both_middlewares_failure(details) if use_insert && use_cassette
      return boot_blocked_warning(details) if @boot_error
      return result(:ok, 'VCR middleware is disabled in production', details: details) if @rails_env == 'production' && !use_insert && !use_cassette
      return insert_eject_mismatch(details, scanned[:insert_eject], use_cassette) if scanned[:insert_eject].any? && !use_insert
      return missing_generic_vcr(details, scanned[:generic]) if scanned[:generic].any? && !use_insert && !use_cassette

      if use_insert || use_cassette
        unmounted = unmounted_middleware_warning(details, use_insert)
        return unmounted if unmounted
      end

      examples = scanned[:example_insert_eject]
      return generated_example_warning(details, examples, use_cassette: use_cassette) if examples.any? && !use_insert
      return enabled_result(details, use_insert) if use_insert || use_cassette

      result(:ok, 'No VCR usage detected; VCR middleware disabled', details: details)
    end

    private

    def result(status, message, fix: nil, details: {})
      Result.new(id: :vcr, name: 'VCR consistency', status: status, message: message, fix: fix, details: details)
    end

    def boot_blocked_warning(details)
      result(:warn, 'Not verified: Rails failed to boot before configuration completed',
             fix: 'Fix the boot error reported above and re-run `RAILS_ENV=test bin/rails cypress_on_rails:doctor`.',
             details: details.merge(boot_error: @boot_error.class.name))
    end

    def generated_example_warning(details, example_files, use_cassette: false)
      fix = if use_cassette
              'Remove the unused example file, or replace `c.use_vcr_use_cassette_middleware` with ' \
                '`c.use_vcr_middleware = !Rails.env.production?` in config/initializers/cypress_on_rails.rb.'
            else
              'Remove the unused example file or enable `c.use_vcr_middleware = !Rails.env.production?` ' \
                'in config/initializers/cypress_on_rails.rb.'
            end
      result(:warn,
             "Generated VCR example #{format_files(example_files)} calls VCR commands while " \
             'use_vcr_middleware is disabled',
             fix: fix, details: details)
    end

    def both_middlewares_failure(details)
      result(:fail,
             'Both use_vcr_middleware and use_vcr_use_cassette_middleware are enabled (Railtie raises at boot)',
             fix: 'Enable only one in config/initializers/cypress_on_rails.rb: ' \
                  '`c.use_vcr_middleware = !Rails.env.production?` OR ' \
                  '`c.use_vcr_use_cassette_middleware = !Rails.env.production?`.',
             details: details)
    end

    def insert_eject_mismatch(details, files, use_cassette)
      sample = format_files(files)
      if use_cassette
        return result(:fail,
                      "VCR insert/eject usage found in #{sample}, but use_vcr_use_cassette_middleware does not " \
                      'expose insert/eject endpoints',
                      fix: 'Replace `c.use_vcr_use_cassette_middleware` with `c.use_vcr_middleware = ' \
                           '!Rails.env.production?` in config/initializers/cypress_on_rails.rb.',
                      details: details)
      end

      gates = matching_env_gates(%w[use_vcr_middleware])
      return env_gated_warning(details, sample, 'use_vcr_middleware', gates) if gates.any?

      result(:fail,
             "VCR insert/eject usage found in #{sample}, but use_vcr_middleware is not enabled",
             fix: 'Add `c.use_vcr_middleware = !Rails.env.production?` to config/initializers/cypress_on_rails.rb.',
             details: details)
    end

    def missing_generic_vcr(details, files)
      sample = format_files(files)
      gates = matching_env_gates(%w[use_vcr_middleware use_vcr_use_cassette_middleware])
      return env_gated_warning(details, sample, 'VCR middleware', gates) if gates.any?

      result(:fail,
             "VCR usage found in #{sample}, but neither VCR middleware is enabled",
             fix: 'Add `c.use_vcr_middleware = !Rails.env.production?` (or ' \
                  '`c.use_vcr_use_cassette_middleware = !Rails.env.production?` for automatic request wrapping) ' \
                  'to config/initializers/cypress_on_rails.rb.',
             details: details)
    end

    def env_gated_warning(details, sample, label, gates)
      result(:warn,
             "VCR usage found in #{sample}; #{label} is conditionally gated in " \
             "config/initializers/cypress_on_rails.rb and inactive in the current environment (#{@rails_env})",
             fix: "Re-run with `#{rerun_command(gates)}` to verify the active test-server environment.",
             details: details.merge(gated_on_env: true))
    end

    def rerun_command(gates)
      parts = []
      parts << 'CYPRESS=1' if gates.include?(:cypress)
      parts << 'RAILS_ENV=test'
      "#{parts.join(' ')} bin/rails cypress_on_rails:doctor"
    end

    def matching_env_gates(option_names)
      path = File.join(@app_root, 'config', 'initializers', 'cypress_on_rails.rb')
      return [] unless File.file?(path)

      configured = configured_env_gates(path, option_names)
      cypress_inactive = configured.include?(:cypress) && @env['CYPRESS'].to_s.strip.empty?
      env_inactive = configured.include?(:test_env) && @rails_env != 'test'
      return [] unless cypress_inactive || env_inactive

      configured
    rescue SystemCallError
      []
    end

    def configured_env_gates(path, option_names)
      gates = []
      opts = option_names.join('|')
      File.read(path, encoding: 'UTF-8').each_line do |line|
        code = CypressOnRails::Doctor.strip_ruby_comment(line)
        gates << :cypress if /\b(?:#{opts})\s*=.*ENV(?:\[|\.fetch\()\s*['"]CYPRESS['"]/.match?(code)
        gates << :test_env if /\b(?:#{opts})\s*=.*Rails\.env\.test\?/.match?(code)
      end
      gates.uniq
    end

    def unmounted_middleware_warning(details, use_insert)
      option = use_insert ? 'use_vcr_middleware' : 'use_vcr_use_cassette_middleware'
      klass = use_insert ? 'CypressOnRails::Vcr::InsertEjectMiddleware' : 'CypressOnRails::Vcr::UseCassetteMiddleware'
      return nil if @boot_error || !@middleware_stack || @rails_env == 'production'
      return nil if @doctor.middleware_mounted?(@middleware_stack, klass)

      result(:warn,
             "#{option} is enabled, but #{klass} is not mounted in Rails.application.middleware",
             fix: 'Restart the Rails server after enabling VCR middleware in ' \
                  'config/initializers/cypress_on_rails.rb.',
             details: details)
    end

    def enabled_result(details, use_insert)
      option = use_insert ? 'use_vcr_middleware' : 'use_vcr_use_cassette_middleware'
      result(:ok, "VCR middleware configured (#{option})", details: details)
    end

    def format_files(files)
      files.size <= 3 ? files.join(', ') : "#{files.first(3).join(', ')} (+#{files.size - 3} more)"
    end
  end

  # Checks Rails boot status, bin/rails, server port availability, and readiness on occupied ports.
  class ServerChecker
    def initialize(app_root:, configuration:, env:, probes:, boot_error: nil)
      @app_root = app_root
      @configuration = configuration
      @env = env
      @probes = probes
      @boot_error = boot_error
    end

    def call
      return boot_error_result if @boot_error

      bin_status, bin_warning = check_bin_rails
      return bin_warning if bin_status == :fail

      host = server_host
      return invalid_host_result(@configuration.server_host) if host.strip.empty?

      raw_port, source = configured_server_port
      path = server_readiness_path
      return invalid_readiness_path_result(host, path) unless path.start_with?('/')
      return invalid_readiness_timeout_result(host) if invalid_readiness_timeout?

      uri_error = validate_readiness_uri(host, path)
      return uri_error if uri_error

      port_result = if raw_port.nil?
                      check_ephemeral_port(host, path)
                    else
                      port = parse_port(raw_port)
                      port ? check_configured_port(host, port, source, path) : invalid_port_result(host, raw_port, source)
                    end
      return port_result unless bin_warning && port_result.ok?

      bin_warning
    end

    private

    def result(status, message, fix: nil, details: {})
      Result.new(id: :server, name: 'Server bootability', status: status, message: message, fix: fix, details: details)
    end

    def boot_error_result
      result(:fail,
             "Rails application failed to boot: #{@boot_error.class}: " \
             "#{CypressOnRails::Doctor.first_line(@boot_error.message)}",
             fix: 'Fix the Rails initialization error before starting the test server.',
             details: { boot_error: @boot_error.class.name })
    end

    def check_bin_rails
      bin_rails = File.join(@app_root, 'bin', 'rails')
      shown = CypressOnRails::Doctor.display_path(bin_rails, @app_root)
      if File.file?(bin_rails)
        return [:ok, nil] if File.executable?(bin_rails)

        return [:fail, result(:fail, 'bin/rails is not executable',
                              fix: 'Run `chmod +x bin/rails`.', details: { bin_rails: shown })]
      end

      if bundler_fallback_available?
        return [:warn, result(:warn, 'bin/rails not found; managed server will fall back to `bundle exec rails`',
                              fix: 'Generate Rails binstubs with `bundle exec rails app:update:bin`.',
                              details: { bin_rails: shown, fallback: 'bundle exec rails' })]
      end

      [:fail, result(:fail, 'bin/rails not found and `bundle` fallback is unavailable',
                     fix: 'Generate Rails binstubs with `bundle exec rails app:update:bin`.',
                     details: { bin_rails: shown })]
    end

    def bundler_fallback_available?
      return false unless File.file?(File.join(@app_root, 'Gemfile'))

      @env['PATH'].to_s.split(File::PATH_SEPARATOR).any? do |dir|
        next false if dir.empty?

        candidate = File.join(dir, 'bundle')
        File.file?(candidate) && File.executable?(candidate)
      end
    end

    def invalid_host_result(host)
      result(:fail, "Configured server_host #{host.inspect} is blank",
             fix: 'Set `c.server_host` (or `CYPRESS_RAILS_HOST`) to a non-empty host such as `localhost`.',
             details: { host: host })
    end

    def invalid_readiness_path_result(host, path)
      result(:fail, "Configured server_readiness_path #{path.inspect} must start with '/'",
             fix: 'Set `c.server_readiness_path` (or `CYPRESS_RAILS_READINESS_PATH`) to a leading-slash path like `/`.',
             details: { host: host, readiness_path: path })
    end

    def invalid_readiness_timeout_result(host)
      raw = @configuration.server_readiness_timeout
      result(:fail, "Configured server_readiness_timeout #{raw.inspect} must be a positive number",
             fix: 'Set `c.server_readiness_timeout` (or `CYPRESS_RAILS_READINESS_TIMEOUT`) to a positive number of seconds.',
             details: { host: host, readiness_timeout: raw })
    end

    def validate_readiness_uri(host, path)
      URI("http://#{host}:80#{path}")
      nil
    rescue URI::InvalidURIError => e
      result(:fail,
             "Configured server_host #{host.inspect} and server_readiness_path #{path.inspect} form an invalid URI " \
             "(#{CypressOnRails::Doctor.first_line(e.message)})",
             fix: 'Use a valid hostname or IPv4 address for `c.server_host` and a URI-safe `c.server_readiness_path`.',
             details: { host: host, readiness_path: path })
    end

    def invalid_port_result(host, raw_port, source)
      result(:fail, "Configured server port #{raw_port.inspect} (from #{source}) is invalid",
             fix: 'Set `c.server_port` or `CYPRESS_RAILS_PORT` to an integer between 1 and 65535.',
             details: { host: host, port: raw_port, port_source: source })
    end

    def check_ephemeral_port(host, path)
      status, error = probe_port(host, 0)
      details = { host: host, port: nil, port_source: 'auto', readiness_path: path }
      if status == :free
        return result(:ok, 'bin/rails present; port is auto-selected on boot (ephemeral port available)',
                      details: details)
      end

      result(:fail, "bin/rails present, but unable to bind an ephemeral port on #{host} (#{error})",
             fix: 'Check local network permissions or set `CYPRESS_RAILS_PORT` to a known free port.',
             details: details)
    end

    def check_configured_port(host, port, source, path)
      status, error = probe_port(host, port)
      details = { host: host, port: port, port_source: source, readiness_path: path, port_status: status.to_s }
      case status
      when :free
        result(:ok, "bin/rails present; port #{port} on #{host} (#{source}) is free", details: details)
      when :in_use
        check_occupied_port_readiness(host, port, path, details)
      else
        result(:fail, "Cannot bind port #{port} on #{host}: #{error}",
               fix: 'Choose an unprivileged free port via `c.server_port` or `CYPRESS_RAILS_PORT`.', details: details)
      end
    end

    def check_occupied_port_readiness(host, port, path, details)
      readiness = probe_readiness(host, port, path)
      if readiness[:ok]
        result(:warn,
               "Port #{port} on #{host} is already in use (readiness path #{path} responded HTTP #{readiness[:code]}); " \
               'managed `cypress:run`/`playwright:run` cannot bind an occupied port',
               fix: "Stop the process on port #{port} or set `CYPRESS_RAILS_PORT` to a free port for managed server " \
                    'tasks (or keep as-is if using a manually started Rails server).',
               details: details.merge(readiness_code: readiness[:code]))
      else
        result(:fail, "Port #{port} on #{host} is in use, and readiness path #{path} failed (#{readiness[:error]})",
               fix: "Stop the process on port #{port}, set `CYPRESS_RAILS_PORT` to a free port, or update " \
                    "`c.server_readiness_path` (currently #{path.inspect}).",
               details: details.merge(readiness_code: readiness[:code], readiness_error: readiness[:error]))
      end
    end

    def probe_port(host, port)
      outcome = @probes[:port_checker] ? @probes[:port_checker].call(host, port) : default_port_status(host, port)
      outcome.is_a?(Array) ? outcome : [outcome, nil]
    end

    def default_port_status(host, port)
      bind_host = %w[localhost 0.0.0.0 ::].include?(host) ? '127.0.0.1' : host
      return bind_check(bind_host, 0) if port.zero?

      begin
        Socket.tcp(host, port, connect_timeout: 0.5).close
        return :in_use
      rescue Errno::ECONNREFUSED, Errno::EADDRNOTAVAIL
        # Nothing listening yet (or IPv6 loopback unavailable); confirm the port can be bound.
      rescue SystemCallError, SocketError => e
        return [:error, "#{e.class}: #{e.message}"]
      end

      bind_check(bind_host, port)
    end

    def bind_check(host, port)
      TCPServer.new(host, port).close
      :free
    rescue Errno::EADDRINUSE
      :in_use
    rescue SystemCallError, SocketError => e
      [:error, "#{e.class}: #{e.message}"]
    end

    # Match CypressOnRails::Server#server_responding? by building URI directly
    # from server_readiness_path and requesting uri.path.
    def probe_readiness(host, port, path)
      return @probes[:http_checker].call(host, port, path) if @probes[:http_checker]

      timeout = server_readiness_timeout
      uri = URI("http://#{host}:#{port}#{path}")
      response = Net::HTTP.start(uri.host, uri.port, open_timeout: timeout, read_timeout: timeout) do |http|
        http.get(uri.path)
      end
      code = response.code.to_i
      (200..399).cover?(code) ? { ok: true, code: code } : { ok: false, code: code, error: "HTTP #{code}" }
    rescue StandardError => e
      { ok: false, code: nil, error: "#{e.class}: #{CypressOnRails::Doctor.first_line(e.message)}" }
    end

    def server_host
      @configuration.server_host.to_s
    end

    def configured_server_port
      return [@configuration.server_port, 'config.server_port'] unless @configuration.server_port.nil?

      [nil, 'auto']
    end

    def server_readiness_path
      @configuration.server_readiness_path.nil? ? '/' : @configuration.server_readiness_path.to_s
    end

    def invalid_readiness_timeout?
      raw = @configuration.server_readiness_timeout
      return false if raw.nil?

      value = parse_positive_number(raw)
      value.nil?
    end

    def server_readiness_timeout
      parse_positive_number(@configuration.server_readiness_timeout) || 5
    end

    def parse_positive_number(raw)
      return nil unless raw.is_a?(Numeric)

      value = raw.to_f
      value.finite? && value.positive? ? raw : nil
    end

    def parse_port(value)
      return nil unless /\A\d+\z/.match?(value.to_s.strip)

      port = value.to_i
      (1..65_535).cover?(port) ? port : nil
    end
  end

  # Locates package.json and checks cypress/playwright binary presence and installed package metadata.
  class FrameworkChecker
    FRAMEWORK_PACKAGES = { cypress: %w[cypress], playwright: %w[@playwright/test playwright] }.freeze

    def initialize(app_root:, install_path:, env:)
      @app_root = app_root
      @install_path = install_path
      @env = env
    end

    def call
      candidates = package_json_candidates
      if candidates.empty?
        return result(:fail, 'No package.json found in install_folder or project root',
                      fix: 'Create package.json and install Cypress or Playwright ' \
                           '(`yarn add --dev cypress` or `yarn add --dev @playwright/test playwright`).')
      end

      parsed = locate_framework_package_json(candidates)
      return parsed[:error] if parsed[:error]

      evaluate_declared_frameworks(parsed[:path], parsed[:frameworks])
    end

    private

    def result(status, message, fix: nil, details: {})
      Result.new(id: :framework, name: 'Framework presence', status: status, message: message, fix: fix,
                 details: details)
    end

    def package_json_candidates
      dirs = []
      if @install_path
        dirs << @install_path
        parent = File.dirname(@install_path)
        dirs << parent if CypressOnRails::Doctor.path_within_root?(parent, @app_root)
      end
      dirs << @app_root
      dirs.uniq.map { |dir| File.join(dir, 'package.json') }.select { |path| File.file?(path) }
    end

    def locate_framework_package_json(candidates)
      first_valid = nil
      candidates.each do |pkg_path|
        data = JSON.parse(File.read(pkg_path, encoding: 'UTF-8'))
        first_valid ||= pkg_path
        declared = declared_frameworks(package_dependencies(data))
        return { path: pkg_path, frameworks: declared } unless declared.empty?
      rescue JSON::ParserError, SystemCallError => e
        shown = CypressOnRails::Doctor.display_path(pkg_path, @app_root)
        return { error: result(:fail, "Could not parse #{shown}: #{CypressOnRails::Doctor.first_line(e.message)}",
                               fix: "Fix the JSON syntax error in #{shown}.", details: { package_json: shown }) }
      end

      shown = CypressOnRails::Doctor.display_path(first_valid, @app_root)
      { error: result(:fail, "Neither cypress nor playwright is listed in #{shown}",
                      fix: 'Install a framework: `yarn add --dev cypress` or `yarn add --dev @playwright/test playwright`.',
                      details: { package_json: shown }) }
    end

    def evaluate_declared_frameworks(pkg_path, declared)
      pkg_dir = File.dirname(pkg_path)
      resolved = []
      missing = []
      declared.each do |framework|
        info = resolve_framework_binary(framework, pkg_dir)
        info ? resolved << info : missing << framework.to_s
      end
      build_framework_result(pkg_path, pkg_dir, resolved, missing)
    end

    def build_framework_result(pkg_path, pkg_dir, resolved, missing)
      shown_pkg = CypressOnRails::Doctor.display_path(pkg_path, @app_root)
      shown_dir = CypressOnRails::Doctor.display_path(pkg_dir, @app_root)
      details = { package_json: shown_pkg, frameworks: resolved, missing: missing }

      if resolved.empty?
        if yarn_pnp_present?(pkg_dir)
          return result(:warn,
                        "#{missing.join(' and ')} declared in #{shown_pkg}; Yarn Plug'n'Play detected without " \
                        'node_modules/.bin',
                        fix: "Verify the binary with `yarn #{missing.first} --version` in #{shown_dir}.",
                        details: details.merge(yarn_pnp: true))
        end

        return result(:fail,
                      "#{missing.join(' and ')} declared in #{shown_pkg}, " \
                      'but binary not found in node_modules/.bin or PATH',
                      fix: "Run `yarn install` or `npm install` in #{shown_dir}.", details: details)
      end

      versions_text = resolved.map { |item| "#{item[:name]} #{item[:version] || 'version unknown'}" }.join(', ')
      missing_versions = resolved.select { |item| item[:version].nil? }
      return partial_framework_warning(versions_text, missing, missing_versions, shown_dir, details) if missing.any? || missing_versions.any?

      result(:ok, "Found #{versions_text} (from #{shown_pkg})", details: details)
    end

    def partial_framework_warning(versions_text, missing, missing_versions, shown_dir, details)
      notes = []
      notes << "binary not found for #{missing.join(', ')}" if missing.any?
      if missing_versions.any?
        names = missing_versions.map { |item| item[:name] }.join(', ')
        notes << "installed package metadata not found in node_modules for #{names}"
      end
      result(:warn, "Found #{versions_text}; #{notes.join('; ')}",
             fix: "Run `yarn install` or `npm install` in #{shown_dir} so node_modules matches package.json.",
             details: details)
    end

    def package_dependencies(data)
      return {} unless data.is_a?(Hash)

      %w[dependencies devDependencies optionalDependencies peerDependencies].each_with_object({}) do |section, acc|
        acc.merge!(data[section]) if data[section].is_a?(Hash)
      end
    end

    def declared_frameworks(deps)
      FRAMEWORK_PACKAGES.each_with_object([]) do |(framework, packages), found|
        found << framework if packages.any? { |pkg| deps.key?(pkg) }
      end
    end

    def resolve_framework_binary(framework, pkg_dir)
      bin_name = framework.to_s
      search_dirs = node_modules_search_dirs(pkg_dir)
      if (local_bin = find_local_bin(search_dirs, bin_name))
        bin_root = File.expand_path('../..', File.dirname(local_bin))
        version = read_installed_package_version([bin_root], FRAMEWORK_PACKAGES.fetch(framework))
        return { name: bin_name, version: version, binary: CypressOnRails::Doctor.display_path(local_bin, @app_root) }
      end

      path_bin = find_in_path(bin_name)
      return nil unless path_bin

      { name: bin_name, version: nil, binary: CypressOnRails::Doctor.display_path(path_bin, @app_root) }
    end

    def node_modules_search_dirs(pkg_dir)
      dirs = []
      [pkg_dir, @app_root].compact.uniq.each do |start|
        current = File.expand_path(start)
        loop do
          dirs << current
          parent = File.dirname(current)
          break if parent == current

          current = parent
        end
      end
      dirs.uniq
    end

    def yarn_pnp_present?(pkg_dir)
      node_modules_search_dirs(pkg_dir).any? do |dir|
        File.file?(File.join(dir, '.pnp.cjs')) || File.file?(File.join(dir, '.pnp.js'))
      end
    end

    def find_local_bin(search_dirs, bin_name)
      search_dirs.each do |dir|
        candidate = File.join(dir, 'node_modules', '.bin', bin_name)
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      nil
    end

    def find_in_path(bin_name)
      @env['PATH'].to_s.split(File::PATH_SEPARATOR).each do |dir|
        next if dir.empty?

        candidate = File.join(dir, bin_name)
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      nil
    end

    def read_installed_package_version(search_dirs, package_names)
      search_dirs.each do |dir|
        package_names.each do |pkg_name|
          pkg_json = File.join(dir, 'node_modules', pkg_name, 'package.json')
          next unless File.file?(pkg_json)

          version = JSON.parse(File.read(pkg_json, encoding: 'UTF-8'))['version']
          return version.to_s if version && !version.to_s.empty?
        rescue JSON::ParserError, SystemCallError
          next
        end
      end
      nil
    end
  end

  # Statically parses config/puma.rb (including multiline calls) for configured max threads.
  class PumaThreadsParser
    THREADS_PATTERNS = [/\Athreads\s*\((.+)\)\z/, /\Athreads\s+(.+)\z/].freeze
    ENV_FALLBACK_PATTERNS = [
      /\AENV\.fetch\(\s*['"]([^'"]+)['"]\s*,\s*(.+)\)\z/,
      /\AENV\.fetch\(\s*['"]([^'"]+)['"]\s*\)\s*\{\s*(.+?)\s*\}\z/,
      /\AENV\[\s*['"]([^'"]+)['"]\s*\]\s*\|\|\s*(.+)\z/
    ].freeze
    ENV_ONLY_PATTERNS = [
      /\AENV\.fetch\(\s*['"]([^'"]+)['"]\s*\)\z/,
      /\AENV\[\s*['"]([^'"]+)['"]\s*\]\z/
    ].freeze

    def initialize(env:)
      @env = env
    end

    def max_threads(content)
      vars = {}
      observed = []

      logical_statements(content).each do |line|
        if (assign = line.match(/\A([a-z_][a-zA-Z0-9_]*)\s*=\s*(.+)\z/))
          record_var_assignment(vars, assign[1], evaluate_int_expr(assign[2].strip, vars))
        elsif (args_str = extract_threads_args(line))
          evaluated = split_top_level_args(args_str).map { |arg| evaluate_int_expr(arg, vars) }
          observed << (evaluated.empty? ? :indeterminate : (evaluated.last || :indeterminate))
        elsif /\bthreads\b/.match?(line)
          observed << :indeterminate
        end
      end

      aggregate_observed_threads(observed)
    end

    private

    def record_var_assignment(vars, name, value)
      vars[name] = vars.key?(name) && vars[name] != value ? :indeterminate : value
    end

    def aggregate_observed_threads(observed)
      return nil if observed.empty?

      ints = observed.grep(Integer)
      return ints.max if ints.any? { |count| count > 1 }
      return :indeterminate if observed.include?(:indeterminate)

      ints.max
    end

    def logical_statements(content)
      statements = []
      buffer = +''
      depth = 0

      content.each_line do |raw_line|
        line = CypressOnRails::Doctor.strip_ruby_comment(raw_line).strip
        next if line.empty?

        continued_backslash = line.end_with?('\\')
        piece = continued_backslash ? line.chomp('\\').rstrip : line
        buffer << ' ' unless buffer.empty?
        buffer << piece
        depth = update_bracket_depth(piece, depth)

        next if depth.positive? || continued_backslash || piece.end_with?(',')

        statements << buffer
        buffer = +''
      end

      statements << buffer unless buffer.empty?
      statements
    end

    def update_bracket_depth(text, depth)
      quote = nil
      text.each_char do |char|
        if quote
          quote = nil if char == quote
        elsif ['"', "'"].include?(char)
          quote = char
        elsif ['(', '{', '['].include?(char)
          depth += 1
        elsif [')', '}', ']'].include?(char) && depth.positive?
          depth -= 1
        end
      end
      depth
    end

    def extract_threads_args(line)
      THREADS_PATTERNS.each { |pattern| return Regexp.last_match(1) if line =~ pattern }
      nil
    end

    def split_top_level_args(str)
      args = []
      current = +''
      depth = 0
      quote = nil

      str.each_char do |char|
        if quote
          current << char
          quote = nil if char == quote
        elsif char == ',' && depth.zero?
          args << current.strip
          current = +''
        else
          quote = char if ['"', "'"].include?(char)
          depth += 1 if ['(', '{', '['].include?(char)
          depth -= 1 if [')', '}', ']'].include?(char) && depth.positive?
          current << char
        end
      end
      args << current.strip unless current.strip.empty?
      args
    end

    def evaluate_int_expr(expr, vars)
      cleaned = expr.strip.sub(/\.to_i\z/, '').strip
      cleaned = Regexp.last_match(1).strip if cleaned =~ /\AInteger\((.+)\)\z/
      return Regexp.last_match(1).to_i if cleaned =~ /\A['"]?(\d+)['"]?\z/
      return vars[cleaned] if /\A[a-z_][a-zA-Z0-9_]*\z/.match?(cleaned)

      evaluate_env_expr(cleaned, vars)
    end

    def evaluate_env_expr(expr, vars)
      ENV_FALLBACK_PATTERNS.each do |pattern|
        next unless (match = expr.match(pattern))

        return env_positive_int(match[1]) || evaluate_int_expr(match[2], vars)
      end
      ENV_ONLY_PATTERNS.each do |pattern|
        return env_positive_int(Regexp.last_match(1)) if expr =~ pattern
      end
      nil
    end

    def env_positive_int(key)
      raw = @env[key]
      raw && /\A\d+\z/.match?(raw.to_s.strip) ? raw.to_i : nil
    end
  end

  # Evaluates transactional_server compatibility with configured Puma thread counts.
  class PumaChecker
    FIX = 'Set `c.transactional_server = false` in config/initializers/cypress_on_rails.rb and reset state ' \
          "between tests (for example `cy.app('clean')`)."

    def initialize(app_root:, configuration:, rails_env:, env:)
      @app_root = app_root
      @configuration = configuration
      @rails_env = rails_env
      @env = env
    end

    def call
      return result(:ok, 'transactional_server is disabled', details: { transactional_server: false }) unless @configuration.transactional_server

      puma_path = puma_config_path
      unless puma_path
        return result(:warn,
                      'transactional_server is enabled and no config/puma.rb caps threads ' \
                      '(Puma defaults to up to 5 threads on MRI)',
                      fix: FIX, details: { transactional_server: true, puma_config: nil, max_threads: 'default' })
      end

      evaluate_puma_threads(puma_path)
    rescue SystemCallError => e
      result(:warn,
             "Could not read #{CypressOnRails::Doctor.display_path(puma_path, @app_root)}: " \
             "#{CypressOnRails::Doctor.first_line(e.message)}",
             fix: FIX)
    end

    private

    def result(status, message, fix: nil, details: {})
      Result.new(id: :transactional_puma, name: 'Transactional server & Puma', status: status, message: message,
                 fix: fix, details: details)
    end

    def puma_config_path
      [File.join(@app_root, 'config', 'puma', "#{@rails_env}.rb"),
       File.join(@app_root, 'config', 'puma.rb')].find { |path| File.file?(path) }
    end

    def evaluate_puma_threads(puma_path)
      shown = CypressOnRails::Doctor.display_path(puma_path, @app_root)
      max_threads = PumaThreadsParser.new(env: @env).max_threads(File.read(puma_path, encoding: 'UTF-8'))
      details = { transactional_server: true, puma_config: shown, max_threads: max_threads }

      if max_threads == :indeterminate
        return result(:warn,
                      "transactional_server is enabled and #{shown} configures a dynamic thread maximum " \
                      'that could not be statically verified',
                      fix: FIX, details: details.merge(max_threads: 'indeterminate'))
      end

      if max_threads.nil?
        return result(:warn,
                      "transactional_server is enabled and #{shown} does not set threads " \
                      '(Puma defaults to up to 5 threads on MRI)',
                      fix: FIX, details: details.merge(max_threads: 'default'))
      end

      if max_threads > 1
        return result(:warn,
                      "transactional_server is enabled while #{shown} configures up to #{max_threads} threads " \
                      '(concurrent Puma threads share database state; transactional_server does not isolate ' \
                      'server-process writes)',
                      fix: FIX, details: details)
      end

      result(:ok, "transactional_server is enabled and #{shown} configures #{max_threads} thread", details: details)
    end
  end

  FallbackConfiguration = Struct.new(
    :install_folder, :server_host, :server_port, :server_readiness_path,
    :server_readiness_timeout, :transactional_server,
    keyword_init: true
  ) do
    def use_middleware? = false
    def use_vcr_middleware? = false
    def use_vcr_use_cassette_middleware? = false
  end

  def initialize(
    app_root: nil,
    configuration: AUTO_DETECT,
    rails_env: nil,
    middleware_stack: AUTO_DETECT,
    env: ENV,
    **options
  )
    @env = env || {}
    @app_root = File.expand_path((app_root || default_app_root).to_s)
    @boot_error = options[:boot_error]
    @configuration = resolve_configuration(configuration)
    @rails_env = (rails_env || default_rails_env).to_s
    @middleware_stack = middleware_stack.equal?(AUTO_DETECT) ? default_middleware_stack : middleware_stack
    @probes = options[:probes] || {}
    @results = nil
  end

  def run
    @results = [
      safe_check(:initializer, 'Initializer') { check_initializer },
      safe_check(:middleware, 'Middleware') { check_middleware },
      safe_check(:install_folder, 'Install folder') { check_install_folder },
      safe_check(:vcr, 'VCR consistency') { check_vcr },
      safe_check(:server, 'Server bootability') { check_server },
      safe_check(:framework, 'Framework presence') { check_framework },
      safe_check(:transactional_puma, 'Transactional server & Puma') { check_transactional_puma }
    ].freeze
  end

  def results = @results || run
  def healthy? = results.none?(&:fail?)
  def exit_code = healthy? ? 0 : 1

  def to_h
    list = results
    {
      ok: list.none?(&:fail?),
      summary: { total: list.size, ok: list.count(&:ok?), warn: list.count(&:warn?), fail: list.count(&:fail?) },
      checks: list.map(&:to_h)
    }
  end

  def to_json(*_args)
    JSON.pretty_generate(to_h)
  end

  def format_text
    lines = ['CypressOnRails Doctor', '=====================']
    results.each do |result|
      lines << "#{result.icon} #{result.name}: #{result.message}"
      lines << "   Fix: #{result.fix}" if result.fix && !result.fix.empty?
    end
    summary = to_h[:summary]
    warning_label = summary[:warn] == 1 ? 'warning' : 'warnings'
    lines << ''
    lines << "Summary: #{summary[:ok]} passed, #{summary[:warn]} #{warning_label}, #{summary[:fail]} failed"
    lines.join("\n")
  end

  def report(json: false)
    json ? to_json : format_text
  end

  def middleware_mounted?(stack, target_name)
    return false if stack.nil?

    if stack.respond_to?(:any?)
      stack.any? { |entry| middleware_entry_matches?(entry, target_name) }
    elsif stack.respond_to?(:include?)
      klass = constantize_if_defined(target_name)
      (klass && stack.include?(klass)) || stack.include?(target_name)
    else
      false
    end
  end

  private

  # --- Check 1: Initializer present and loads ---

  def check_initializer
    path = File.join(@app_root, 'config', 'initializers', 'cypress_on_rails.rb')
    shown = display_path(path)
    unless File.file?(path)
      flag = detected_framework_flag(resolved_install_folder || @app_root)
      return build_result(:initializer, 'Initializer', :fail, 'Missing config/initializers/cypress_on_rails.rb',
                          fix: "Run `bin/rails g cypress_on_rails:install#{flag}` to create " \
                               'config/initializers/cypress_on_rails.rb.',
                          details: { path: shown })
    end

    content = File.read(path, encoding: 'UTF-8')
    validate_initializer_load!(path, content)
    return initializer_error_result(@boot_error, shown) if boot_error_from_initializer?(path)
    return unreferenced_initializer_warning(shown) unless references_cypress_on_rails?(content)

    build_result(:initializer, 'Initializer', :ok, 'Found and verified config/initializers/cypress_on_rails.rb',
                 details: { path: shown })
  rescue SyntaxError, LoadError, StandardError => e
    initializer_error_result(e, shown)
  end

  def initializer_error_result(error, shown)
    if error.is_a?(SyntaxError)
      build_result(:initializer, 'Initializer', :fail,
                   "Syntax error in config/initializers/cypress_on_rails.rb: #{self.class.first_line(error.message)}",
                   fix: 'Fix the syntax error in config/initializers/cypress_on_rails.rb.',
                   details: { path: shown, error: error.class.name })
    else
      build_result(:initializer, 'Initializer', :fail,
                   "Failed to load config/initializers/cypress_on_rails.rb: #{error.class}: " \
                   "#{self.class.first_line(error.message)}",
                   fix: 'Fix the error in config/initializers/cypress_on_rails.rb so Rails can load it cleanly.',
                   details: { path: shown, error: error.class.name })
    end
  end

  def unreferenced_initializer_warning(shown)
    flag = detected_framework_flag(resolved_install_folder || @app_root)
    build_result(:initializer, 'Initializer', :warn,
                 'config/initializers/cypress_on_rails.rb exists and parses, but does not reference CypressOnRails',
                 fix: 'Add a `CypressOnRails.configure` block to config/initializers/cypress_on_rails.rb ' \
                      "or re-run `bin/rails g cypress_on_rails:install#{flag} --install_with=skip`.",
                 details: { path: shown })
  end

  def validate_initializer_load!(path, content)
    if @probes[:initializer_loader]
      @probes[:initializer_loader].call(path)
    elsif defined?(RubyVM::InstructionSequence)
      RubyVM::InstructionSequence.compile(content, path)
    end
  end

  def boot_error_from_initializer?(path)
    return false unless @boot_error

    locations = Array(@boot_error.backtrace) + [@boot_error.message.to_s]
    locations.any? { |line| line.include?(path) || line.include?('config/initializers/cypress_on_rails.rb') }
  end

  def references_cypress_on_rails?(content)
    content.each_line.any? { |line| /\b(?:CypressOnRails|CypressDev|Cypress)\b/.match?(self.class.strip_ruby_comment(line)) }
  end

  # --- Check 2: Middleware actually mounted ---

  def check_middleware
    use_middleware = truthy?(@configuration.use_middleware?)
    in_production = (@rails_env == 'production')
    mounted = middleware_mounted?(@middleware_stack, 'CypressOnRails::Middleware')
    details = { env: @rails_env, use_middleware: use_middleware, mounted: mounted }

    return boot_blocked_middleware_failure(details) if @boot_error && !mounted
    return production_middleware_warning(details, mounted) if in_production && (mounted || use_middleware)
    return middleware_unavailable_warning(details) if use_middleware && @middleware_stack.nil?
    return middleware_not_mounted_failure(details) if use_middleware && !mounted
    return unexpected_mounted_warning(details) if !use_middleware && mounted
    return middleware_disabled_result(details, in_production) unless use_middleware

    if @rails_env != 'test'
      return build_result(:middleware, 'Middleware', :warn,
                          "CypressOnRails::Middleware is mounted in #{@rails_env}, " \
                          'but the managed server runs with RAILS_ENV=test',
                          fix: 'Re-run with `RAILS_ENV=test bin/rails cypress_on_rails:doctor` to verify the ' \
                               'test environment.',
                          details: details)
    end

    build_result(:middleware, 'Middleware', :ok, "CypressOnRails::Middleware is mounted (env: #{@rails_env})",
                 details: details)
  end

  def boot_blocked_middleware_failure(details)
    build_result(:middleware, 'Middleware', :fail,
                 "Rails failed to finish booting (#{self.class.first_line(@boot_error.message)}), " \
                 'so CypressOnRails::Middleware could not be verified',
                 fix: 'Fix the boot error reported above (for example in the initializer or VCR config) ' \
                      'and re-run `RAILS_ENV=test bin/rails cypress_on_rails:doctor`.',
                 details: details.merge(boot_error: @boot_error.class.name))
  end

  def production_middleware_warning(details, mounted)
    message = if mounted
                'WARNING: CypressOnRails::Middleware is mounted in production! ' \
                  'It can execute arbitrary Ruby code (remote code execution risk).'
              elsif @middleware_stack.nil?
                'WARNING: use_middleware is enabled in production (middleware stack unavailable to inspect).'
              else
                'WARNING: use_middleware is enabled in production, though CypressOnRails::Middleware is not mounted.'
              end
    build_result(:middleware, 'Middleware', :warn, message,
                 fix: 'Set `c.use_middleware = Rails.env.test?` (or `!Rails.env.production?`) in ' \
                      'config/initializers/cypress_on_rails.rb and restrict the gem to `group :development, :test`.',
                 details: details)
  end

  def middleware_unavailable_warning(details)
    build_result(:middleware, 'Middleware', :warn,
                 'Unable to inspect middleware stack (Rails.application.middleware is unavailable)',
                 fix: 'Run `RAILS_ENV=test bin/rails cypress_on_rails:doctor` inside your Rails app to confirm ' \
                      'CypressOnRails::Middleware is mounted.',
                 details: details)
  end

  def middleware_not_mounted_failure(details)
    build_result(:middleware, 'Middleware', :fail,
                 "use_middleware is enabled, but CypressOnRails::Middleware is not mounted (env: #{@rails_env})",
                 fix: 'Ensure cypress-on-rails is loaded in this environment and configured before Railtie ' \
                      'initializers run.',
                 details: details)
  end

  def unexpected_mounted_warning(details)
    build_result(:middleware, 'Middleware', :warn,
                 "CypressOnRails::Middleware is mounted even though use_middleware is false (env: #{@rails_env})",
                 fix: 'Guard manual middleware mounting with `if CypressOnRails.configuration.use_middleware?`.',
                 details: details)
  end

  def middleware_disabled_result(details, in_production)
    if in_production
      return build_result(:middleware, 'Middleware', :ok, 'CypressOnRails::Middleware is not mounted in production',
                          details: details)
    end

    if @rails_env != 'test'
      return build_result(:middleware, 'Middleware', :warn,
                          "use_middleware is false in #{@rails_env} (managed server runs with RAILS_ENV=test)",
                          fix: 'Re-run with `RAILS_ENV=test bin/rails cypress_on_rails:doctor` to verify the test ' \
                               'environment (keep test-only guards such as `c.use_middleware = Rails.env.test?` to ' \
                               'protect your development database).',
                          details: details)
    end

    build_result(:middleware, 'Middleware', :warn,
                 'use_middleware is false in test; CypressOnRails::Middleware is not mounted',
                 fix: 'Set `c.use_middleware = Rails.env.test?` (or `!Rails.env.production?`) in ' \
                      'config/initializers/cypress_on_rails.rb, or export any env var your initializer checks (such ' \
                      'as `CYPRESS=1`).',
                 details: details)
  end

  # --- Check 3: install_folder exists and has post-#201 layout ---

  def check_install_folder
    return boot_blocked_warning(:install_folder, 'Install folder') if @boot_error

    install_path = resolved_install_folder
    unless install_path
      return build_result(:install_folder, 'Install folder', :fail, 'install_folder is not configured',
                          fix: 'Set `c.install_folder = Rails.root.join("e2e").to_s` ' \
                               'in config/initializers/cypress_on_rails.rb.')
    end

    shown = display_path(install_path)
    unless Dir.exist?(install_path)
      flag = detected_framework_flag(@app_root)
      return build_result(:install_folder, 'Install folder', :fail, "install_folder does not exist: #{shown}",
                          fix: "Run `bin/rails g cypress_on_rails:install#{flag}` or update `c.install_folder` " \
                               'in config/initializers/cypress_on_rails.rb.',
                          details: { path: shown })
    end

    evaluate_install_folder_layout(install_path, shown)
  end

  def evaluate_install_folder_layout(install_path, shown)
    has_helper = File.file?(File.join(install_path, 'e2e_helper.rb'))
    has_commands = Dir.exist?(File.join(install_path, 'app_commands'))
    details = { path: shown, e2e_helper: has_helper, app_commands: has_commands }
    return check_missing_install_files(install_path, shown, details) unless has_helper && has_commands

    nested = detect_nested_subdir_config_layout(install_path, shown, details)
    nested || build_result(:install_folder, 'Install folder', :ok,
                           "#{shown} contains e2e_helper.rb and app_commands/", details: details)
  end

  def check_missing_install_files(install_path, shown, details)
    if (legacy = detect_legacy_nested_layout(install_path))
      result = legacy_nested_layout_failure(legacy, shown, details)
      return result if result
    end

    if !details[:e2e_helper] && File.file?(File.join(install_path, 'cypress_helper.rb'))
      return build_result(:install_folder, 'Install folder', :fail,
                          "Legacy cypress_helper.rb found in #{shown} without e2e_helper.rb",
                          fix: "Rename `#{shown}/cypress_helper.rb` to `#{shown}/e2e_helper.rb` " \
                               '(see CHANGELOG 1.20.0 Migration Guide).',
                          details: details.merge(legacy_layout: true))
    end

    if migrated_rails_root_layout?(install_path, details)
      return build_result(:install_folder, 'Install folder', :warn,
                          "install_folder points to Rails root (#{shown}) with framework files present, but no " \
                          'e2e_helper.rb or app_commands/ (valid when only using state-reset endpoints)',
                          fix: 'If you want Ruby app_commands/ from tests, add e2e_helper.rb and app_commands/ ' \
                               '(see docs/migration/from-cypress-rails.md).',
                          details: details.merge(migrated_root: true))
    end

    missing_root_files_failure(install_path, shown, details)
  end

  def migrated_rails_root_layout?(install_path, details)
    return false unless File.expand_path(install_path) == @app_root
    return false if details[:e2e_helper] || details[:app_commands]

    framework_config_present?(install_path) ||
      %w[cypress playwright].any? { |dir| Dir.exist?(File.join(install_path, dir)) }
  end

  def missing_root_files_failure(install_path, shown, details)
    missing = []
    missing << 'e2e_helper.rb' unless details[:e2e_helper]
    missing << 'app_commands/' unless details[:app_commands]
    flag = detected_framework_flag(install_path)
    build_result(:install_folder, 'Install folder', :fail,
                 "install_folder #{shown} is missing #{missing.join(' and ')} at its root",
                 fix: "Run `bin/rails g cypress_on_rails:install --install_folder=#{shown}#{flag} " \
                      '--install_with=skip` to create the missing files.',
                 details: details)
  end

  def legacy_nested_layout_failure(legacy, shown, details)
    legacy_dir = display_path(legacy[:dir])
    commands, still_missing = build_legacy_migration_steps(legacy[:items], legacy_dir, shown, details)
    return nil if commands.empty?

    fix = "Follow the CHANGELOG 1.20.0 Migration Guide: run `#{commands.join(' && ')}`"
    if still_missing.any?
      flag = detected_framework_flag(File.dirname(legacy[:dir]))
      fix += ", then generate missing #{still_missing.join(' and ')} with " \
             "`bin/rails g cypress_on_rails:install --install_folder=#{shown}#{flag} --install_with=skip`"
    end

    build_result(:install_folder, 'Install folder', :fail,
                 "Pre-1.20.0 layout detected: found #{legacy[:items].join(' and ')} under #{legacy_dir} " \
                 "instead of #{shown} root",
                 fix: "#{fix}.",
                 details: details.merge(legacy_layout: true, legacy_dir: legacy_dir))
  end

  def build_legacy_migration_steps(items, legacy_dir, shown, details)
    commands = []
    still_missing = []
    unless details[:e2e_helper]
      if items.include?('e2e_helper.rb')
        commands << "mv #{legacy_dir}/e2e_helper.rb #{shown}/"
      elsif items.include?('cypress_helper.rb')
        commands << "mv #{legacy_dir}/cypress_helper.rb #{shown}/e2e_helper.rb"
      else
        still_missing << 'e2e_helper.rb'
      end
    end
    unless details[:app_commands]
      if items.include?('app_commands/')
        commands << "mv #{legacy_dir}/app_commands #{shown}/"
      else
        still_missing << 'app_commands/'
      end
    end
    [commands, still_missing]
  end

  def detect_legacy_nested_layout(install_path)
    %w[cypress playwright].each do |subdir|
      sub_path = File.join(install_path, subdir)
      next unless Dir.exist?(sub_path)

      items = []
      items << 'e2e_helper.rb' if File.file?(File.join(sub_path, 'e2e_helper.rb'))
      items << 'cypress_helper.rb' if File.file?(File.join(sub_path, 'cypress_helper.rb'))
      items << 'app_commands/' if Dir.exist?(File.join(sub_path, 'app_commands'))
      return { dir: sub_path, items: items } unless items.empty?
    end
    nil
  end

  def detect_nested_subdir_config_layout(install_path, shown, details)
    return nil unless %w[cypress playwright].include?(File.basename(install_path))

    parent_dir = File.dirname(install_path)
    return nil if framework_config_present?(install_path) || !framework_config_present?(parent_dir)

    parent_shown = display_path(parent_dir)
    build_result(:install_folder, 'Install folder', :warn,
                 "Pre-1.20.0 layout detected: install_folder points to #{shown} while framework config lives in " \
                 "#{parent_shown}",
                 fix: 'Follow the CHANGELOG 1.20.0 Migration Guide: move e2e_helper.rb and app_commands/ to ' \
                      "#{parent_shown}/ and point `c.install_folder` there.",
                 details: details.merge(legacy_layout: true, suggested_root: parent_shown))
  end

  def framework_config_present?(dir, frameworks = %w[cypress playwright])
    frameworks.any? do |name|
      CONFIG_EXTENSIONS.any? { |ext| File.file?(File.join(dir, "#{name}.config.#{ext}")) }
    end
  end

  def detected_framework_flag(search_path)
    dirs = [search_path, @app_root].compact.uniq
    has_playwright = dirs.any? { |dir| framework_present_in_dir?(dir, 'playwright') }
    has_cypress = dirs.any? { |dir| framework_present_in_dir?(dir, 'cypress') }
    return ' --framework playwright' if has_playwright && !has_cypress
    return ' --framework cypress' if has_cypress && !has_playwright

    ' --framework <cypress|playwright>'
  end

  def framework_present_in_dir?(dir, name)
    return false unless Dir.exist?(dir)

    Dir.exist?(File.join(dir, name)) || framework_config_present?(dir, [name]) || package_declares_framework?(dir, name)
  end

  def package_declares_framework?(dir, name)
    pkg_path = File.join(dir, 'package.json')
    return false unless File.file?(pkg_path)

    data = JSON.parse(File.read(pkg_path, encoding: 'UTF-8'))
    return false unless data.is_a?(Hash)

    packages = FrameworkChecker::FRAMEWORK_PACKAGES.fetch(name.to_sym)
    %w[dependencies devDependencies optionalDependencies peerDependencies].any? do |section|
      section_deps = data[section]
      section_deps.is_a?(Hash) && packages.any? { |pkg| section_deps.key?(pkg) }
    end
  rescue JSON::ParserError, SystemCallError
    false
  end

  # --- Check 4: VCR consistency ---

  def check_vcr
    VcrChecker.new(
      doctor: self, app_root: @app_root, configuration: @configuration, env: @env,
      install_path: resolved_install_folder, rails_env: @rails_env,
      middleware_stack: @middleware_stack, boot_error: @boot_error
    ).call
  end

  # --- Checks 5 & 6: Server & Framework ---

  def check_server
    ServerChecker.new(app_root: @app_root, configuration: @configuration, env: @env, probes: @probes,
                      boot_error: @boot_error).call
  end

  def check_framework
    return boot_blocked_warning(:framework, 'Framework presence') if @boot_error

    FrameworkChecker.new(app_root: @app_root, install_path: resolved_install_folder, env: @env).call
  end

  # --- Check 7: transactional_server + threaded Puma warning ---

  def check_transactional_puma
    return boot_blocked_warning(:transactional_puma, 'Transactional server & Puma') if @boot_error

    PumaChecker.new(app_root: @app_root, configuration: @configuration, rails_env: @rails_env, env: @env).call
  end

  # --- Shared helpers ---

  def build_result(id, name, status, message, fix: nil, details: {})
    Result.new(id: id, name: name, status: status, message: message, fix: fix, details: details)
  end

  def resolve_configuration(configuration)
    return configuration unless configuration.equal?(AUTO_DETECT)

    CypressOnRails.configuration
  rescue StandardError => e
    @boot_error ||= e
    FallbackConfiguration.new
  end

  def safe_check(id, name)
    yield
  rescue StandardError => e
    build_result(id, name, :fail, "Unexpected error during check: #{e.class}: #{self.class.first_line(e.message)}",
                 fix: 'Fix the underlying configuration or file error and re-run ' \
                      '`RAILS_ENV=test bin/rails cypress_on_rails:doctor`.',
                 details: { error: e.class.name })
  end

  def boot_blocked_warning(id, name)
    build_result(id, name, :warn, 'Not verified: Rails failed to boot before configuration completed',
                 fix: 'Fix the boot error reported above and re-run `RAILS_ENV=test bin/rails cypress_on_rails:doctor`.',
                 details: { boot_error: @boot_error.class.name })
  end

  def default_app_root
    defined?(Rails) && Rails.respond_to?(:root) && Rails.root ? Rails.root.to_s : Dir.pwd
  end

  def default_rails_env
    return Rails.env.to_s if defined?(Rails) && Rails.respond_to?(:env) && Rails.env

    @env['RAILS_ENV'] || @env['RACK_ENV'] || 'development'
  end

  def default_middleware_stack
    return nil unless defined?(Rails) && Rails.respond_to?(:application) && Rails.application
    return nil unless Rails.application.respond_to?(:middleware)

    Rails.application.middleware
  end

  def middleware_entry_matches?(entry, target_name)
    entry.to_s == target_name ||
      (entry.respond_to?(:klass) && entry.klass.to_s == target_name) ||
      (entry.respond_to?(:name) && entry.name.to_s == target_name)
  end

  def constantize_if_defined(name)
    name.split('::').reduce(Object) do |mod, part|
      return nil unless mod.const_defined?(part, false)

      mod.const_get(part, false)
    end
  end

  def resolved_install_folder
    raw = @configuration.install_folder
    raw.nil? || raw.to_s.strip.empty? ? nil : File.expand_path(raw.to_s, @app_root)
  end

  def display_path(path) = self.class.display_path(path, @app_root)
  def truthy?(value) = ![nil, false].include?(value)
end
