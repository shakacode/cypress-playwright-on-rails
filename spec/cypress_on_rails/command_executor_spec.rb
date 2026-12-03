require 'cypress_on_rails/command_executor'
require 'rack'

RSpec.describe CypressOnRails::CommandExecutor do
  describe '.perform' do
    let(:folder) { "#{__dir__}/command_executor" }
    subject { described_class }

    def executor_perform(*values)
      subject.perform(*values)
    end

    before do
      CypressOnRails.configuration.install_folder = folder
      DummyTest.values.clear if defined?(DummyTest)
    end

    it 'runs test command' do
      executor_perform("#{folder}/test_command.rb")
      expect(DummyTest.values).to eq(%w(hello))
    end

    it 'runs test command twice' do
      executor_perform("#{folder}/test_command.rb")
      executor_perform("#{folder}/test_command.rb")
      expect(DummyTest.values).to eq(%w(hello hello))
    end

    it 'runs command with options' do
      executor_perform("#{folder}/test_command_with_options.rb", 'my_string')
      expect(DummyTest.values).to eq(%w(my_string))
    end

    it 'lets the command read the request that sent it' do
      request = Rack::Request.new({})
      executor_perform("#{folder}/test_command_with_request.rb", nil, request)
      expect(DummyTest.values).to eq([request])
    end

    it 'gives the command a nil request when called without one' do
      executor_perform("#{folder}/test_command_with_request.rb")
      expect(DummyTest.values).to eq([nil])
    end
  end
end
