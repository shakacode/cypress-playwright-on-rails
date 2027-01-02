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

  before do
    build_healthy_app(tmp_root, config)
  end

  after do
    FileUtils.rm_rf(tmp_root)
  end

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

  def build_doctor(rails_env: 'test', middleware_stack: [CypressOnRails::Middleware], env: {}, probes: {})
    described_class.new(
      app_root: tmp_root,
      configuration: config,
      rails_env: rails_env,
      middleware_stack: middleware_stack,
      env: env,
      probes: default_probes.merge(probes)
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

      text = doctor.report(json: false)
      expect(text).to include('✅ Initializer:', '✅ Middleware:', '✅ Install folder:',
                              '✅ VCR consistency:', '✅ Server bootability:',
                              '✅ Framework presence:', '✅ Transactional server & Puma:',
                              'Summary: 7 passed, 0 warnings, 0 failed')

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
      expect(result.message).to include('config/initializers/cypress_on_rails.rb')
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

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Syntax error')
        expect(result.fix).to include('Fix the syntax error')
      end
    end

    it 'fails when loading the initializer raises an error' do
      loader = ->(_path) { raise LoadError, 'cannot load such file -- missing_dep' }
      result = check_result(build_doctor(probes: { initializer_loader: loader }), :initializer)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Failed to load', 'LoadError')
      end
    end

    it 'warns when the initializer parses but does not reference CypressOnRails' do
      write_app_file('config/initializers/cypress_on_rails.rb', "# empty placeholder\n")
      doctor = build_doctor
      result = check_result(doctor, :initializer)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('does not reference CypressOnRails')
        expect(doctor.exit_code).to eq(0)
      end
    end
  end

  describe 'Check 2: Middleware' do
    it 'passes when CypressOnRails::Middleware is mounted via middleware wrapper objects' do
      wrapper = Struct.new(:klass).new(CypressOnRails::Middleware)
      result = check_result(build_doctor(middleware_stack: [wrapper]), :middleware)

      expect(result).to be_ok
    end

    it 'fails when use_middleware is true but middleware is not mounted' do
      doctor = build_doctor(middleware_stack: [])
      result = check_result(doctor, :middleware)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('not mounted')
        expect(doctor.exit_code).to eq(1)
      end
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

    it 'passes in production when use_middleware is false and middleware is not mounted' do
      config.use_middleware = false
      result = check_result(build_doctor(rails_env: 'production', middleware_stack: []), :middleware)

      expect(result).to be_ok
      expect(result.message).to include('not mounted in production')
    end

    it 'warns when use_middleware is false outside production' do
      config.use_middleware = false
      result = check_result(build_doctor(rails_env: 'test', middleware_stack: []), :middleware)

      expect(result).to be_warn
      expect(result.message).to include('use_middleware is false in test')
    end

    it 'warns when middleware stack is unavailable outside Rails' do
      result = check_result(build_doctor(middleware_stack: nil), :middleware)

      expect(result).to be_warn
      expect(result.message).to include('Rails.application.middleware is unavailable')
    end

    it 'warns when middleware is mounted despite use_middleware being false' do
      config.use_middleware = false
      result = check_result(build_doctor(rails_env: 'test', middleware_stack: [CypressOnRails::Middleware]), :middleware)

      expect(result).to be_warn
      expect(result.message).to include('even though use_middleware is false')
    end
  end

  describe 'Check 3: Install folder' do
    it 'fails when install_folder is blank' do
      config.install_folder = ''
      result = check_result(build_doctor, :install_folder)

      expect(result).to be_fail
      expect(result.message).to include('not configured')
    end

    it 'fails when install_folder does not exist' do
      config.install_folder = File.join(tmp_root, 'missing_e2e')
      result = check_result(build_doctor, :install_folder)

      expect(result).to be_fail
      expect(result.message).to include('does not exist')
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
        expect(result.details[:legacy_layout]).to be(true)
      end
    end

    it 'fails when legacy cypress_helper.rb exists without e2e_helper.rb' do
      FileUtils.rm_f(File.join(tmp_root, 'e2e/e2e_helper.rb'))
      write_app_file('e2e/cypress_helper.rb', "# old\n")

      result = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('cypress_helper.rb')
        expect(result.fix).to include('CHANGELOG 1.20.0')
      end
    end

    it 'fails when root files are missing without a legacy layout' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e/app_commands'))
      result = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('missing app_commands/')
        expect(result.fix).to include('cypress_on_rails:install')
      end
    end

    it 'warns when install_folder points to a framework subdir while config lives in its parent' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e'))
      write_app_file('e2e/cypress.config.js', "module.exports = {}\n")
      write_app_file('e2e/cypress/e2e_helper.rb', "# helper\n")
      write_app_file('e2e/cypress/app_commands/clean.rb', "# clean\n")
      config.install_folder = File.join(tmp_root, 'e2e/cypress')

      result = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('Pre-1.20.0 layout detected')
        expect(result.fix).to include('CHANGELOG 1.20.0 Migration Guide')
      end
    end
  end

  describe 'Check 4: VCR consistency' do
    it 'ignores generated clean.rb, playwright on-rails.js helpers, and commented VCR lines' do
      write_app_file(
        'e2e/playwright/support/on-rails.js',
        "const appVcrInsertCassette = () => context.post('/__e2e__/vcr/insert')\n"
      )
      write_app_file('e2e/cypress/e2e/home.cy.js', "// cy.vcr_insert_cassette('ignored')\ncy.visit('/')\n")

      result = check_result(build_doctor, :vcr)

      expect(result).to be_ok
      expect(result.details[:usage_files]).to be_empty
    end

    it 'fails with initializer line when vcr_insert_cassette is used without VCR middleware enabled' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")

      doctor = build_doctor
      result = check_result(doctor, :vcr)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('e2e/cypress/e2e/using_vcr.cy.js', 'neither VCR middleware is enabled')
        expect(result.fix).to include('c.use_vcr_middleware = !Rails.env.production?')
        expect(doctor.exit_code).to eq(1)
      end
    end

    it 'fails when Playwright appVcrInsertCassette is called without VCR middleware enabled' do
      write_app_file('e2e/playwright/e2e/vcr.spec.js', "await appVcrInsertCassette('cats')\n")

      result = check_result(build_doctor, :vcr)

      expect(result).to be_fail
      expect(result.message).to include('e2e/playwright/e2e/vcr.spec.js')
    end

    it 'fails when both VCR middlewares are enabled' do
      config.use_vcr_middleware = true
      config.use_vcr_use_cassette_middleware = true

      result = check_result(build_doctor, :vcr)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Both use_vcr_middleware and use_vcr_use_cassette_middleware')
        expect(result.fix).to include('Enable only one')
      end
    end

    it 'passes when use_vcr_middleware is enabled and mounted alongside VCR usage' do
      config.use_vcr_middleware = true
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      stack = [CypressOnRails::Middleware, CypressOnRails::Vcr::InsertEjectMiddleware]

      result = check_result(build_doctor(middleware_stack: stack), :vcr)

      expect(result).to be_ok
      expect(result.message).to include('use_vcr_middleware')
    end

    it 'warns when use_vcr_middleware is enabled in config but not mounted in Rails middleware stack' do
      config.use_vcr_middleware = true
      result = check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware]), :vcr)

      expect(result).to be_warn
      expect(result.message).to include('InsertEjectMiddleware is not mounted')
    end
  end

  describe 'Check 5: Server bootability' do
    it 'fails when bin/rails is missing' do
      FileUtils.rm_f(File.join(tmp_root, 'bin/rails'))
      result = check_result(build_doctor, :server)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('bin/rails not found')
        expect(result.fix).to include('app:update:bin')
      end
    end

    it 'fails when bin/rails is not executable' do
      FileUtils.chmod(0o644, File.join(tmp_root, 'bin/rails'))
      result = check_result(build_doctor, :server)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('not executable')
        expect(result.fix).to include('chmod +x bin/rails')
      end
    end

    it 'passes when CYPRESS_RAILS_PORT is set and free' do
      result = check_result(build_doctor(env: { 'CYPRESS_RAILS_PORT' => '5017' }), :server)

      expect(result).to be_ok
      expect(result.message).to include('port 5017', 'CYPRESS_RAILS_PORT', 'is free')
    end

    it 'fails when configured port is invalid' do
      config.server_port = 'not-a-port'
      result = check_result(build_doctor, :server)

      expect(result).to be_fail
      expect(result.message).to include('is invalid')
    end

    it 'passes when configured port is in use and readiness path responds 200' do
      config.server_port = 5017
      config.server_readiness_path = '/up'
      probes = {
        port_checker: ->(_host, _port) { :in_use },
        http_checker: ->(_host, _port, path) { { ok: path == '/up', code: 200 } }
      }

      result = check_result(build_doctor(probes: probes), :server)

      expect(result).to be_ok
      expect(result.message).to include('server already running', '/up', 'HTTP 200')
    end

    it 'fails when configured port is in use and readiness path fails' do
      config.server_port = 5017
      config.server_readiness_path = '/health'
      probes = {
        port_checker: ->(_host, _port) { :in_use },
        http_checker: ->(_host, _port, _path) { { ok: false, code: 500, error: 'HTTP 500' } }
      }

      result = check_result(build_doctor(probes: probes), :server)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Port 5017', 'in use', 'HTTP 500')
        expect(result.fix).to include('CYPRESS_RAILS_PORT')
      end
    end

    it 'fails when binding the configured port raises a system error' do
      config.server_port = 80
      probes = { port_checker: ->(_host, _port) { [:error, 'Errno::EACCES: Permission denied'] } }

      result = check_result(build_doctor(probes: probes), :server)

      expect(result).to be_fail
      expect(result.message).to include('Cannot bind port 80', 'Errno::EACCES')
    end
  end

  describe 'Check 6: Framework presence' do
    it 'passes and prints versions for both cypress and playwright from node_modules' do
      write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3', '@playwright/test': '^1.50.1' }))
      write_app_file('node_modules/.bin/playwright', "#!/bin/sh\necho Version 1.50.1\n", executable: true)
      write_app_file('node_modules/@playwright/test/package.json', JSON.generate(name: '@playwright/test', version: '1.50.1'))

      result = check_result(build_doctor, :framework)

      aggregate_failures do
        expect(result).to be_ok
        expect(result.message).to include('cypress 14.0.3', 'playwright 1.50.1')
      end
    end

    it 'resolves binary from PATH and queries version when node_modules lacks package.json' do
      FileUtils.rm_rf(File.join(tmp_root, 'node_modules'))
      bin_dir = File.join(tmp_root, 'fake_bin')
      write_app_file('fake_bin/cypress', "#!/bin/sh\necho 14.2.0\n", executable: true)
      runner = ->(_bin, _flag) { "Cypress package version: 14.2.0\n" }

      result = check_result(build_doctor(env: { 'PATH' => bin_dir }, probes: { command_runner: runner }), :framework)

      expect(result).to be_ok
      expect(result.message).to include('cypress 14.2.0')
    end

    it 'fails when no package.json exists' do
      FileUtils.rm_f(File.join(tmp_root, 'package.json'))
      result = check_result(build_doctor, :framework)

      expect(result).to be_fail
      expect(result.message).to include('No package.json found')
    end

    it 'fails when package.json contains invalid JSON' do
      write_app_file('package.json', '{ invalid json')
      result = check_result(build_doctor, :framework)

      expect(result).to be_fail
      expect(result.message).to include('Could not parse package.json')
    end

    it 'fails when package.json lists neither cypress nor playwright' do
      write_app_file('package.json', JSON.generate(devDependencies: { eslint: '^9.0.0' }))
      result = check_result(build_doctor, :framework)

      expect(result).to be_fail
      expect(result.message).to include('Neither cypress nor playwright')
    end

    it 'fails when framework is in package.json but binary is not resolvable' do
      FileUtils.rm_rf(File.join(tmp_root, 'node_modules'))
      result = check_result(build_doctor(env: { 'PATH' => '' }), :framework)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('cypress declared in package.json', 'binary not found')
        expect(result.fix).to include('yarn install')
      end
    end

    it 'warns when one declared framework binary is present and another is missing' do
      write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3', playwright: '^1.50.1' }))
      result = check_result(build_doctor(env: { 'PATH' => '' }), :framework)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('Found cypress 14.0.3', 'binary not found for playwright')
      end
    end
  end

  describe 'Check 7: Transactional server & Puma' do
    it 'warns when transactional_server is enabled and Rails 8 puma.rb defaults to 3 threads' do
      write_app_file('config/puma.rb', "threads_count = ENV.fetch(\"RAILS_MAX_THREADS\", 3)\nthreads threads_count, threads_count\n")
      doctor = build_doctor
      result = check_result(doctor, :transactional_puma)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('up to 3 threads')
        expect(result.fix).to include('RAILS_MAX_THREADS=1', 'transactional_server = false')
        expect(doctor.exit_code).to eq(0)
      end
    end

    it 'warns when Rails 6.1 puma.rb block default sets 5 threads' do
      write_app_file(
        'config/puma.rb',
        "max_threads_count = ENV.fetch(\"RAILS_MAX_THREADS\") { 5 }\n" \
        "min_threads_count = ENV.fetch(\"RAILS_MIN_THREADS\") { max_threads_count }\n" \
        "threads min_threads_count, max_threads_count\n"
      )
      result = check_result(build_doctor, :transactional_puma)

      expect(result).to be_warn
      expect(result.message).to include('up to 5 threads')
    end

    it 'warns for inline ENV.fetch threads arguments with max > 1' do
      write_app_file(
        'config/puma.rb',
        "threads ENV.fetch('RAILS_MIN_THREADS', 1), ENV.fetch('RAILS_MAX_THREADS', '4')\n"
      )
      result = check_result(build_doctor, :transactional_puma)

      expect(result).to be_warn
      expect(result.message).to include('up to 4 threads')
    end

    it 'passes when RAILS_MAX_THREADS=1 overrides a higher puma.rb default' do
      write_app_file('config/puma.rb', "threads_count = ENV.fetch(\"RAILS_MAX_THREADS\", 3)\nthreads threads_count, threads_count\n")
      result = check_result(build_doctor(env: { 'RAILS_MAX_THREADS' => '1' }), :transactional_puma)

      expect(result).to be_ok
      expect(result.message).to include('1 thread')
    end

    it 'passes when transactional_server is disabled even with threaded Puma' do
      config.transactional_server = false
      write_app_file('config/puma.rb', "threads 1, 5\n")
      result = check_result(build_doctor, :transactional_puma)

      expect(result).to be_ok
      expect(result.message).to include('transactional_server is disabled')
    end

    it 'passes when config/puma.rb does not exist' do
      FileUtils.rm_f(File.join(tmp_root, 'config/puma.rb'))
      result = check_result(build_doctor, :transactional_puma)

      expect(result).to be_ok
      expect(result.message).to include('no config/puma.rb found')
    end

    it 'ignores commented-out threads directives in config/puma.rb' do
      write_app_file('config/puma.rb', "# threads 5, 5\nthreads 1, 1\n")
      result = check_result(build_doctor, :transactional_puma)

      expect(result).to be_ok
    end
  end

  describe '.json_output?' do
    it 'detects DOCTOR_JSON, --json in ARGV, and task format arguments' do
      aggregate_failures do
        expect(described_class.json_output?(argv: [], env: {})).to be(false)
        expect(described_class.json_output?(argv: ['--json'], env: {})).to be(true)
        expect(described_class.json_output?(argv: [], env: { 'DOCTOR_JSON' => '1' })).to be(true)
        expect(described_class.json_output?(argv: [], env: { 'DOCTOR_JSON' => 'true' })).to be(true)
        expect(described_class.json_output?(argv: [], env: {}, format: 'json')).to be(true)
      end
    end
  end

  describe 'rake task cypress_on_rails:doctor' do
    def with_fresh_rake_app
      original_app = Rake.application
      Rake.application = Rake::Application.new
      Rake::Task.define_task(:environment)
      load File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__)
      yield
    ensure
      Rake.application = original_app
    end

    it 'prints human output and succeeds when doctor is healthy' do
      doctor = instance_double(described_class, run: [], report: 'ALL OK', healthy?: true, exit_code: 0)
      allow(described_class).to receive(:new).and_return(doctor)

      with_fresh_rake_app do
        expect { Rake::Task['cypress_on_rails:doctor'].invoke }.to output("ALL OK\n").to_stdout
      end
      expect(doctor).to have_received(:report).with(json: false)
    end

    it 'prints JSON output when invoked with format=json and exits non-zero when unhealthy' do
      doctor = instance_double(described_class, run: [], report: '{"ok":false}', healthy?: false, exit_code: 1)
      allow(described_class).to receive(:new).and_return(doctor)

      with_fresh_rake_app do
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
