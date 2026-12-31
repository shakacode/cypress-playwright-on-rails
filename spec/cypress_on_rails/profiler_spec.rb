require 'open3'
require 'rake'
require 'rbconfig'
require 'tmpdir'
require 'rack'
require 'active_support/core_ext/string/inflections'
require 'factory_bot'
require 'cypress_on_rails/middleware'
require 'cypress_on_rails/profiler'
require 'cypress_on_rails/profiler_report'
require 'cypress_on_rails/smart_factory_wrapper'
require 'cypress_on_rails/state_reset_middleware'

RSpec.describe CypressOnRails::Profiler do
  let(:folder) { Dir.mktmpdir }
  let(:configuration) { CypressOnRails.configuration }

  before do
    configuration.profiler_enabled = true
    configuration.profiler_folder = File.join(folder, 'profile')
  end

  after { FileUtils.remove_entry(folder) }

  def events
    Dir[File.join(folder, 'profile', '*.jsonl')].flat_map { |file| File.readlines(file).map { |line| JSON.parse(line) } }
  end

  def event(category)
    events.find { |event| event['category'] == category }
  end

  describe '.measure' do
    def in_request(&block)
      described_class.measure_request('request', &block)
    end

    it 'returns the result and records the time the block took' do
      result = in_request do
        described_class.measure(:custom, 'work') do
          sleep 0.03
          :result
        end
      end

      expect(result).to eq(:result)
      expect(event('custom')).to include('name' => 'work', 'failed' => false)
      expect(event('custom')['ms']).to be_between(30, 1000)
    end

    it 'separates own time from nested time' do
      in_request { described_class.measure(:custom, 'work') { sleep 0.03 } }

      expect(event('response')['ms']).to be >= event('custom')['ms']
      expect(event('response')['own_ms']).to be_within(0.01).of(event('response')['ms'] - event('custom')['ms'])
    end

    it 'records a failure, re-raises it and measures the next block normally' do
      expect do
        in_request { described_class.measure(:custom, 'bad') { raise ArgumentError, 'no' } }
      end.to raise_error(ArgumentError, 'no')
      in_request { described_class.measure(:custom, 'good') { nil } }

      expect(events.map { |event| event.values_at('name', 'failed') })
        .to eq([['bad', true], ['request', true], ['good', false], ['request', false]])
    end

    it 'keeps concurrent requests apart' do
      threads = Array.new(5) { Thread.new { in_request { described_class.measure(:custom, 'work') { sleep 0.01 } } } }
      threads.each(&:join)

      expect(events.size).to eq(10)
      expect(events.map { |event| event['own_ms'] }).to all(be >= 0)
    end

    it 'logs instead of failing the command when the timings cannot be saved' do
      File.write(File.join(folder, 'profile'), 'a file where the folder should be')
      allow(configuration.logger).to receive(:warn)

      expect(in_request { :result }).to eq(:result)
      expect(configuration.logger).to have_received(:warn).with(/could not save profiler timings/)
    end

    it 'calls the block without arguments, whether or not it is timed' do
      cleanup = -> { :cleaned }

      expect(described_class.measure(:custom, 'work', &cleanup)).to eq(:cleaned)
      expect(in_request { described_class.measure(:custom, 'work', &cleanup) }).to eq(:cleaned)
    end

    it 'only runs the block outside a request' do
      expect(described_class.measure(:custom, 'work') { :result }).to eq(:result)
      expect(Dir.children(folder)).to be_empty
    end

    it 'only runs the block when the profiler is off' do
      configuration.profiler_enabled = false

      expect(in_request { described_class.measure(:custom, 'work') { :result } }).to eq(:result)
      expect(Dir.children(folder)).to be_empty
    end
  end

  describe 'commands' do
    let(:install_folder) { File.join(folder, 'e2e') }
    let(:middleware) { CypressOnRails::Middleware.new(->(_env) { [200, {}, ['app']] }) }

    before do
      configuration.install_folder = install_folder
      write_command('slow', 'sleep 0.03; "done"')
      write_command('broken', 'raise "broken command"')
      write_command('scenarios/basic', 'FactoryBot.create(:profiled_post)')
      stub_const('ProfiledUser', Class.new { def save! = sleep(0.02) })
      stub_const('ProfiledPost', Class.new do
        attr_accessor :user

        def save! = sleep(0.02)
      end)
      FactoryBot.define do
        factory(:profiled_user, class: 'ProfiledUser')
        factory(:profiled_post, class: 'ProfiledPost') { user factory: :profiled_user }
      end
    end

    after { FactoryBot.reload }

    def write_command(name, code)
      path = File.join(install_folder, 'app_commands', "#{name}.rb")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, code)
    end

    def post(body)
      middleware.call('PATH_INFO' => '/__e2e__/command', 'rack.input' => StringIO.new(JSON.generate(body)))
    end

    it 'times the command and its response' do
      expect(post(name: 'slow')).to eq([201, { 'Content-Type' => 'application/json' }, ['["done"]']])

      expect(event('command')).to include('name' => 'slow', 'failed' => false)
      expect(event('command')['ms']).to be >= 30
      expect(event('response')['name']).to eq('slow')
      expect(event('response')['ms']).to be >= event('command')['ms']
    end

    it 'times factories a scenario calls directly, and the factories they use' do
      post(name: 'scenarios/basic')

      factories = events.select { |event| event['category'] == 'factory' }.to_h { |event| [event['name'], event] }
      expect(factories.keys).to contain_exactly('create profiled_user', 'create profiled_post')
      expect(factories['create profiled_post']['ms']).to be >= 40
      expect(factories['create profiled_post']['own_ms']).to be < factories['create profiled_post']['ms'] - 15
      expect(event('scenario')).to include('name' => 'scenarios/basic', 'failed' => false)
    end

    it 'adds own times up to the response time' do
      post([{ name: 'slow' }, { name: 'scenarios/basic' }])

      expect(event('response')['name']).to eq('slow, scenarios/basic')
      expect(events.sum { |event| event['own_ms'] }).to be_within(0.05).of(event('response')['ms'])
    end

    it 'marks a failed command and its response, without changing the reply' do
      status, _headers, body = post(name: 'broken')

      expect([status, body]).to eq([500, ['{"message":"broken command","class":"RuntimeError"}']])
      expect(event('command')).to include('name' => 'broken', 'failed' => true)
      expect(event('response')).to include('name' => 'broken', 'failed' => true)
    end

    %w[/__e2e__/command /__cypress__/command].each do |path|
      it "saves nothing for a request to #{path} without the token" do
        configuration.middleware_token = 'secret'
        allow(middleware).to receive(:warn)

        response = middleware.call('PATH_INFO' => path, 'rack.input' => StringIO.new('{"name":"slow"}'))

        expect(response.first).to eq(403)
        expect(File.exist?(configuration.profiler_folder)).to be(false)
      end
    end

    it 'times a request that before_request answers' do
      configuration.before_request = ->(_request) { [401, {}, ['no']] }

      expect(post(name: 'slow')).to eq([401, {}, ['no']])
      expect(events).to contain_exactly(a_hash_including('name' => 'no command run', 'failed' => true))
    end

    it 'marks a failed factory and times the next request normally' do
      allow_any_instance_of(ProfiledPost).to receive(:save!).and_raise('invalid') # rubocop:disable RSpec/AnyInstance
      expect(post(name: 'scenarios/basic').first).to eq(500)
      expect(post(name: 'slow').first).to eq(201)

      failed = events.to_h { |event| [event.values_at('category', 'name').join(' '), event['failed']] }
      expect(failed).to include('factory create profiled_user' => false, 'factory create profiled_post' => true,
                                'scenario scenarios/basic' => true, 'command slow' => false)
      slow = events.last(2)
      expect(slow.sum { |event| event['own_ms'] }).to be_within(0.05).of(slow.last['ms'])
    end

    it 'keeps timing correctly after another subscriber breaks a factory before it starts' do
      post(name: 'slow') # subscribes the profiler first, so it has started timing when the other one raises
      breaking = Module.new do
        def self.start(_event, _id, payload) = payload[:name] == :profiled_user && raise('subscriber broke')
        def self.finish(*) = nil
      end
      subscription = ActiveSupport::Notifications.subscribe(described_class::FACTORY_BOT_EVENT, breaking)
      expect(post(name: 'scenarios/basic').first).to eq(500)
      ActiveSupport::Notifications.unsubscribe(subscription)
      expect(post(name: 'slow').first).to eq(201)

      expect(events.drop(2).map { |event| event.values_at('category', 'name', 'failed') }).to eq(
        [['factory', 'create profiled_post', true], ['scenario', 'scenarios/basic', true],
         ['response', 'scenarios/basic', true], ['command', 'slow', false], ['response', 'slow', false]]
      )
    ensure
      ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    end

    it 'times each factory once when an interrupted request left the profiler subscribed twice' do
      post(name: 'slow') # subscribes the profiler
      second = ActiveSupport::Notifications.subscribe(described_class::FACTORY_BOT_EVENT,
                                                      described_class::FactoryBotSubscriber)
      2.times { expect(post(name: 'scenarios/basic').first).to eq(201) }

      once = ['create profiled_user', 'create profiled_post']
      expect(events.select { |event| event['category'] == 'factory' }.map { |event| event['name'] }).to eq(once * 2)
    ensure
      ActiveSupport::Notifications.unsubscribe(second) if second
    end

    it 'counts work once after a command recovers from a factory that broke before it starts' do
      write_command('recovers', 'FactoryBot.create(:profiled_user) rescue nil; FactoryBot.create(:profiled_post); 1')
      post(name: 'slow') # subscribes the profiler first
      broken = false
      breaking = Module.new do
        define_singleton_method(:start) { |*| broken || ((broken = true) && raise('subscriber broke')) }
        define_singleton_method(:finish) { |*| nil }
      end
      subscription = ActiveSupport::Notifications.subscribe(described_class::FACTORY_BOT_EVENT, breaking)
      expect(post(name: 'recovers').first).to eq(201)

      recovered = events.drop(2)
      expect(recovered.map { |event| event['name'] })
        .to eq(['create profiled_user', 'create profiled_post', 'recovers', 'recovers'])
      expect(recovered.sum { |event| event['own_ms'] }).to be_within(0.05).of(recovered.last['ms'])
    ensure
      ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    end

    it 'counts work in a thread the command waits for once, as part of the command' do
      write_command('threaded', 'Thread.new { CypressOnRails::SimpleRailsFactory.create("post") }.join; nil')
      stub_const('Post', Class.new { def self.create!(_attributes) = sleep(0.03) })
      post(name: 'threaded')

      expect(events.map { |event| event['category'] }).to eq(%w[command response])
      expect(events.sum { |event| event['own_ms'] }).to be_within(0.05).of(event('response')['ms'])
    end

    # Runs the generated file, which apps copy.
    context 'with the generated clean.rb' do
      let(:cleaned) { [] }

      before do
        template = '../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/clean.rb'
        write_command('clean', File.read(File.expand_path(template, __dir__)))
        stub_const('Rails', Struct.new(:logger).new(configuration.logger))
        hide_const('VCR')
        calls = cleaned
        stub_const('DatabaseCleaner', Module.new do
          define_singleton_method(:strategy=) { |strategy| calls << strategy }
          define_singleton_method(:clean) { calls << :clean }
        end)
      end

      it 'times the database cleaning apart from the rest of the command' do
        expect(post(name: 'clean').first).to eq(201)

        expect(cleaned).to eq(%i[truncation clean])
        expect(events.map { |event| event.values_at('category', 'name') })
          .to eq([%w[database_reset clean], %w[factory_reload reload], %w[command clean], %w[response clean]])
      end

      it 'cleans and replies the same when the profiler is off' do
        reply = post(name: 'clean')
        configuration.profiler_enabled = false

        expect(post(name: 'clean')).to eq(reply)
        expect(cleaned).to eq(%i[truncation clean truncation clean])
      end
    end

    it 'does not save command options' do
      write_command('eval', 'nil')
      post(name: 'eval', options: 'secret_code')

      expect(events.to_s).not_to include('secret_code')
    end

    it 'does not save attributes sent where a factory or command name belongs' do
      write_command('make', 'CypressOnRails::SimpleRailsFactory.create(command_options)')

      expect(post(name: 'make', options: { password: 'secret' }).first).to eq(500)
      expect(post(name: { password: 'secret' }).first).to eq(404)
      expect(events.size).to eq(3)
      expect(events.to_s).not_to include('secret')
    end

    # Rack::Timeout raises an exception that is not a StandardError, and Timeout.timeout throws on older Rubies.
    { 'an exception' => 'raise SecurityError', 'a throw' => 'throw :timed_out' }.each do |interruption, code|
      it "marks a command interrupted by #{interruption} as failed, and times the next request normally" do
        write_command('interrupted', code)

        reply = catch(:timed_out) do
          post(name: 'interrupted')
        rescue SecurityError
          nil
        end
        expect(reply).to be_nil
        post(name: 'slow')

        expect(events.map { |event| event.values_at('category', 'name', 'failed') })
          .to eq([['command', 'interrupted', true], ['response', 'interrupted', true],
                  ['command', 'slow', false], ['response', 'slow', false]])
      end
    end

    ['starting the response', 'starting the command', 'finishing the command',
     'finishing the response'].each.with_index(1) do |moment, interrupted_read|
      it "passes on a timeout that interrupts the profiler #{moment}, and times the next requests normally" do
        clock_reads = 0
        allow(described_class).to receive(:monotonic_time).and_wrap_original do |original|
          clock_reads += 1
          raise SecurityError, 'timed out' if clock_reads == interrupted_read

          original.call
        end

        expect { post(name: 'slow') }.to raise_error(SecurityError, 'timed out')
        expect(described_class).not_to be_measuring
        2.times { post(name: 'slow') }

        expect(events.last(4).map { |event| event['category'] }).to eq(%w[command response command response])
      end
    end

    # Rack::Timeout and Timeout raise from another thread, so they can land between any two steps.
    it 'finishes a timing before passing on a timeout, so that own times still add up' do
      request = Thread.current
      allow(described_class).to receive(:event).and_wrap_original do |original, timing, *rest|
        Thread.new { request.raise(SecurityError, 'timed out') }.join if timing.category == :scenario
        original.call(timing, *rest)
      end

      expect { post(name: 'scenarios/basic') }.to raise_error(SecurityError, 'timed out')

      expect(events.map { |event| event.values_at('category', 'failed') })
        .to eq([['factory', false], ['factory', false], ['scenario', false], ['response', true]])
      expect(events.sum { |event| event['own_ms'] }).to be_within(0.05).of(events.last['ms'])
    end

    it 'saves the timings of a request that a timeout interrupts as its own timing finishes' do
      request = Thread.current
      allow(described_class).to receive(:event).and_wrap_original do |original, timing, *rest|
        Thread.new { request.raise(SecurityError, 'timed out') }.join if timing.category == :response
        original.call(timing, *rest)
      end

      expect { post(name: 'slow') }.to raise_error(SecurityError, 'timed out')

      expect(events.map { |event| event['category'] }).to eq(%w[command response])
    end

    it 'does not hold a timeout while it logs that the timings cannot be saved' do
      request = Thread.current
      profiler_folder = configuration.profiler_folder
      configuration.profiler_folder = File.join(folder, 'taken').tap { |path| File.write(path, '') }
      logged = false
      allow(configuration.logger).to receive(:warn)
      allow(configuration.logger).to receive(:warn).with(/could not save profiler timings/) do
        Thread.new { request.raise(SecurityError, 'timed out') }.join
        logged = true
      end

      expect { post(name: 'slow') }.to raise_error(SecurityError, 'timed out')
      expect(logged).to be(false)
      configuration.profiler_folder = profiler_folder
      post(name: 'slow')

      expect(events.map { |event| event['category'] }).to eq(%w[command response])
    end

    # FactoryBot sends its notification before it finds out that there is no such strategy.
    it 'does not save attributes sent where a factory strategy belongs' do
      write_command('strategy', 'FactoryBot::FactoryRunner.new(:profiled_post, command_options, []).run')

      expect(post(name: 'strategy', options: { password: 'secret' }).first).to eq(500)
      expect(events.map { |event| event['name'] }).to eq(['custom profiled_post', 'strategy', 'strategy'])
      expect(events.to_s).not_to include('secret')
    end

    it 'runs other requests while one is held up saving its timings' do
      post(name: 'slow') # subscribes the profiler
      write_command('reached', 'REACHED << 1')
      stub_const('REACHED', Queue.new)
      saving = Queue.new
      disk = Queue.new
      allow(File).to receive(:write).and_wrap_original do |original, *args, **options|
        saving << 1
        disk.pop
        original.call(*args, **options)
      end
      requests = [Thread.new { post(name: 'slow') }]
      saving.pop
      requests << Thread.new { post(name: 'reached') }

      expect(Timeout.timeout(5) { REACHED.pop }).to eq(1)
    ensure
      2.times { disk << 1 }
      requests.each(&:join)
    end

    it 'counts a request that a command makes to the middleware once' do
      write_command('reenters', <<~RUBY)
        CypressOnRails::Middleware.new(nil).call('PATH_INFO' => '/__e2e__/command',
                                                 'rack.input' => StringIO.new('{"name":"slow"}')).first
      RUBY
      expect(post(name: 'reenters').first).to eq(201)

      expect(events.map { |event| event.values_at('category', 'name') })
        .to eq([%w[command slow], %w[response slow], %w[command reenters], %w[response reenters]])
      expect(events.sum { |event| event['own_ms'] }).to be_within(0.05).of(events.last['ms'])
    end

    it 'does not time requests for the app' do
      middleware.call('PATH_INFO' => '/posts')

      expect(events).to be_empty
    end

    it 'gives the same reply and saves nothing when the profiler is off' do
      configuration.profiler_enabled = false

      expect(post(name: 'slow')).to eq([201, { 'Content-Type' => 'application/json' }, ['["done"]']])
      expect(File.exist?(configuration.profiler_folder)).to be(false)
    end
  end

  # A plain Rack app has no ActiveSupport until its helper loads FactoryBot. This process already
  # has it, so these requests run in a new one.
  describe 'when e2e_helper.rb is what loads FactoryBot' do
    before do
      FileUtils.mkdir_p(File.join(folder, 'app_commands'))
      File.write(File.join(folder, 'app_commands', 'make.rb'), 'FactoryBot.create(:thing); 1')
      File.write(File.join(folder, 'e2e_helper.rb'), <<~RUBY)
        require 'factory_bot'
        class Thing; def save!; end; end
        FactoryBot.define { factory(:thing) }
        FactoryBot.create(:thing)
      RUBY
    end

    def run_request_in_new_process(setup = '')
      script = <<~RUBY
        require 'cypress_on_rails/middleware'
        abort 'ActiveSupport::Notifications is already loaded' if defined?(ActiveSupport::Notifications)
        CypressOnRails.configure do |config|
          config.install_folder = ARGV[0]
          config.middleware_token = nil # not the one a developer exports
          config.profiler_enabled = true
          config.profiler_folder = File.join(ARGV[0], 'profile')
        end
        #{setup}
        env = { 'PATH_INFO' => '/__e2e__/command', 'rack.input' => StringIO.new('{"name":"make"}') }
        abort 'command failed' unless CypressOnRails::Middleware.new(nil).call(env).first == 201
      RUBY
      Open3.capture2e(RbConfig.ruby, '-I', File.expand_path('../../lib', __dir__), '-r', 'stringio', '-e', script, folder)
    end

    it 'times factories in the first request' do
      output, status = run_request_in_new_process

      expect(status).to be_success, output
      expect(events.map { |event| event['category'] }).to eq(%w[factory factory command response])
    end

    it 'times factories after a timeout interrupted the first request while the profiler was loading' do
      output, status = run_request_in_new_process(<<~RUBY)
        interrupted = false
        CypressOnRails::Profiler.define_singleton_method(:require) do |path|
          next super(path) if interrupted

          interrupted = true
          throw :timed_out
        end
        catch(:timed_out) { CypressOnRails::Profiler.measure_request('interrupted') { nil } }
        abort 'not interrupted' unless interrupted
      RUBY

      expect(status).to be_success, output
      expect(events.map { |event| event['category'] }).to eq(%w[factory factory command response])
    end
  end

  it 'times the database reset and the hook of a state reset' do
    stub_const('DatabaseCleaner', Module.new { def self.clean_with(_strategy) = sleep(0.03) })
    configuration.after_state_reset = -> { sleep 0.01 }
    middleware = CypressOnRails::StateResetMiddleware.new(nil)
    allow(middleware).to receive(:clear_autoloaded_constants)
    hide_const('Rails')

    expect(middleware.call('PATH_INFO' => '/__cypress__/reset_state').first).to eq(200)

    expect(event('database_reset')['ms']).to be_between(30, 1000)
    expect(event('hook')).to include('name' => 'after_state_reset')
    expect(event('response')).to include('name' => 'reset_state', 'failed' => false)
  end

  it 'times the factories of SimpleRailsFactory' do
    stub_const('Post', Class.new { def self.create!(_attributes) = :created })

    result = described_class.measure_request('request') { CypressOnRails::SimpleRailsFactory.create('post') }

    expect(result).to eq(:created)
    expect(event('factory')['name']).to eq('create post')
  end

  it 'times loading the factory files' do
    wrapper = CypressOnRails::SmartFactoryWrapper.new(files: [], factory: CypressOnRails::SimpleRailsFactory)
    described_class.measure_request('request') { wrapper.reload }

    expect(event('factory_reload')['name']).to eq('reload')
  end

  describe 'rake cypress:profile_report' do
    around do |example|
      original_application = Rake.application
      Rake.application = Rake::Application.new
      Rake::Task.define_task(:environment)
      load File.expand_path('../../lib/tasks/cypress.rake', __dir__)
      example.run
    ensure
      Rake.application = original_application
    end

    # Each server process has the same token when it was forked, as Puma's workers are.
    def save_from_another_process
      _pid, status = Process.wait2(fork do
        described_class.measure_request('clean') { described_class.measure(:command, 'clean') { nil } }
        exit!(true)
      end)
      expect(status).to be_success
    end

    before { 2.times { save_from_another_process } }

    it 'adds up the timings two server processes saved in the configured folder' do
      expect { Rake::Task['cypress:profile_report'].invoke }
        .to output(/\(4 timings, 2 files in .*^command +clean +2 /m).to_stdout
    end

    it 'reads another folder when given one' do
      downloaded = File.join(folder, 'downloaded')
      FileUtils.mv(configuration.profiler_folder, downloaded)

      expect { Rake::Task['cypress:profile_report'].invoke(downloaded) }
        .to output(/\(4 timings, 2 files in #{Regexp.escape(downloaded)}\)/).to_stdout
    end
  end

  describe CypressOnRails::ProfilerReport do
    def save(file, *rows)
      path = File.join(folder, 'profile', file)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, rows.map { |row| "#{row.is_a?(Hash) ? JSON.generate(row) : row}\n" }.join)
    end

    def timing(category, name, total, own, failed: false)
      { category: category, name: name, ms: total, own_ms: own, failed: failed }
    end

    let(:report) { described_class.new(configuration.profiler_folder).to_s }

    it 'adds up the files of several shards, in hidden folders too' do
      save('shard-1/timings-1-a.jsonl', timing(:response, 'clean', 100, 10), timing(:database_reset, 'clean', 90, 90))
      save('.shard-2/timings-1-b.jsonl', timing(:response, 'clean', 300, 30), timing(:database_reset, 'clean', 270, 270, failed: true))

      expect(report).to include('Rails time spent on test commands: 400.0 ms (4 timings, 2 files')
      expect(report).to match(/^database_reset +360\.0 +90\.0%$/)
      expect(report).to match(/^response +40\.0 +10\.0%$/)
      # count, total, own, avg, p95, max, failed
      expect(report).to match(/^database_reset +clean +2 +360\.0 +360\.0 +180\.0 +270\.0 +270\.0 +1$/)
    end

    it 'lists the slowest work first' do
      save('timings-1-a.jsonl', timing(:factory, 'create fast', 1, 1), timing(:factory, 'create slow', 9, 9))

      expect(report.index('create slow')).to be < report.index('create fast')
    end

    it 'lists slow factories before the many requests and scenarios that contain them' do
      rows = Array.new(20) do |i|
        [timing(:response, "scenarios/#{i}", 102, 1), timing(:scenario, "scenarios/#{i}", 101, 1), timing(:factory, "create #{i}", 100, 100)]
      end
      save('timings-1-a.jsonl', *rows.flatten)

      expect(report).to include('Slowest by own time (20 of 60)')
      expect(report.scan(/^factory +create \d+ /).size).to eq(20)
    end

    it 'keeps the fraction of an average' do
      save('timings-1-a.jsonl', timing(:command, 'clean', 1, 1), timing(:command, 'clean', 2, 2))

      expect(report).to match(/^command +clean +2 +3\.0 +3\.0 +1\.5 /)
    end

    it 'skips lines it cannot read, such as one a killed server left unfinished' do
      save('timings-1-a.jsonl', timing(:command, 'clean', 5, 5), '{"category":"comm', '{}')

      expect(report).to include('5.0 ms (1 timings').and include('Skipped 2 unreadable lines')
    end

    it 'reads the files in a folder that is named like a timings file' do
      save('timings-archive.jsonl/timings-1-a.jsonl', timing(:command, 'clean', 5, 5))

      expect(report).to include('5.0 ms (1 timings, 1 files')
    end

    it 'keeps each timing on one line, without control characters from a downloaded file' do
      save('timings-1-a.jsonl', timing(:command, "clean\n::error::forged\e[2J", 5, 5))

      expect(report).to match(/^command +clean\?::error::forged\?\[2J +1 /)
      expect(report).not_to match(/^::error|\e/)
    end

    it 'does not call a folder of unreadable files empty' do
      save('timings-1-a.jsonl', '{"category":"comm')

      expect(report).to include('No profiler timings found in').and include('Skipped 1 unreadable lines')
    end

    it 'says so when there are no timings' do
      expect(report).to start_with('No profiler timings found in')
    end
  end
end
