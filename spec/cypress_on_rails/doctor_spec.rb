# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'json'
require 'open3'
require 'rake'
require 'rbconfig'
require 'socket'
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
      http_checker: ->(_host, _port, _path) { { ok: true, code: 200 } },
      puma_loader: ->(_path, _env) { 1 }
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
      expect(check_result(build_doctor, :initializer)).to be_ok
    end

    it 'fails when the initializer is missing and preserves detected framework in its fix' do
      FileUtils.rm_f(File.join(tmp_root, 'config/initializers/cypress_on_rails.rb'))
      write_app_file('package.json', JSON.generate(devDependencies: { '@playwright/test': '^1.50.1' }))
      doctor = build_doctor
      result = check_result(doctor, :initializer)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.fix).to include('cypress_on_rails:install --framework playwright')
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

    it 'warns when middleware is mounted in development because the managed server runs in test' do
      result = check_result(build_doctor(rails_env: 'development'), :middleware)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('development', 'RAILS_ENV=test')
        expect(result.fix).to include('RAILS_ENV=test bin/rails cypress_on_rails:doctor')
      end
    end

    it 'passes in production when disabled, warns in development without suggesting widening, and warns in test' do
      config.use_middleware = false
      expect(check_result(build_doctor(rails_env: 'production', middleware_stack: []), :middleware)).to be_ok

      dev_result = check_result(build_doctor(rails_env: 'development', middleware_stack: []), :middleware)
      expect(dev_result).to be_warn
      expect(dev_result.fix).to include('RAILS_ENV=test bin/rails cypress_on_rails:doctor')
      expect(dev_result.fix).not_to include('!Rails.env.production?')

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

    it 'fails with accurate migration commands for nested e2e_helper, cypress_helper, and partial layouts' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e'))
      write_app_file('e2e/cypress/cypress_helper.rb', "# old helper\n")
      write_app_file('e2e/cypress/app_commands/clean.rb', "# clean\n")
      nested_cypress_helper = check_result(build_doctor, :install_folder)

      FileUtils.rm_rf(File.join(tmp_root, 'e2e/cypress/app_commands'))
      helper_only = check_result(build_doctor, :install_folder)

      FileUtils.rm_f(File.join(tmp_root, 'e2e/cypress/cypress_helper.rb'))
      write_app_file('e2e/cypress/app_commands/clean.rb', "# clean\n")
      commands_only = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(nested_cypress_helper.fix).to include('mv e2e/cypress/cypress_helper.rb e2e/e2e_helper.rb',
                                                     'mv e2e/cypress/app_commands e2e/')
        expect(nested_cypress_helper.fix).not_to include('e2e/cypress/e2e_helper.rb')
        expect(helper_only.fix).to include('mv e2e/cypress/cypress_helper.rb e2e/e2e_helper.rb', 'missing app_commands/')
        expect(commands_only.fix).to include('mv e2e/cypress/app_commands e2e/', 'missing e2e_helper.rb')
      end
    end

    it 'fails for legacy root cypress_helper.rb or missing app_commands/' do
      FileUtils.rm_f(File.join(tmp_root, 'e2e/e2e_helper.rb'))
      write_app_file('e2e/cypress_helper.rb', "# old\n")
      expect(check_result(build_doctor, :install_folder).fix).to include('CHANGELOG 1.20.0')

      FileUtils.rm_f(File.join(tmp_root, 'e2e/cypress_helper.rb'))
      FileUtils.rm_rf(File.join(tmp_root, 'e2e/app_commands'))
      expect(check_result(build_doctor, :install_folder).message).to include('missing e2e_helper.rb and app_commands/')
    end

    it 'does not emit an empty mv command when root already has e2e_helper.rb and a nested duplicate exists' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e/app_commands'))
      write_app_file('e2e/cypress/e2e_helper.rb', "# duplicate helper\n")

      result = check_result(build_doctor, :install_folder)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('missing app_commands/')
        expect(result.fix).not_to include('run ``')
        expect(result.fix).to include('cypress_on_rails:install')
      end
    end

    it 'preserves --framework playwright when suggesting generator repair for a Playwright-only app' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e/app_commands'))
      write_app_file('e2e/playwright.config.js', "module.exports = {}\n")
      write_app_file('package.json', JSON.generate(devDependencies: { '@playwright/test': '^1.50.1' }))

      result = check_result(build_doctor, :install_folder)

      expect(result).to be_fail
      expect(result.fix).to include('--framework playwright', '--install_with=skip')
    end

    it 'warns (not fails) for a migrated Rails-root install_folder with framework config and no app_commands' do
      FileUtils.rm_rf(File.join(tmp_root, 'e2e'))
      write_app_file('cypress.config.js', "module.exports = {}\n")
      write_app_file('spec/spec_helper.rb', "VCR.configure { |c| c.hook_into :webmock }\n")
      config.install_folder = tmp_root

      doctor = build_doctor
      install_result = check_result(doctor, :install_folder)
      vcr_result = check_result(doctor, :vcr)

      aggregate_failures do
        expect(install_result).to be_warn
        expect(install_result.message).to include('Rails root')
        expect(vcr_result).to be_ok
        expect(doctor.exit_code).to eq(0)
      end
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
    it 'ignores generated clean.rb, Ruby VCR files, cy.app(vcr) commands, playwright on-rails.js, and comments' do
      config.install_folder = File.join(tmp_root, 'test')
      write_app_file('test/e2e_helper.rb', "# helper\n")
      write_app_file('test/app_commands/vcr_custom.rb', "VCR.configure { |c| c.hook_into :webmock }\n")
      write_app_file('test/test_helper.rb', "VCR.configure { |c| c.cassette_library_dir = 'test/vcr' }\n")
      write_app_file('test/playwright/support/on-rails.js', "const appVcrInsertCassette = () => '/__e2e__/vcr/insert'\n")
      write_app_file(
        'test/cypress/e2e/home.cy.js',
        "const s = name.replace(/'/g, '')\n// cy.vcr_insert_cassette('ignored')\ncy.app('vcr_insert_cassette', { name: 'a' })\ncy.vcrInsert('a')\n"
      )

      result = check_result(build_doctor, :vcr)
      expect(result).to be_ok
      expect(result.details[:usage_files]).to be_empty

      config.install_folder = File.join(tmp_root, 'e2e/playwright')
      write_app_file('e2e/playwright/support/on-rails.js', "const url = '/__e2e__/vcr/insert'\n")
      expect(check_result(build_doctor, :vcr)).to be_ok
    end

    it 'passes VCR check in production when VCR middleware is disabled even if specs call VCR' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      result = check_result(build_doctor(rails_env: 'production', middleware_stack: []), :vcr)
      expect(result).to be_ok
      expect(result.message).to include('disabled in production')
    end

    it 'warns (not fails) when only the untouched generated rails_examples/using_vcr.cy.js calls VCR' do
      write_app_file('e2e/cypress/e2e/rails_examples/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      doctor = build_doctor
      result = check_result(doctor, :vcr)

      config.use_vcr_use_cassette_middleware = true
      stack = [CypressOnRails::Middleware, CypressOnRails::Vcr::UseCassetteMiddleware]
      with_cassette = check_result(build_doctor(middleware_stack: stack), :vcr)

      config.use_vcr_use_cassette_middleware = false
      config.install_folder = File.join(tmp_root, 'e2e/cypress')
      legacy_dir_example = check_result(build_doctor, :vcr)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('Generated VCR example', 'using_vcr.cy.js')
        expect(doctor.exit_code).to eq(0)
        expect(with_cassette.fix).to include('replace `c.use_vcr_use_cassette_middleware`')
        expect(legacy_dir_example).to be_warn
      end
    end

    it 'fails recommending use_vcr_middleware when explicit insert/eject calls lack VCR middleware, even between glob strings' do
      write_app_file(
        'e2e/cypress/e2e/using_vcr.cy.js',
        "cy.intercept('/api/*')\ncy.vcr_insert_cassette('cats')\ncy.intercept('**/users')\n"
      )
      result = check_result(build_doctor, :vcr)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('e2e/cypress/e2e/using_vcr.cy.js')
        expect(result.fix).to include('c.use_vcr_middleware = !Rails.env.production?')
        expect(result.fix).not_to include('use_vcr_use_cassette_middleware')
      end
    end

    it 'warns (not fails) when only cypress-on-rails/support/index is imported without VCR middleware' do
      write_app_file('e2e/cypress/support/index.js', "import 'cypress-on-rails/support/index'\n")
      doctor = build_doctor
      result = check_result(doctor, :vcr)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('VCR support imported')
        expect(doctor.exit_code).to eq(0)
      end
    end

    it 'allows cypress-on-rails/support import with use_cassette middleware but fails if insert/eject is called' do
      write_app_file('e2e/cypress/support/index.js', "import 'cypress-on-rails/support/index'\n")
      config.use_vcr_use_cassette_middleware = true
      stack = [CypressOnRails::Middleware, CypressOnRails::Vcr::UseCassetteMiddleware]

      expect(check_result(build_doctor(middleware_stack: stack), :vcr)).to be_ok

      write_app_file('e2e/cypress/e2e/vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      mismatch = check_result(build_doctor(middleware_stack: stack), :vcr)
      expect(mismatch).to be_fail
      expect(mismatch.message).to include('does not expose insert/eject endpoints')
    end

    it 'warns with a RAILS_ENV=test rerun hint when VCR middleware is disabled outside test and production' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      dev_result = check_result(build_doctor(rails_env: 'development'), :vcr)
      test_result = check_result(build_doctor(rails_env: 'test'), :vcr)

      aggregate_failures do
        expect(dev_result).to be_warn
        expect(dev_result.fix).to include('RAILS_ENV=test bin/rails cypress_on_rails:doctor')
        expect(test_result).to be_fail
      end
    end

    it 'fails when both VCR middlewares are enabled' do
      config.use_vcr_middleware = true
      config.use_vcr_use_cassette_middleware = true

      result = check_result(build_doctor, :vcr)
      expect(result).to be_fail
      expect(result.message).to include('Both use_vcr_middleware and use_vcr_use_cassette_middleware')
    end

    it 'passes when insert/eject middleware is enabled and mounted, and warns when unmounted' do
      write_app_file('e2e/cypress/e2e/using_vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      config.use_vcr_middleware = true
      stack = [CypressOnRails::Middleware, CypressOnRails::Vcr::InsertEjectMiddleware]

      expect(check_result(build_doctor(middleware_stack: stack), :vcr)).to be_ok
      expect(check_result(build_doctor(middleware_stack: [CypressOnRails::Middleware]), :vcr)).to be_warn
    end

    it 'warns loudly when either VCR middleware is enabled or mounted in production' do
      config.use_middleware = false
      config.use_vcr_middleware = true
      insert_mounted = check_result(
        build_doctor(rails_env: 'production', middleware_stack: [CypressOnRails::Vcr::InsertEjectMiddleware]), :vcr
      )
      config.use_vcr_middleware = false
      config.use_vcr_use_cassette_middleware = true
      cassette_enabled = check_result(build_doctor(rails_env: 'production', middleware_stack: []), :vcr)
      config.use_vcr_use_cassette_middleware = false
      manually_mounted = check_result(
        build_doctor(rails_env: 'production', middleware_stack: [CypressOnRails::Vcr::UseCassetteMiddleware]), :vcr
      )

      aggregate_failures do
        expect([insert_mounted, cassette_enabled, manually_mounted]).to all(be_warn)
        expect(insert_mounted.message).to include('WARNING: VCR middleware is mounted in production')
        expect(cassette_enabled.message).to include('WARNING: VCR middleware is enabled in production')
        expect(manually_mounted.message).to include('WARNING: VCR middleware is mounted in production')
        expect(insert_mounted.fix).to include('!Rails.env.production?')
      end
    end
  end

  describe 'Check 5: Server bootability' do
    it 'fails even when middleware mounted if a late Rails boot error occurred' do
      err = RuntimeError.new('after_initialize exploded')
      doctor = build_doctor(middleware_stack: [CypressOnRails::Middleware], boot_error: err)
      result = check_result(doctor, :server)

      aggregate_failures do
        expect(result).to be_fail
        expect(result.message).to include('Rails application failed to boot', 'after_initialize exploded')
        expect(doctor).not_to be_healthy
        expect(doctor.exit_code).to eq(1)
      end
    end

    it 'warns when bin/rails is missing but bundle exec rails fallback is available, and fails without fallback' do
      FileUtils.rm_f(File.join(tmp_root, 'bin/rails'))
      write_app_file('Gemfile', "source 'https://rubygems.org'\n")
      bin_dir = File.join(tmp_root, 'fake_bin')
      write_app_file('fake_bin/bundle', "#!/bin/sh\n", executable: true)

      fallback_result = check_result(build_doctor(env: { 'PATH' => bin_dir }), :server)
      no_fallback_result = check_result(build_doctor(env: { 'PATH' => '' }), :server)

      aggregate_failures do
        expect(fallback_result).to be_warn
        expect(fallback_result.message).to include('bundle exec rails')
        expect(no_fallback_result).to be_fail
      end
    end

    it 'fails when bin/rails is not executable or server_readiness_path lacks leading slash' do
      FileUtils.chmod(0o644, File.join(tmp_root, 'bin/rails'))
      expect(check_result(build_doctor, :server)).to be_fail

      FileUtils.chmod(0o755, File.join(tmp_root, 'bin/rails'))
      config.server_readiness_path = 'up'
      expect(check_result(build_doctor, :server).message).to include("must start with '/'")
    end

    it 'fails for nil/blank host, blank port, blank readiness path, or socket EPERM errors' do
      config.server_host = nil
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_host = ''
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_host = 'localhost'
      config.server_port = ''
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_port = nil
      config.server_readiness_path = ''
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_readiness_path = '/'
      config.server_port = 5017
      allow(Socket).to receive(:tcp).and_raise(Errno::EPERM, 'Operation not permitted')
      doctor = described_class.new(app_root: tmp_root, configuration: config, rails_env: 'test',
                                   middleware_stack: [CypressOnRails::Middleware], env: {})
      expect(check_result(doctor, :server).message).to include('Errno::EPERM')
    end

    it 'validates readiness timeout (numeric only), readiness URI, padded host, and unbindable server_host' do
      config.server_readiness_timeout = 0.5
      expect(check_result(build_doctor, :server)).to be_ok

      config.server_readiness_timeout = '5'
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_readiness_timeout = 0
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_readiness_timeout = 5
      config.server_readiness_path = '/health check'
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_readiness_path = '/'
      config.server_host = 'localhost '
      expect(check_result(build_doctor, :server)).to be_fail
    end

    it 'fails on unbracketed IPv6 host or unbindable server_host with auto-selected port' do
      config.server_host = '::1'
      expect(check_result(build_doctor, :server)).to be_fail

      config.server_port = nil
      config.server_host = 'typo.invalid'
      doctor = described_class.new(app_root: tmp_root, configuration: config, rails_env: 'test',
                                   middleware_stack: [CypressOnRails::Middleware], env: {})
      expect(check_result(doctor, :server)).to be_fail
    end

    it 'matches Server by using configuration values rather than re-reading env vars when nil' do
      config.server_port = nil
      config.server_readiness_path = nil
      doctor = build_doctor(env: { 'CYPRESS_RAILS_PORT' => '3000', 'CYPRESS_RAILS_READINESS_PATH' => 'bad' })
      result = check_result(doctor, :server)

      aggregate_failures do
        expect(result).to be_ok
        expect(result.details[:port]).to be_nil
        expect(result.details[:readiness_path]).to eq('/')
      end
    end

    it 'falls through to bind_check and passes when Socket.tcp raises Errno::EADDRNOTAVAIL on a free port' do
      server = TCPServer.new('127.0.0.1', 0)
      free_port = server.addr[1]
      server.close

      config.server_port = free_port
      allow(Socket).to receive(:tcp).and_raise(Errno::EADDRNOTAVAIL, 'Cannot assign requested address')
      doctor = described_class.new(app_root: tmp_root, configuration: config, rails_env: 'test',
                                   middleware_stack: [CypressOnRails::Middleware], env: {})
      expect(check_result(doctor, :server)).to be_ok
    end

    it 'passes when server_port is configured and free, and fails for invalid ports or bind errors' do
      config.server_port = '5017'
      expect(check_result(build_doctor, :server)).to be_ok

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

    def with_readiness_fixture_server
      server = TCPServer.new('127.0.0.1', 0)
      received = { target: nil }
      thread = Thread.new do
        loop do
          client = server.accept
          line = client.gets
          if line
            received[:target] = line.split[1]
            status = received[:target] == '/up?mode=ready' ? '200 OK' : '404 Not Found'
            client.write("HTTP/1.1 #{status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            client.close
            break
          end
          client.close
        rescue IOError
          break
        end
      end
      yield server.addr[1], received
    ensure
      server&.close
      thread&.join(2)
    end

    it 'matches Server#server_responding? by requesting uri.path without query parameters' do
      with_readiness_fixture_server do |port, received|
        config.server_host = '127.0.0.1'
        config.server_port = port
        config.server_readiness_path = '/up?mode=ready'
        doctor = described_class.new(app_root: tmp_root, configuration: config, rails_env: 'test',
                                     middleware_stack: [CypressOnRails::Middleware], env: {})
        result = check_result(doctor, :server)

        expect(received[:target]).to eq('/up')
        expect(result).to be_fail
        expect(result.message).to include('HTTP 404')
      end
    end
  end

  describe 'Check 6: Framework presence' do
    it 'passes and prints versions for both cypress and playwright from node_modules' do
      write_app_file('package.json', JSON.generate(devDependencies: { cypress: '^14.0.3', '@playwright/test': '^1.50.1' }))
      write_app_file('node_modules/.bin/playwright', "#!/bin/sh\n", executable: true)
      write_app_file('node_modules/@playwright/test/package.json', JSON.generate(name: '@playwright/test', version: '1.50.1'))

      result = check_result(build_doctor, :framework)
      expect(result).to be_ok
      expect(result.message).to include('cypress 14.0.3', 'playwright 1.50.1')
    end

    it 'warns without borrowing local node_modules metadata when only a PATH binary is found' do
      FileUtils.rm_f(File.join(tmp_root, 'node_modules/.bin/cypress'))
      bin_dir = File.join(tmp_root, 'fake_bin')
      write_app_file('fake_bin/cypress', "#!/bin/sh\nsleep 60\n", executable: true)

      result = check_result(build_doctor(env: { 'PATH' => bin_dir }), :framework)

      aggregate_failures do
        expect(result).to be_warn
        expect(result.message).to include('version unknown', 'installed package metadata not found')
        expect(result.message).not_to include('14.0.3')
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

    it 'warns for Yarn Plug-n-Play without node_modules and resolves hoisted parent node_modules/.bin' do
      FileUtils.rm_rf(File.join(tmp_root, 'node_modules'))
      write_app_file('.pnp.cjs', "module.exports = {}\n")
      pnp_result = check_result(build_doctor(env: { 'PATH' => '' }), :framework)

      nested_app = File.join(tmp_root, 'apps', 'web')
      config.install_folder = File.join(nested_app, 'e2e')
      write_app_file('apps/web/package.json', JSON.generate(devDependencies: { cypress: '^14.0.3' }))
      write_app_file('node_modules/.bin/cypress', "#!/bin/sh\n", executable: true)
      write_app_file('node_modules/cypress/package.json', JSON.generate(name: 'cypress', version: '14.0.3'))
      hoisted = described_class.new(app_root: nested_app, configuration: config, rails_env: 'test',
                                    middleware_stack: [CypressOnRails::Middleware], env: { 'PATH' => '' },
                                    probes: default_probes)

      aggregate_failures do
        expect(pnp_result).to be_warn
        expect(pnp_result.message).to include("Plug'n'Play")
        expect(check_result(hoisted, :framework)).to be_ok
      end
    end
  end

  describe 'Check 7: Transactional server & Puma' do
    it 'warns when Puma resolves more than 1 thread and prefers config/puma/<env>.rb' do
      loaded_paths = []
      loader = lambda do |path, _env|
        loaded_paths << path
        path&.end_with?('config/puma/test.rb') ? 4 : 3
      end

      default_result = check_result(build_doctor(probes: { puma_loader: loader }), :transactional_puma)
      write_app_file('config/puma/test.rb', "threads 1, 4\n")
      env_result = check_result(build_doctor(rails_env: 'test', probes: { puma_loader: loader }), :transactional_puma)

      aggregate_failures do
        expect(default_result).to be_warn
        expect(default_result.message).to include('config/puma.rb', 'up to 3 threads')
        expect(env_result).to be_warn
        expect(env_result.message).to include('config/puma/test.rb', 'up to 4 threads')
        expect(env_result.fix).to include('c.transactional_server = false')
      end
    end

    it 'warns when Puma cannot be loaded or config raises, and when no puma.rb leaves default threads > 1' do
      unreadable = check_result(build_doctor(probes: { puma_loader: ->(_path, _env) { raise 'bad config' } }),
                                :transactional_puma)
      no_gem = check_result(build_doctor(probes: { puma_loader: nil }), :transactional_puma)
      FileUtils.rm_f(File.join(tmp_root, 'config/puma.rb'))
      no_file = check_result(build_doctor(probes: { puma_loader: ->(_path, _env) { 5 } }), :transactional_puma)

      aggregate_failures do
        expect([unreadable, no_gem]).to all(be_warn)
        expect(unreadable.details[:max_threads]).to eq('indeterminate')
        expect(no_file).to be_warn
        expect(no_file.message).to include('Puma defaults', 'up to 5 threads')
      end
    end

    it 'passes when transactional_server is disabled or Puma resolves 1 thread, noting server-write behavior' do
      one_thread = check_result(build_doctor(probes: { puma_loader: ->(_path, _env) { 1 } }), :transactional_puma)

      config.transactional_server = false
      disabled = check_result(build_doctor(probes: { puma_loader: ->(_path, _env) { 5 } }), :transactional_puma)

      aggregate_failures do
        expect(one_thread).to be_ok
        expect(one_thread.message).to include('does not roll back server-process writes')
        expect(disabled).to be_ok
      end
    end

    it 'loads threads via Puma::Configuration using the 2-argument Puma 5/6/8-compatible signature' do
      fake_config_class = Class.new do
        attr_reader :options

        def initialize(user_options = {}, _default_options = {})
          @user_options = user_options
          @options = {}
        end

        def load = nil
        def clamp = (@options = { max_threads: 3 })
      end
      stub_const('Puma::Configuration', fake_config_class)

      result = check_result(build_doctor(probes: { puma_loader: nil }), :transactional_puma)
      expect(result).to be_warn
      expect(result.details[:max_threads]).to eq(3)
    end

    it 'preserves config LoadError details and passes when neither puma gem nor config/puma.rb exists' do
      failing_config = Class.new do
        def initialize(_user_options = {}, _default_options = {}); end
        def load = raise(LoadError, 'cannot load such file -- prod_only_gem')
      end
      stub_const('Puma::Configuration', failing_config)
      load_err = check_result(build_doctor(probes: { puma_loader: nil }), :transactional_puma)

      hide_const('Puma::Configuration')
      FileUtils.rm_f(File.join(tmp_root, 'config/puma.rb'))
      no_puma = check_result(build_doctor(probes: { puma_loader: nil }), :transactional_puma)

      aggregate_failures do
        expect(load_err).to be_warn
        expect(load_err.message).to include('LoadError', 'prod_only_gem')
        expect(no_puma).to be_ok
        expect(no_puma.message).to include('Puma is not installed')
      end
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

    def with_env(overrides)
      saved = overrides.keys.to_h { |key| [key, ENV.key?(key) ? ENV.fetch(key) : :__unset__] }
      overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      yield
    ensure
      saved.each { |key, value| value == :__unset__ ? ENV.delete(key) : ENV[key] = value }
    end

    it 'prints human output and succeeds when doctor is healthy' do
      doctor = instance_double(described_class, run: [], report: 'ALL OK', healthy?: true, exit_code: 0)
      allow(described_class).to receive(:new).with(boot_error: nil).and_return(doctor)

      with_fresh_rake_app do
        expect { Rake::Task['cypress_on_rails:doctor'].invoke }.to output("ALL OK\n").to_stdout
      end
      expect(doctor).to have_received(:report).with(json: false)
    end

    it 'rescues :environment boot errors, routes boot stdout to stderr in JSON mode, and exits non-zero' do
      boot_err = RuntimeError.new('after_initialize failure')
      real_doctor = build_doctor(middleware_stack: [CypressOnRails::Middleware], boot_error: boot_err)
      allow(described_class).to receive(:new).with(boot_error: boot_err).and_return(real_doctor)

      env_action = lambda do
        $stdout.puts('boot chatter')
        raise boot_err
      end

      with_fresh_rake_app(env_action) do
        expect do
          expect do
            expect { Rake::Task['cypress_on_rails:doctor'].invoke('json') }.to raise_error(SystemExit) do |err|
              expect(err.status).to eq(1)
            end
          end.to output(a_string_starting_with('{').and(include('"ok": false', 'after_initialize failure'))).to_stdout
        end.to output("boot chatter\n").to_stderr
      end
    end

    it 'redirects fd 1 STDOUT and Logger.new(STDOUT) to stderr in a real subprocess during JSON mode' do
      script = <<~RUBY
        require 'logger'
        require 'rake'
        Rake.application = Rake::Application.new
        Rake::Task.define_task(:environment) do
          STDOUT.puts('RAW_FD1_BOOT_NOISE')
          Logger.new(STDOUT).info('LOGGER_FD1_BOOT_NOISE')
        end
        load #{File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__).inspect}
        Rake::Task['cypress_on_rails:doctor'].invoke('json')
      RUBY
      lib_dir = File.expand_path('../../lib', __dir__)
      stdout, stderr, _status = Open3.capture3({ 'RAILS_ENV' => 'test' }, RbConfig.ruby, '-I', lib_dir, '-e', script,
                                               chdir: tmp_root)

      parsed = JSON.parse(stdout)
      aggregate_failures do
        expect(parsed['checks'].size).to eq(7)
        expect(stderr).to include('RAW_FD1_BOOT_NOISE', 'LOGGER_FD1_BOOT_NOISE')
        expect(stdout).not_to include('RAW_FD1_BOOT_NOISE', 'LOGGER_FD1_BOOT_NOISE')
      end
    end

    it 'exits 1 with valid JSON on stdout when DOCTOR_JSON=1 and initializer raises in a subprocess' do
      write_app_file('config/initializers/cypress_on_rails.rb', "raise 'broken initializer'\n")
      rake_path = File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__)
      script = <<~RUBY
        require 'rake'
        Rake.application = Rake::Application.new
        Rake::Task.define_task(:environment) { STDOUT.puts('NOISE'); load File.expand_path('config/initializers/cypress_on_rails.rb') }
        load #{rake_path.inspect}
        Rake::Task['cypress_on_rails:doctor'].invoke
      RUBY
      stdout, _stderr, status = Open3.capture3({ 'RAILS_ENV' => 'test', 'DOCTOR_JSON' => '1' }, RbConfig.ruby,
                                               '-I', File.expand_path('../../lib', __dir__), '-e', script, chdir: tmp_root)
      parsed = JSON.parse(stdout)
      statuses = parsed['checks'].to_h { |check| [check['id'], check['status']] }
      aggregate_failures do
        expect(status.exitstatus).to eq(1)
        expect(parsed['ok']).to be(false)
        expect(statuses.slice('initializer', 'install_folder', 'vcr')).to eq(
          'initializer' => 'fail', 'install_folder' => 'warn', 'vcr' => 'warn'
        )
      end
    end

    it 'sets CYPRESS=1 before :environment outside production and restores ENV afterward' do
      observed = []
      after_env = []
      env_action = -> { observed << ENV.fetch('CYPRESS', nil) }
      doctor = instance_double(described_class, run: [], report: 'OK', healthy?: true, exit_code: 0)
      allow(described_class).to receive(:new).with(boot_error: nil).and_return(doctor)

      [['test', nil], ['test', ''], ['production', nil], %w[test 0]].each do |rails_env, cypress|
        with_env('CYPRESS' => cypress, 'RAILS_ENV' => rails_env) do
          with_fresh_rake_app(env_action) { expect { Rake::Task['cypress_on_rails:doctor'].invoke }.to output("OK\n").to_stdout }
          after_env << ENV.fetch('CYPRESS', nil)
        end
      end

      aggregate_failures do
        expect(observed).to eq(['1', '1', nil, '0'])
        expect(after_env).to eq([nil, '', nil, '0'])
      end
    end

    it 'catches dual ENV[CYPRESS]-gated VCR middleware conflicts during :environment boot' do
      write_app_file('e2e/cypress/e2e/vcr.cy.js', "cy.vcr_insert_cassette('cats')\n")
      rake_path = File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__)
      script = <<~RUBY
        require 'rake'; require 'cypress_on_rails/configuration'
        Rake.application = Rake::Application.new
        Rake::Task.define_task(:environment) do
          CypressOnRails.configure { |c| c.use_vcr_middleware = c.use_vcr_use_cassette_middleware = !ENV['CYPRESS'].to_s.empty? }
          raise 'Configure only one VCR middleware' if CypressOnRails.configuration.use_vcr_middleware? && CypressOnRails.configuration.use_vcr_use_cassette_middleware?
        end
        load #{rake_path.inspect}
        Rake::Task['cypress_on_rails:doctor'].invoke('json')
      RUBY
      stdout, _stderr, status = Open3.capture3({ 'RAILS_ENV' => 'test', 'CYPRESS' => nil }, RbConfig.ruby,
                                               '-I', File.expand_path('../../lib', __dir__), '-e', script, chdir: tmp_root)
      vcr = JSON.parse(stdout)['checks'].find { |check| check['id'] == 'vcr' }
      aggregate_failures do
        expect(status.exitstatus).to eq(1)
        expect(vcr['status']).to eq('fail')
        expect(vcr['message']).to include('Both use_vcr_middleware and use_vcr_use_cassette_middleware')
      end
    end

    it 'emits valid JSON and exits 1 when CypressOnRails.configuration raises on invalid env var' do
      rake_path = File.expand_path('../../lib/tasks/cypress_on_rails.rake', __dir__)
      script = <<~RUBY
        require 'rake'
        Rake.application = Rake::Application.new
        Rake::Task.define_task(:environment) { require 'cypress_on_rails/configuration'; CypressOnRails.configuration }
        load #{rake_path.inspect}
        Rake::Task['cypress_on_rails:doctor'].invoke
      RUBY
      env = { 'RAILS_ENV' => 'test', 'DOCTOR_JSON' => '1', 'CYPRESS_RAILS_SHUTDOWN_TIMEOUT' => 'abc' }
      stdout, _stderr, status = Open3.capture3(env, RbConfig.ruby, '-I', File.expand_path('../../lib', __dir__),
                                               '-e', script, chdir: tmp_root)
      parsed = JSON.parse(stdout)
      aggregate_failures do
        expect(status.exitstatus).to eq(1)
        expect(parsed['ok']).to be(false)
        expect(parsed['checks'].size).to eq(7)
        expect(parsed['checks'].find { |check| check['id'] == 'server' }['message']).to include('ArgumentError')
      end
    end
  end
end
