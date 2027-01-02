# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'json'
require 'rake'
require 'tmpdir'
require 'cypress_on_rails/doctor'
require 'cypress_on_rails/middleware'
require 'cypress_on_rails/vcr/insert_eject_middleware'
require 'cypress_on_rails/vcr/use_cassette_middleware'

RSpec.describe CypressOnRails::Doctor do
  let(:tmp_root) { Dir.mktmpdir('cpor-doctor-spec') }
  let(:config) { CypressOnRails::Configuration.new }
  let(:default_probes) do
    {
      port_checker: ->(_host, _port) { :free },
      http_checker: ->(_host, _port, _path) { { ok: true, code: 200 } }
    }
  end

  before { build_healthy_app(tmp_root, config) }
  after { FileUtils.rm_rf(tmp_root) }

  def write_app_file(rel_path, content = '', executable: false)
    full_path = File.join(tmp_root, rel_path)
    FileUtils.mkdir_p(File.dirname(full_path))
    File.write(full_path, content)
    FileUtils.chmod(0o755, full_path) if executable
    full_path
  end

  def build_healthy_app(root, cfg)
    cfg.install_folder = File.join(root, 'e2e')
    cfg.use_middleware = true
    cfg.use_vcr_middleware = false
    cfg.use_vcr_use_cassette_middleware = false
    cfg.server_port = nil
    cfg.transactional_server = true

    write_app_file('config/initializers/cypress_on_rails.rb', "CypressOnRails.configure { |c| c.install_folder = 'e2e' }\n")
    write_app_file('e2e/e2e_helper.rb', "# helper\n")
    write_app_file('e2e/app_commands/clean.rb', "if defined?(VCR)\n  VCR.eject_cassette\n  VCR.turn_off!\nend\n")
    write_app_file('bin/rails', "#!/usr/bin/env ruby\n", executable: true)
    write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3' }))
    write_app_file('node_modules/.bin/cypress', "#!/bin/sh\necho 14.0.3\n", executable: true)
    write_app_file('node_modules/cypress/package.json', JSON.generate(name: 'cypress', version: '14.0.3'))
    write_app_file('config/puma.rb', "threads_count = ENV.fetch('RAILS_MAX_THREADS', 1)\nthreads threads_count, threads_count\n")
  end

  def build_doctor(rails_env: 'test', middleware_stack: [CypressOnRails::Middleware], env: {}, probes: {}, boot_error: nil)
    described_class.new(
      app_root: tmp_root,
      configuration: config,
      rails_env: rails_env,
      middleware_stack: middleware_stack,
      env: env,
      probes: default_probes.merge(probes),
      boot_error: boot_error
    )
  end

  def check_result(doctor, id)
    doctor.run.find { |result| result.id == id }
  end

  describe 'when the setup is completely healthy' do
    it 'passes all 7 checks, formats human text with checkmarks, and emits valid JSON' do
      doctor = build_doctor
      results = doctor.run

      aggregate_failures do
        expect(results.size).to eq(7)
        expect(results).to all(be_ok)
        expect(doctor).to be_healthy
        expect(doctor.exit_code).to eq(0)
      end

      expect(doctor.report(json: false)).to include(
        '✅ Initializer:', '✅ Middleware:', '✅ Install folder:', '✅ VCR consistency:',
        '✅ Server bootability:', '✅ Framework presence:', '✅ Transactional server & Puma:',
        'Summary: 7 passed, 0 warnings, 0 failed'
      )

      parsed = JSON.parse(doctor.report(json: true))
      expect(parsed['ok']).to be(true)
      expect(parsed['summary']).to eq('total' => 7, 'ok' => 7, 'warn' => 0, 'fail' => 0)
      expect(parsed['checks'].map { |check| check['id'] }).to eq(
        %w[initializer middleware install_folder vcr server framework transactional_puma]
      )
    end
  end

  describe 'Check 1: Initializer' do
    it 'passes when config/initializers/cypress_on_rails.rb exists and loads cleanly' do
      result = check_result(build_doctor, :initializer)
      expect(result).to be_ok
    end

    it 'fails when the initializer is missing' do
      FileUtils.rm_f(File.join(tmp_root, 'config/initializers/cypress_on_rails.rb'))
      doctor = build_doctor
      result = check_result(doctor, :initializer)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.fix).to include('cypress_on_rails:install')
        expect(doctor.exit_code).to eq(1)
      end
    end

    it 'fails when the initializer has a syntax error' do
      write_app_file('config/initializers/cypress_on_rails.rb', "CypressOnRails.configure do |c|\n  c.api_prefix = (\n")
      result = check_result(build_doctor, :initializer)

      expect(result).to be_fail
      expect(result.message).to include('Syntax error')
    end

    it 'fails when loading the initializer raises a boot or loader error' do
      err = RuntimeError.new('boom')
      err.set_backtrace(["#{tmp_root}/config/initializers/cypress_on_rails.rb:3:in '<main>'"])
      result = check_result(build_doctor(boot_error: err), :initializer)

      expect(result).to be_fail
      expect(result.message).to include('Failed to load', 'RuntimeError', 'boom')
    end

    it 'warns when the initializer parses but does not reference CypressOnRails' do
      write_app_file('config/initializers/cypress_on_rails.rb', "# empty placeholder\n")
      doctor = build_doctor
      result = check_result(doctor, :initializer)

      aggregate_failures do
        expect(result).to be_warn
        expect(doctor.exit_code).to eq(0)
        expect(doctor.report(json: false)).to include('Summary: 6 passed, 1 warning, 0 failed')
      end
    end
  end

  describe 'Check 2: Middleware' do
    it 'passes when CypressOnRails::Middleware is mounted via wrapper objects' do
      wrapper = Struct.new(:klass).new(CypressOnRails::Middleware)
      expect(check_result(build_doctor(middleware_stack: [wrapper]), :middleware)).to be_ok
    end

    it 'fails when use_middleware is true but middleware is not mounted' do
      doctor = build_doctor(middleware_stack: [])
      expect(check_result(doctor, :middleware)).to be_fail
      expect(doctor.exit_code).to eq(1)
    end

    it 'fails cleanly when a Rails boot error prevented middleware verification' do
      err = RuntimeError.new('Configure only one VCR middleware')
      result = check_result(build_doctor(middleware_stack: [], boot_error: err), :middleware)

      expect(result).to be_fail
      expect(result.message).to include('Rails failed to finish booting')
    end

    it 'warns loudly when middleware is mounted in production' do
      config.use_middleware = true
      result = check_result(build_doctor(rails_env: 'production', middleware_stack: [CypressOnRails::Middleware]), :middleware)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('WARNING', 'production', 'arbitrary Ruby')
        expect(result.fix).to include('!Rails.env.production?')
      end
    end

    it 'passes in production when disabled and unmounted, and warns when disabled in test' do
      config.use_middleware = false
      expect(check_result(build_doctor(rails_env: 'production', middleware_stack: []), :middleware)).to be_ok
      expect(check_result(build_doctor(rails_env: 'test', middleware_stack: []), :middleware)).to be_warn
    end

    it 'warns when middleware stack is unavailable or mounted despite use_middleware false' do
      expect(check_result(build_doctor(middleware_stack: nil), :middleware)).to be_warn
      config.use_middleware = false
      expect(check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware]), :middleware)).to be_warn
    end
  end

  describe 'Check 3: Install folder' do
    it 'fails when install_folder is blank or missing' do
      config.install_folder = ''
      expect(check_result(build_doctor, :install_folder)).to be_fail

      config.install_folder = File.join(tmp_root, 'missing_e2e')
      expect(check_result(build_doctor, :install_folder)).to be_fail
    end

    it 'fails and suggests CHANGELOG 1.20.0 migration when pre-#201 nested layout is detected' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e'))
      write_app_file('e2e/cypress/e2e_helper.rb', "# old helper\n")
      write_app_file('e2e/cypress/app_commands/clean.rb', "# clean\n")

      result = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Pre-1.20.0 layout detected', 'e2e/cypress')
        expect(result.fix).to include('CHANGELOG 1.20.0 Migration Guide')
      end
    end

    it 'fails for legacy cypress_helper.rb or missing app_commands/' do
      FileUtils.rm_f(File.join(tmp_root, 'e2e/e2e_helper.rb'))
      write_app_file('e2e/cypress_helper.rb', "# old\n")
      expect(check_result(build_doctor, :install_folder).fix).to include('CHANGELOG 1.20.0')

      FileUtils.rm_f(File.join(tmp_root, 'e2e/cypress_helper.rb'))
      FileUtils.rm_rf(File.join(tmp_root, 'e2e/app_commands'))
      expect(check_result(build_doctor, :install_folder).message).to include('missing e2e_helper.rb and app_commands/')
    end

    it 'warns when install_folder points to a framework subdir while config lives in parent' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e'))
      write_app_file('e2e/cypress.config.js', "module.exports = {}\n")
      write_app_file('e2e/cypress/e2e_helper.rb', "# helper\n")
      write_app_file('e2e/cypress/app_commands/clean.rb', "# clean\n")
      config.install_folder = File.join(tmp_root, 'e2e/cypress')

      result = check_result(build_doctor, :install_folder)
      expect(result).to be_warn
      expect(result.fix).to include('CHANGELOG 1.20.0 Migration Guide')
    end
  end

  describe 'Check 4: VCR consistency' do
    it 'ignores generated clean.rb, playwright on-rails.js helpers, and commented VCR lines' do
      write_app_file('e2e/playwright/support/on-rails.js', "const appVcrInsertCassette = () => '/__e2e__/vcr/insert'\n")
      write_app_file('e2e/cypress/e2e/home.cy.js', "// cy.vcr_insert_cassette('ignored')\ncy.visit('/')\n")

      result = check_result(build_doctor, :vcr)
      expect(result).to be_ok
      expect(result.details[:usage_files]).to be_empty
    end

    it 'fails recommending use_vcr_middleware when explicit insert/eject calls lack VCR middleware' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      result = check_result(build_doctor, :vcr)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('e2e/cypress/e2e/using_vcr.cy.js')
        expect(result.fix).to include('c.use_vcr_middleware = !Rails.env.production?')
        expect(result.fix).not_to include('use_vcr_use_cassette_middleware')
      end
    end

    it 'fails when explicit insert/eject calls are paired with only use_vcr_use_cassette_middleware' do
      write_app_file('e2e/playwright/e2e/vcr.spec.js', "await appVcrInsertCassette('cats')\n")
      config.use_vcr_use_cassette_middleware = true
      stack = [CypressOnRails::Middleware, CypressOnRails::Vcr::UseCassetteMiddleware]

      result = check_result(build_doctor(middleware_stack: stack), :vcr)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('does not expose insert/eject endpoints')
        expect(result.fix).to include('c.use_vcr_middleware = !Rails.env.production?')
      end
    end

    it 'fails when both VCR middlewares are enabled' do
      config.use_vcr_middleware = true
      config.use_vcr_use_cassette_middleware = true

      result = check_result(build_doctor, :vcr)
      expect(result).to be_fail
      expect(result.message).to include('Both use_vcr_middleware and use_vcr_use_cassette_middleware')
    end

    it 'passes for matching insert/eject or automatic use_cassette setups and warns when unmounted' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      config.use_vcr_middleware = true
      expect(check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware, CypressOnRails::Vcr::InsertEjectMiddleware]), :vcr)).to be_ok
      expect(check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware]), :vcr)).to be_warn

      FileUtils.rm_f(File.join(tmp_root, 'e2e/cypress/e2e/using_vcr.cy.js'))
      config.use_vcr_middleware = false
      config.use_vcr_use_cassette_middleware = true
      expect(check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware, CypressOnRails::Vcr::UseCassetteMiddleware]), :vcr)).to be_ok
    end
  end

  describe 'Check 5: Server bootability' do
    it 'fails when bin/rails is missing or not executable' do
      FileUtils.chmod(0o644, File.join(tmp_root, 'bin/rails'))
      expect(check_result(build_doctor, :server)).to be_fail

      FileUtils.rm_f(File.join(tmp_root, 'bin/rails'))
      expect(check_result(build_doctor, :server)).to be_fail
    end

    it 'passes when CYPRESS_RAILS_PORT is set and free, and fails for invalid ports or bind errors' do
      expect(check_result(build_doctor(env: { 'CYPRESS_RAILS_PORT' => '5017' }), :server)).to be_ok

      config.server_port = 'not-a-port'
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_port = 80
      probes = { port_checker: ->(_host, _port) { [:error, 'Errno::EACCES: Permission denied'] } }
      expect(check_result(build_doctor(probes: probes), :server)).to be_fail
    end

    it 'warns (not ok) when configured port is occupied even if readiness path responds 200' do
      config.server_port = 5017
      config.server_readiness_path = '/up'
      probes = {
        port_checker: ->(_host, _port) { :in_use },
        http_checker: ->(_host, _port, path) { { ok: path == '/up', code: 200 } }
      }

      doctor = build_doctor(probes: probes)
      result = check_result(doctor, :server)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('already in use', '/up', 'HTTP 200', 'cannot bind')
        expect(doctor.exit_code).to eq(0)
      end
    end

    it 'fails when configured port is occupied and readiness path fails' do
      config.server_port = 5017
      probes = {
        port_checker: ->(_host, _port) { :in_use },
        http_checker: ->(_host, _port, _path) { { ok: false, code: 500, error: 'HTTP 500' } }
      }

      result = check_result(build_doctor(probes: probes), :server)
      expect(result).to be_fail
      expect(result.message).to include('Port 5017', 'HTTP 500')
    end
  end

  describe 'Check 6: Framework presence' do
    it 'passes and prints versions for both cypress and playwright from node_modules' do
      write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3', '@playwright/test': '^1.50.1' }))
      write_app_file('node_modules/.bin/playwright', "#!/bin/sh\necho 1.50.1\n", executable: true)
      write_app_file('node_modules/@playwright/test/package.json', JSON.generate(name: '@playwright/test', version: '1.50.1'))

      result = check_result(build_doctor, :framework)
      expect(result).to be_ok
      expect(result.message).to include('cypress 14.0.3', 'playwright 1.50.1')
    end

    it 'resolves a PATH-only binary via bounded subprocess and warns on non-zero exit or timeout' do
      FileUtils.rm_rf(File.join(tmp_root, 'node_modules'))
      bin_dir = File.join(tmp_root, 'fake_bin')

      write_app_file('fake_bin/cypress', "#!/bin/sh\necho 'Cypress package version: 14.2.0'\n", executable: true)
      ok_result = check_result(build_doctor(env: { 'PATH' => bin_dir }), :framework)
      write_app_file('fake_bin/cypress', "#!/bin/sh\nexit 1\n", executable: true)
      fail_ver = check_result(build_doctor(env: { 'PATH' => bin_dir }), :framework)
      write_app_file('fake_bin/cypress', "#!/bin/sh\nsleep 5\n", executable: true)
      slow_ver = check_result(build_doctor(env: { 'PATH' => bin_dir }, probes: { version_timeout: 0.1 }), :framework)

      aggregate_failures do
        expect(ok_result).to be_ok
        expect(ok_result.message).to include('cypress 14.2.0')
        expect(fail_ver).to be_warn
        expect(fail_ver.message).to include('exited with status 1')
        expect(slow_ver).to be_warn
        expect(slow_ver.message).to include('timed out')
      end
    end

    it 'fails when package.json is missing, invalid, lists no framework, or binary is absent' do
      FileUtils.rm_rf(File.join(tmp_root, 'node_modules'))
      expect(check_result(build_doctor(env: { 'PATH' => '' }), :framework)).to be_fail

      write_app_file('package.json', JSON.generate(devDependencies: { eslint: '^9.0.0' }))
      expect(check_result(build_doctor, :framework)).to be_fail

      write_app_file('package.json', '{ invalid json')
      expect(check_result(build_doctor, :framework)).to be_fail

      FileUtils.rm_f(File.join(tmp_root, 'package.json'))
      expect(check_result(build_doctor, :framework)).to be_fail
    end

    it 'warns when one declared framework binary is present and another is missing' do
      write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3', playwright: '^1.50.1' }))
      result = check_result(build_doctor(env: { 'PATH' => '' }), :framework)
      expect(result).to be_warn
      expect(result.message).to include('Found cypress 14.0.3', 'binary not found for playwright')
    end
  end

  describe 'Check 7: Transactional server & Puma' do
    it 'warns on Rails 8, Rails 6.1, inline ENV.fetch, and single-arg ENV.fetch threads > 1' do
      write_app_file('config/puma.rb', "threads_count = ENV.fetch(\"RAILS_MAX_THREADS\", 3)\nthreads threads_count, threads_count\n")
      expect(check_result(build_doctor, :transactional_puma)).to be_warn

      write_app_file(
        'config/puma.rb',
        "max_threads_count = ENV.fetch(\"RAILS_MAX_THREADS\") { 5 }\n" \
        "min_threads_count = ENV.fetch(\"RAILS_MIN_THREADS\") { max_threads_count }\n" \
        "threads min_threads_count, max_threads_count\n"
      )
      expect(check_result(build_doctor, :transactional_puma).message).to include('up to 5 threads')

      write_app_file('config/puma.rb', "threads 1, ENV.fetch(\"RAILS_MAX_THREADS\")\n")
      expect(check_result(build_doctor(env: { 'RAILS_MAX_THREADS' => '5' }), :transactional_puma).message).to include('up to 5 threads')
    end

    it 'warns as indeterminate rather than passing when max threads cannot be resolved' do
      write_app_file('config/puma.rb', "threads 1, ENV.fetch(\"RAILS_MAX_THREADS\")\n")
      result = check_result(build_doctor(env: {}), :transactional_puma)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('dynamic thread maximum')
        expect(result.details[:max_threads]).to eq('indeterminate')
      end
    end

    it 'passes when RAILS_MAX_THREADS=1, threads 1, 1, transactional_server disabled, or puma.rb absent' do
      write_app_file('config/puma.rb', "threads_count = ENV.fetch(\"RAILS_MAX_THREADS\", 3)\nthreads threads_count, threads_count\n")
      expect(check_result(build_doctor(env: { 'RAILS_MAX_THREADS' => '1' }), :transactional_puma)).to be_ok

      write_app_file('config/puma.rb', "# threads 5, 5\nthreads 1, 1\n")
      expect(check_result(build_doctor, :transactional_puma)).to be_ok

      config.transactional_server = false
      write_app_file('config/puma.rb', "threads 1, 5\n")
      expect(check_result(build_doctor, :transactional_puma)).to be_ok

      config.transactional_server = true
      FileUtils.rm_f(File.join(tmp_root, 'config/puma.rb'))
      expect(check_result(build_doctor, :transactional_puma)).to be_ok
    end
  end

  describe '.json_output?' do
    it 'detects DOCTOR_JSON, --json in ARGV, and task format arguments' do
      aggregate_failures do
        expect(described_class.json_output?(argv: [], env: {})).to be(false)
        expect(described_class.json_output?(argv: ['--json'], env: {})).to be(true)
        expect(described_class.json_output?(argv: [], env: { 'DOCTOR_JSON' => '1' })).to be(true)
        expect(described_class.json_output?(argv: [], env: {}, format: 'json')).to be(true)
      end
    end
  end

  describe 'rake task cypress_on_rails:doctor' do
    def with_fresh_rake_app(env_action = nil)
      original_app = Rake.application
      Rake.application = Rake::Application.new
      Rake::Task.define_task(:environment) { env_action&.call }
      load File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__)
      yield
    ensure
      Rake.application = original_app
    end

    it 'prints human output and succeeds when doctor is healthy' do
      doctor = instance_double(described_class, run: [], report: 'ALL OK', healthy?: true, exit_code: 0)
      allow(described_class).to receive(:new).with(boot_error: nil).and_return(doctor)

      with_fresh_rake_app do
        expect { Rake::Task['cypress_on_rails:doctor'].invoke }.to output("ALL OK\n").to_stdout
      end
      expect(doctor).to have_received(:report).with(json: false)
    end

    it 'rescues :environment boot errors, emits JSON, and exits non-zero' do
      boot_err = RuntimeError.new('Configure only one VCR middleware')
      doctor = instance_double(described_class, run: [], report: '{"ok":false}', healthy?: false, exit_code: 1)
      allow(described_class).to receive(:new).with(boot_error: boot_err).and_return(doctor)

      with_fresh_rake_app(-> { raise boot_err }) do
        expect do
          expect { Rake::Task['cypress_on_rails:doctor'].invoke('json') }.to raise_error(SystemExit) do |err|
            expect(err.status).to eq(1)
          end
        end.to output("{\"ok\":false}\n").to_stdout
      end
      expect(doctor).to have_received(:report).with(json: true)
    end
  end
end
