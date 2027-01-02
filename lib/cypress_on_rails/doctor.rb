# frozen_string_literal: true

require 'json'
require 'net/http'
require 'open3'
require 'socket'
require 'uri'
require 'cypress_on_rails/configuration'

# Diagnoses a host Rails/Rack application's CypressOnRails setup.
# Designed to run both inside `bin/rails cypress_on_rails:doctor` and in
# standalone unit tests without booting Rails.
class CypressOnRails::Doctor
  AUTO_DETECT = Object.new.freeze

  ICONS = {
    ok: '✅',
    warn: '⚠️',
    fail: '❌'
  }.freeze

  CONFIG_EXTENSIONS = %w[js ts mjs cjs mts cts].freeze

  Result = Struct.new(:id, :name, :status, :message, :fix, :details, keyword_init: true) do
    def ok?
      status == :ok
    end

    def warn?
      status == :warn
    end

    def fail?
      status == :fail
    end

    def icon
      ICONS.fetch(status)
    end

    def to_h
      {
        id: id.to_s,
        name: name,
        status: status.to_s,
        message: message,
        fix: fix,
        details: details || {}
      }
    end
  end

  def self.json_output?(argv: ARGV, env: ENV, format: nil)
    return true if %w[json --json].include?(format.to_s.strip.downcase)
    return true if %w[1 true yes].include?(env['DOCTOR_JSON'].to_s.strip.downcase)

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
        if char == '\\' && quote == '"'
          escaped = true
        elsif char == quote
          quote = nil
        end
      elsif char == '#'
        break
      elsif ['"', "'"].include?(char)
        quote = char
        result << char
      else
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

  # Scans an install folder for active VCR usage while skipping generated boilerplate.
  class VcrScanner
    SCAN_EXTENSIONS = %w[.js .jsx .ts .tsx .mjs .cjs .rb].freeze
    SKIP_DIRS = %w[
      node_modules fixtures vcr_cassettes videos screenshots downloads
      playwright-report test-results .git
    ].freeze

    VCR_USAGE_PATTERN = %r{
      \bvcr_insert_cassette\b |
      \bvcr_eject_cassette\b |
      \bappVcrInsertCassette\b |
      \bappVcrEjectCassette\b |
      /__e2e__/vcr/(?:insert|eject) |
      /__cypress__/vcr/(?:insert|eject) |
      cypress-on-rails/support(?:/index)? |
      \bVCR\.(?:insert_cassette|use_cassette|configure|turn_on!)\b |
      \bcy\.vcr\w*\b |
      \bapp\(\s*['"]vcr['"]
    }x

    def initialize(install_path:, app_root:)
      @install_path = install_path
      @app_root = app_root
    end

    def usage_files
      return [] unless @install_path && Dir.exist?(@install_path)

      matches = []
      scan_dir(@install_path, matches)
      matches.sort
    end

    private

    def scan_dir(current_dir, matches)
      Dir.children(current_dir).sort.each do |entry|
        full_path = File.join(current_dir, entry)
        next if File.symlink?(full_path)

        if File.directory?(full_path)
          next if SKIP_DIRS.include?(entry)

          scan_dir(full_path, matches)
        elsif File.file?(full_path) && scannable_file?(full_path) && file_uses_vcr?(full_path)
          matches << CypressOnRails::Doctor.display_path(full_path, @app_root)
        end
      end
    rescue SystemCallError
      nil
    end

    def scannable_file?(full_path)
      return false unless SCAN_EXTENSIONS.include?(File.extname(full_path).downcase)

      rel = CypressOnRails::Doctor.relative_subpath(full_path, @install_path)
      return false if rel == 'app_commands/clean.rb'
      return false if %r{\Aplaywright/support/on-rails\.[jt]sx?\z}i.match?(rel)

      true
    end

    def file_uses_vcr?(path)
      content = File.read(path, encoding: 'UTF-8').scrub('')
      stripped = strip_comments(content, File.extname(path).downcase)
      VCR_USAGE_PATTERN.match?(stripped)
    rescue SystemCallError
      false
    end

    def strip_comments(content, ext)
      if ext == '.rb'
        content.each_line.map { |line| CypressOnRails::Doctor.strip_ruby_comment(line) }.join
      else
        without_blocks = content.gsub(%r{/\*.*?\*/}m, '')
        without_blocks.each_line.map { |line| line.sub(%r{(?:\A|\s)//.*$}, '') }.join
      end
    end
  end

  # Probes bin/rails, server port availability, and running server readiness.
  class ServerChecker
    def initialize(app_root:, configuration:, env:, probes:)
      @app_root = app_root
      @configuration = configuration
      @env = env
      @probes = probes
    end

    def call
      bin_rails_failure = check_bin_rails
      return bin_rails_failure if bin_rails_failure

      host = server_host
      raw_port, port_source = configured_server_port
      readiness_path = server_readiness_path

      return check_ephemeral_port(host, readiness_path) if raw_port.nil?

      port = parse_port(raw_port)
      unless port
        return result(:fail,
                      "Configured server port #{raw_port.inspect} (from #{port_source}) is invalid",
                      fix: 'Set `c.server_port` or `CYPRESS_RAILS_PORT` to an integer between 1 and 65535.',
                      details: { host: host, port: raw_port, port_source: port_source })
      end

      check_configured_port(host, port, port_source, readiness_path)
    end

    private

    def result(status, message, fix: nil, details: {})
      Result.new(id: :server, name: 'Server bootability', status: status, message: message, fix: fix, details: details)
    end

    def check_bin_rails
      bin_rails = File.join(@app_root, 'bin', 'rails')
      shown = CypressOnRails::Doctor.display_path(bin_rails, @app_root)
      unless File.file?(bin_rails)
        return result(:fail, 'bin/rails not found',
                      fix: 'Generate Rails binstubs with `bundle exec rails app:update:bin`.',
                      details: { bin_rails: shown })
      end
      return nil if File.executable?(bin_rails)

      result(:fail, 'bin/rails is not executable',
             fix: 'Run `chmod +x bin/rails`.',
             details: { bin_rails: shown })
    end

    def check_ephemeral_port(host, readiness_path)
      status, error_message = probe_port(host, 0)
      details = { host: host, port: nil, port_source: 'auto', readiness_path: readiness_path }
      if status == :free
        return result(:ok,
                      'bin/rails present; port is auto-selected on boot (ephemeral port available)',
                      details: details)
      end

      result(:fail,
             "bin/rails present, but unable to bind an ephemeral port on #{host} (#{error_message})",
             fix: 'Check local network permissions or set `CYPRESS_RAILS_PORT` to a known free port.',
             details: details)
    end

    def check_configured_port(host, port, port_source, readiness_path)
      status, error_message = probe_port(host, port)
      details = {
        host: host,
        port: port,
        port_source: port_source,
        readiness_path: readiness_path,
        port_status: status.to_s
      }

      case status
      when :free
        result(:ok, "bin/rails present; port #{port} on #{host} (#{port_source}) is free", details: details)
      when :in_use
        check_running_server_readiness(host, port, readiness_path, details)
      else
        result(:fail, "Cannot bind port #{port} on #{host}: #{error_message}",
               fix: 'Choose an unprivileged free port via `c.server_port` or `CYPRESS_RAILS_PORT`.',
               details: details)
      end
    end

    def check_running_server_readiness(host, port, readiness_path, details)
      readiness = probe_readiness(host, port, readiness_path)
      if readiness[:ok]
        result(:ok,
               "bin/rails present; server already running on http://#{host}:#{port} and readiness path " \
               "#{readiness_path} responded HTTP #{readiness[:code]}",
               details: details.merge(readiness_code: readiness[:code]))
      else
        result(:fail,
               "Port #{port} on #{host} is in use, and readiness path #{readiness_path} failed (#{readiness[:error]})",
               fix: "Free port #{port}, set `CYPRESS_RAILS_PORT` to a free port, or update " \
                    "`c.server_readiness_path` (currently #{readiness_path.inspect}).",
               details: details.merge(readiness_code: readiness[:code], readiness_error: readiness[:error]))
      end
    end

    def probe_port(host, port)
      outcome = if @probes[:port_checker]
                  @probes[:port_checker].call(host, port)
                else
                  default_port_status(host, port)
                end
      outcome.is_a?(Array) ? outcome : [outcome, nil]
    end

    def default_port_status(host, port)
      return bind_check('127.0.0.1', 0) if port.zero?

      begin
        socket = Socket.tcp(host, port, connect_timeout: 0.5)
        socket.close
        return :in_use
      rescue Errno::ECONNREFUSED
        # Nothing listening; verify we can bind the port.
      rescue SocketError, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT => e
        return [:error, "#{e.class}: #{e.message}"]
      end

      probe_host = %w[localhost 0.0.0.0 ::].include?(host) ? '127.0.0.1' : host
      bind_check(probe_host, port)
    end

    def bind_check(host, port)
      server = TCPServer.new(host, port)
      server.close
      :free
    rescue Errno::EADDRINUSE
      :in_use
    rescue SystemCallError, SocketError => e
      [:error, "#{e.class}: #{e.message}"]
    end

    def probe_readiness(host, port, readiness_path)
      return @probes[:http_checker].call(host, port, readiness_path) if @probes[:http_checker]

      timeout = server_readiness_timeout
      uri = URI("http://#{host}:#{port}#{readiness_path}")
      response = Net::HTTP.start(uri.host, uri.port, open_timeout: timeout, read_timeout: timeout) do |http|
        http.get(uri.request_uri)
      end
      code = response.code.to_i
      return { ok: true, code: code } if (200..399).cover?(code)

      { ok: false, code: code, error: "HTTP #{code}" }
    rescue StandardError => e
      { ok: false, code: nil, error: "#{e.class}: #{CypressOnRails::Doctor.first_line(e.message)}" }
    end

    def server_host
      value = @configuration.server_host
      value = @env['CYPRESS_RAILS_HOST'] if value.nil? || value.to_s.strip.empty?
      value = 'localhost' if value.nil? || value.to_s.strip.empty?
      value.to_s
    end

    def configured_server_port
      config_port = @configuration.server_port
      return [config_port, 'config.server_port'] unless config_port.nil? || config_port.to_s.strip.empty?

      env_port = @env['CYPRESS_RAILS_PORT']
      return [env_port, 'CYPRESS_RAILS_PORT'] unless env_port.nil? || env_port.to_s.strip.empty?

      [nil, 'auto']
    end

    def server_readiness_path
      path = @configuration.server_readiness_path
      path = @env['CYPRESS_RAILS_READINESS_PATH'] if path.nil? || path.to_s.strip.empty?
      path = '/' if path.nil? || path.to_s.strip.empty?
      path.start_with?('/') ? path : "/#{path}"
    end

    def server_readiness_timeout
      raw = @configuration.server_readiness_timeout.to_i
      raw.positive? ? [raw, 5].min : 5
    end

    def parse_port(value)
      return nil unless /\A\d+\z/.match?(value.to_s.strip)

      port = value.to_i
      (1..65_535).cover?(port) ? port : nil
    end
  end

  # Locates package.json and checks cypress/playwright binary presence and versions.
  class FrameworkChecker
    FRAMEWORK_PACKAGES = {
      cypress: %w[cypress],
      playwright: %w[@playwright/test playwright]
    }.freeze

    def initialize(app_root:, install_path:, env:, probes:)
      @app_root = app_root
      @install_path = install_path
      @env = env
      @probes = probes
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
        return {
          error: result(:fail,
                        "Could not parse #{shown}: #{CypressOnRails::Doctor.first_line(e.message)}",
                        fix: "Fix the JSON syntax error in #{shown}.",
                        details: { package_json: shown })
        }
      end

      shown = CypressOnRails::Doctor.display_path(first_valid, @app_root)
      {
        error: result(:fail,
                      "Neither cypress nor playwright is listed in #{shown}",
                      fix: 'Install a framework: `yarn add --dev cypress` or ' \
                           '`yarn add --dev @playwright/test playwright`.',
                      details: { package_json: shown })
      }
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
        return result(:fail,
                      "#{missing.join(' and ')} declared in #{shown_pkg}, " \
                      'but binary not found in node_modules/.bin or PATH',
                      fix: "Run `yarn install` or `npm install` in #{shown_dir}.",
                      details: details)
      end

      versions_text = resolved.map { |item| "#{item[:name]} #{item[:version]}" }.join(', ')
      if missing.any?
        return result(:warn,
                      "Found #{versions_text}, but binary not found for #{missing.join(', ')}",
                      fix: "Run `yarn install` or `npm install` in #{shown_dir}.",
                      details: details)
      end

      result(:ok, "Found #{versions_text} (from #{shown_pkg})", details: details)
    end

    def package_dependencies(data)
      return {} unless data.is_a?(Hash)

      %w[dependencies devDependencies optionalDependencies peerDependencies].each_with_object({}) do |section, acc|
        section_deps = data[section]
        acc.merge!(section_deps) if section_deps.is_a?(Hash)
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
      binary_path = find_local_bin(search_dirs, bin_name) || find_in_path(bin_name)
      return nil unless binary_path

      version = read_installed_package_version(search_dirs, FRAMEWORK_PACKAGES.fetch(framework)) ||
                read_binary_version(binary_path)
      { name: bin_name, version: version, binary: CypressOnRails::Doctor.display_path(binary_path, @app_root) }
    end

    def node_modules_search_dirs(pkg_dir)
      dirs = [pkg_dir]
      dirs << @app_root if CypressOnRails::Doctor.path_within_root?(pkg_dir, @app_root) && pkg_dir != @app_root
      dirs.uniq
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

    def read_binary_version(binary_path)
      output = if @probes[:command_runner]
                 @probes[:command_runner].call(binary_path, '--version')
               else
                 stdout_and_err, status = Open3.capture2e(binary_path, '--version')
                 status.success? ? stdout_and_err : nil
               end
      extract_version(output) || 'unknown'
    rescue StandardError
      'unknown'
    end

    def extract_version(output)
      return nil unless output

      match = output.to_s.match(/\b(\d+\.\d+\.\d+(?:[-+][\w.]+)?)\b/)
      return match[1] if match

      first = CypressOnRails::Doctor.first_line(output.to_s)
      first.empty? ? nil : first
    end
  end

  # Statically parses config/puma.rb for configured maximum threads without eval.
  class PumaThreadsParser
    THREADS_PATTERNS = [
      /\Athreads\s*\((.+)\)\z/,
      /\Athreads\s+(.+)\z/
    ].freeze

    ENV_FALLBACK_PATTERNS = [
      /\AENV\.fetch\(\s*['"]([^'"]+)['"]\s*,\s*(.+)\)\z/,
      /\AENV\.fetch\(\s*['"]([^'"]+)['"]\s*\)\s*\{\s*(.+?)\s*\}\z/,
      /\AENV\[\s*['"]([^'"]+)['"]\s*\]\s*\|\|\s*(.+)\z/
    ].freeze

    def initialize(env:)
      @env = env
    end

    def max_threads(content)
      vars = {}
      max_value = nil

      content.each_line do |raw_line|
        line = CypressOnRails::Doctor.strip_ruby_comment(raw_line).strip
        next if line.empty?

        if (assign = line.match(/\A([a-z_][a-zA-Z0-9_]*)\s*=\s*(.+)\z/))
          value = evaluate_int_expr(assign[2].strip, vars)
          vars[assign[1]] = value if value
        elsif (args_str = extract_threads_args(line))
          values = split_top_level_args(args_str).map { |arg| evaluate_int_expr(arg, vars) }.compact
          max_value = values.last if values.any?
        end
      end

      max_value
    end

    private

    def extract_threads_args(line)
      THREADS_PATTERNS.each do |pattern|
        match = line.match(pattern)
        return match[1] if match
      end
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
        elsif ['"', "'"].include?(char)
          quote = char
          current << char
        elsif ['(', '{', '['].include?(char)
          depth += 1
          current << char
        elsif [')', '}', ']'].include?(char)
          depth -= 1 if depth.positive?
          current << char
        elsif char == ',' && depth.zero?
          args << current.strip
          current = +''
        else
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
        match = expr.match(pattern)
        return env_int_or_fallback(match[1], match[2], vars) if match
      end

      match = expr.match(/\AENV\[\s*['"]([^'"]+)['"]\s*\]\z/)
      env_positive_int(match[1]) if match
    end

    def env_int_or_fallback(key, fallback_expr, vars)
      env_positive_int(key) || evaluate_int_expr(fallback_expr, vars)
    end

    def env_positive_int(key)
      raw = @env[key]
      return nil unless raw && /\A\d+\z/.match?(raw.to_s.strip)

      raw.to_i
    end
  end

  def initialize(
    app_root: nil,
    configuration: CypressOnRails.configuration,
    rails_env: nil,
    middleware_stack: AUTO_DETECT,
    env: ENV,
    probes: {}
  )
    @env = env || {}
    @app_root = File.expand_path((app_root || default_app_root).to_s)
    @configuration = configuration
    @rails_env = (rails_env || default_rails_env).to_s
    @middleware_stack = middleware_stack.equal?(AUTO_DETECT) ? default_middleware_stack : middleware_stack
    @probes = probes || {}
    @results = nil
  end

  def run
    @results = [
      check_initializer,
      check_middleware,
      check_install_folder,
      check_vcr,
      check_server,
      check_framework,
      check_transactional_puma
    ].freeze
  end

  def results
    @results || run
  end

  def healthy?
    results.none?(&:fail?)
  end

  def exit_code
    healthy? ? 0 : 1
  end

  def to_h
    list = results
    {
      ok: list.none?(&:fail?),
      summary: {
        total: list.size,
        ok: list.count(&:ok?),
        warn: list.count(&:warn?),
        fail: list.count(&:fail?)
      },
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

  private

  # --- Check 1: Initializer present and loads ---

  def check_initializer
    path = File.join(@app_root, 'config', 'initializers', 'cypress_on_rails.rb')
    shown = display_path(path)
    unless File.file?(path)
      return build_result(:initializer, 'Initializer', :fail,
                          'Missing config/initializers/cypress_on_rails.rb',
                          fix: 'Run `bin/rails g cypress_on_rails:install` to create ' \
                               'config/initializers/cypress_on_rails.rb.',
                          details: { path: shown })
    end

    content = File.read(path, encoding: 'UTF-8')
    validate_initializer_load!(path, content)

    unless references_cypress_on_rails?(content)
      return build_result(:initializer, 'Initializer', :warn,
                          'config/initializers/cypress_on_rails.rb exists and parses, ' \
                          'but does not reference CypressOnRails',
                          fix: 'Add a `CypressOnRails.configure` block to config/initializers/cypress_on_rails.rb ' \
                               'or re-run `bin/rails g cypress_on_rails:install`.',
                          details: { path: shown })
    end

    build_result(:initializer, 'Initializer', :ok,
                 'Found and verified config/initializers/cypress_on_rails.rb',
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

  def validate_initializer_load!(path, content)
    if @probes[:initializer_loader]
      @probes[:initializer_loader].call(path)
    elsif defined?(RubyVM::InstructionSequence)
      RubyVM::InstructionSequence.compile(content, path)
    end
  end

  def references_cypress_on_rails?(content)
    content.each_line.any? do |line|
      /\b(?:CypressOnRails|CypressDev|Cypress)\b/.match?(self.class.strip_ruby_comment(line))
    end
  end

  # --- Check 2: Middleware actually mounted ---

  def check_middleware
    use_middleware = truthy?(@configuration.use_middleware?)
    in_production = (@rails_env == 'production')
    mounted = middleware_mounted?(@middleware_stack, 'CypressOnRails::Middleware')
    details = { env: @rails_env, use_middleware: use_middleware, mounted: mounted }

    return production_middleware_warning(details, mounted) if in_production && (mounted || use_middleware)
    return middleware_stack_unavailable_warning(details) if use_middleware && @middleware_stack.nil?
    return middleware_not_mounted_failure(details) if use_middleware && !mounted
    return unexpected_mounted_warning(details) if !use_middleware && mounted
    return middleware_disabled_result(details, in_production) unless use_middleware

    build_result(:middleware, 'Middleware', :ok,
                 "CypressOnRails::Middleware is mounted (env: #{@rails_env})",
                 details: details)
  end

  def production_middleware_warning(details, mounted)
    message = if mounted
                'WARNING: CypressOnRails::Middleware is mounted in production! ' \
                  'It can execute arbitrary Ruby code (remote code execution risk).'
              elsif @middleware_stack.nil?
                'WARNING: use_middleware is enabled in production (middleware stack unavailable to inspect).'
              else
                'WARNING: use_middleware is enabled in production, though CypressOnRails::Middleware ' \
                  'is not currently mounted.'
              end
    build_result(:middleware, 'Middleware', :warn, message,
                 fix: 'Set `c.use_middleware = !Rails.env.production?` in config/initializers/cypress_on_rails.rb ' \
                      'and restrict the gem to `group :development, :test`.',
                 details: details)
  end

  def middleware_stack_unavailable_warning(details)
    build_result(:middleware, 'Middleware', :warn,
                 'Unable to inspect middleware stack (Rails.application.middleware is unavailable)',
                 fix: 'Run `bin/rails cypress_on_rails:doctor` inside your Rails app to confirm ' \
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
      return build_result(:middleware, 'Middleware', :ok,
                          'CypressOnRails::Middleware is not mounted in production',
                          details: details)
    end

    build_result(:middleware, 'Middleware', :warn,
                 "use_middleware is false in #{@rails_env}; CypressOnRails::Middleware is not mounted",
                 fix: 'Set `c.use_middleware = !Rails.env.production?` in config/initializers/cypress_on_rails.rb ' \
                      '(or export the env var your initializer checks, such as `CYPRESS=1`).',
                 details: details)
  end

  # --- Check 3: install_folder exists and has post-#201 layout ---

  def check_install_folder
    install_path = resolved_install_folder
    unless install_path
      return build_result(:install_folder, 'Install folder', :fail,
                          'install_folder is not configured',
                          fix: 'Set `c.install_folder = Rails.root.join("e2e").to_s` ' \
                               'in config/initializers/cypress_on_rails.rb.')
    end

    shown = display_path(install_path)
    unless Dir.exist?(install_path)
      return build_result(:install_folder, 'Install folder', :fail,
                          "install_folder does not exist: #{shown}",
                          fix: 'Run `bin/rails g cypress_on_rails:install` or update `c.install_folder` ' \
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

    nested_warning = detect_nested_subdir_config_layout(install_path, shown, details)
    return nested_warning if nested_warning

    build_result(:install_folder, 'Install folder', :ok,
                 "#{shown} contains e2e_helper.rb and app_commands/",
                 details: details)
  end

  def check_missing_install_files(install_path, shown, details)
    legacy = detect_legacy_nested_layout(install_path)
    if legacy
      legacy_dir = display_path(legacy[:dir])
      return build_result(:install_folder, 'Install folder', :fail,
                          "Pre-1.20.0 layout detected: found #{legacy[:items].join(' and ')} under #{legacy_dir} " \
                          "instead of #{shown} root",
                          fix: "Follow the CHANGELOG 1.20.0 Migration Guide: move e2e_helper.rb and app_commands/ " \
                               "to #{shown}/ (`mv #{legacy_dir}/e2e_helper.rb #{legacy_dir}/app_commands #{shown}/`).",
                          details: details.merge(legacy_layout: true, legacy_dir: legacy_dir))
    end

    if !details[:e2e_helper] && File.file?(File.join(install_path, 'cypress_helper.rb'))
      return build_result(:install_folder, 'Install folder', :fail,
                          "Legacy cypress_helper.rb found in #{shown} without e2e_helper.rb",
                          fix: 'Rename cypress_helper.rb to e2e_helper.rb or re-run ' \
                               '`bin/rails g cypress_on_rails:install --install_with=skip` ' \
                               '(see CHANGELOG 1.20.0 Migration Guide).',
                          details: details.merge(legacy_layout: true))
    end

    missing = []
    missing << 'e2e_helper.rb' unless details[:e2e_helper]
    missing << 'app_commands/' unless details[:app_commands]
    build_result(:install_folder, 'Install folder', :fail,
                 "install_folder #{shown} is missing #{missing.join(' and ')} at its root",
                 fix: "Run `bin/rails g cypress_on_rails:install --install_folder=#{shown} --install_with=skip` " \
                      'to create the missing files.',
                 details: details)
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
    base = File.basename(install_path)
    return nil unless %w[cypress playwright].include?(base)

    parent_dir = File.dirname(install_path)
    return nil if framework_config_present?(install_path) || !framework_config_present?(parent_dir)

    parent_shown = display_path(parent_dir)
    build_result(:install_folder, 'Install folder', :warn,
                 "Pre-1.20.0 layout detected: install_folder points to #{shown} while framework config lives in " \
                 "#{parent_shown}",
                 fix: "Follow the CHANGELOG 1.20.0 Migration Guide: move e2e_helper.rb and app_commands/ to " \
                      "#{parent_shown}/ and point `c.install_folder` there.",
                 details: details.merge(legacy_layout: true, suggested_root: parent_shown))
  end

  def framework_config_present?(dir)
    %w[cypress playwright].any? do |name|
      CONFIG_EXTENSIONS.any? { |ext| File.file?(File.join(dir, "#{name}.config.#{ext}")) }
    end
  end

  # --- Check 4: VCR consistency ---

  def check_vcr
    use_insert = truthy?(@configuration.use_vcr_middleware?)
    use_cassette = truthy?(@configuration.use_vcr_use_cassette_middleware?)
    vcr_files = VcrScanner.new(install_path: resolved_install_folder, app_root: @app_root).usage_files
    details = {
      use_vcr_middleware: use_insert,
      use_vcr_use_cassette_middleware: use_cassette,
      usage_files: vcr_files
    }

    return both_vcr_middlewares_failure(details) if use_insert && use_cassette
    return missing_vcr_middleware_failure(details, vcr_files) if !use_insert && !use_cassette && !vcr_files.empty?
    return enabled_vcr_result(details, use_insert) if use_insert || use_cassette

    build_result(:vcr, 'VCR consistency', :ok,
                 'No VCR usage detected; VCR middleware disabled',
                 details: details)
  end

  def both_vcr_middlewares_failure(details)
    build_result(:vcr, 'VCR consistency', :fail,
                 'Both use_vcr_middleware and use_vcr_use_cassette_middleware are enabled (Railtie will raise)',
                 fix: 'Enable only one in config/initializers/cypress_on_rails.rb: ' \
                      '`c.use_vcr_middleware = !Rails.env.production?` OR ' \
                      '`c.use_vcr_use_cassette_middleware = !Rails.env.production?`.',
                 details: details)
  end

  def missing_vcr_middleware_failure(details, vcr_files)
    sample = format_file_list(vcr_files)
    build_result(:vcr, 'VCR consistency', :fail,
                 "VCR usage found in #{sample}, but neither VCR middleware is enabled",
                 fix: 'Add `c.use_vcr_middleware = !Rails.env.production?` (or ' \
                      '`c.use_vcr_use_cassette_middleware = !Rails.env.production?`) to ' \
                      'config/initializers/cypress_on_rails.rb.',
                 details: details)
  end

  def enabled_vcr_result(details, use_insert)
    option = use_insert ? 'use_vcr_middleware' : 'use_vcr_use_cassette_middleware'
    klass = use_insert ? 'CypressOnRails::Vcr::InsertEjectMiddleware' : 'CypressOnRails::Vcr::UseCassetteMiddleware'
    if @middleware_stack && @rails_env != 'production' && !middleware_mounted?(@middleware_stack, klass)
      return build_result(:vcr, 'VCR consistency', :warn,
                          "#{option} is enabled, but #{klass} is not mounted in Rails.application.middleware",
                          fix: 'Restart the Rails server after enabling VCR middleware in ' \
                               'config/initializers/cypress_on_rails.rb.',
                          details: details)
    end

    build_result(:vcr, 'VCR consistency', :ok,
                 "VCR middleware configured (#{option})",
                 details: details)
  end

  # --- Check 5: Server bootability ---

  def check_server
    ServerChecker.new(
      app_root: @app_root,
      configuration: @configuration,
      env: @env,
      probes: @probes
    ).call
  end

  # --- Check 6: Framework presence ---

  def check_framework
    FrameworkChecker.new(
      app_root: @app_root,
      install_path: resolved_install_folder,
      env: @env,
      probes: @probes
    ).call
  end

  # --- Check 7: transactional_server + threaded Puma warning ---

  def check_transactional_puma
    unless @configuration.transactional_server
      return build_result(:transactional_puma, 'Transactional server & Puma', :ok,
                          'transactional_server is disabled',
                          details: { transactional_server: false })
    end

    puma_path = File.join(@app_root, 'config', 'puma.rb')
    unless File.file?(puma_path)
      return build_result(:transactional_puma, 'Transactional server & Puma', :ok,
                          'transactional_server is enabled; no config/puma.rb found',
                          details: { transactional_server: true, puma_config: nil })
    end

    max_threads = PumaThreadsParser.new(env: @env).max_threads(File.read(puma_path, encoding: 'UTF-8'))
    details = { transactional_server: true, puma_config: display_path(puma_path), max_threads: max_threads }

    if max_threads && max_threads > 1
      return build_result(:transactional_puma, 'Transactional server & Puma', :warn,
                          "transactional_server is enabled while config/puma.rb configures up to #{max_threads} " \
                          'threads (multi-threaded Puma can isolate or hang transactional resets)',
                          fix: 'Set `RAILS_MAX_THREADS=1` (or `threads 1, 1` in config/puma.rb) or disable with ' \
                               '`c.transactional_server = false` in config/initializers/cypress_on_rails.rb.',
                          details: details)
    end

    message = if max_threads
                "transactional_server is enabled and config/puma.rb configures #{max_threads} thread"
              else
                'transactional_server is enabled; no threads > 1 configured in config/puma.rb'
              end
    build_result(:transactional_puma, 'Transactional server & Puma', :ok, message, details: details)
  rescue SystemCallError => e
    build_result(:transactional_puma, 'Transactional server & Puma', :warn,
                 "Could not read config/puma.rb: #{self.class.first_line(e.message)}",
                 fix: 'Check permissions on config/puma.rb or set `c.transactional_server = false`.')
  end

  # --- Shared helpers ---

  def build_result(id, name, status, message, fix: nil, details: {})
    Result.new(id: id, name: name, status: status, message: message, fix: fix, details: details)
  end

  def default_app_root
    return Rails.root.to_s if defined?(Rails) && Rails.respond_to?(:root) && Rails.root

    Dir.pwd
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

  def middleware_entry_matches?(entry, target_name)
    return true if entry.to_s == target_name
    return true if entry.respond_to?(:klass) && entry.klass.to_s == target_name
    return true if entry.respond_to?(:name) && entry.name.to_s == target_name

    false
  end

  def constantize_if_defined(name)
    name.split('::').reduce(Object) do |mod, part|
      return nil unless mod.const_defined?(part, false)

      mod.const_get(part, false)
    end
  end

  def resolved_install_folder
    raw = @configuration.install_folder
    return nil if raw.nil? || raw.to_s.strip.empty?

    File.expand_path(raw.to_s, @app_root)
  end

  def display_path(path)
    self.class.display_path(path, @app_root)
  end

  def format_file_list(files)
    return files.join(', ') if files.size <= 3

    "#{files.first(3).join(', ')} (+#{files.size - 3} more)"
  end

  def truthy?(value)
    ![nil, false].include?(value)
  end
end
