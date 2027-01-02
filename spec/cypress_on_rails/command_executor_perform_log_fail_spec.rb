require 'cypress_on_rails/command_executor'
require 'json'
require 'tmpdir'

# Runs the generated app_commands/log_fail.rb against a temporary Rails root.
RSpec.describe CypressOnRails::CommandExecutor, '.perform log_fail' do
  let(:command_file) do
    File.expand_path('../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/log_fail.rb', __dir__)
  end
  let(:root) { Dir.mktmpdir }
  let(:log_folder) { "#{root}/log" }

  def run(title)
    described_class.perform(command_file, { 'error_message' => 'boom', 'runnable_full_title' => title })
  end

  before do
    Dir.mkdir(log_folder)
    CypressOnRails.configuration.install_folder = "#{__dir__}/command_executor"
    stub_const('Rails', Struct.new(:root, :env).new(root, 'test'))
  end

  after { FileUtils.remove_entry(root) }

  it 'saves only the log since the last clean, whatever the test title contains' do
    File.write("#{log_folder}/test.log", "first test\nAPPCLEANED\nsecond test\nAPPCLEANED\nfailed test\n")
    run("GET /orders doesn't fail")
    expect(File.read("#{log_folder}/GET %2Forders doesn't fail.log")).to eq("APPCLEANED\nfailed test\n")
  end

  it 'saves the last 10 MB when nothing logged a clean' do
    File.write("#{log_folder}/test.log", "#{'x' * 11 * 1024 * 1024}last line")
    run('title')
    saved = File.read("#{log_folder}/title.log")
    expect([saved.size, saved[-9..]]).to eq([10 * 1024 * 1024, 'last line'])
  end

  it 'still saves the error when the log cannot be read, and says why' do
    allow(described_class.logger).to receive(:warn)
    run('title')
    expect(JSON.parse(File.read("#{log_folder}/title.json"))).to include('error' => 'boom')
    expect(described_class.logger).to have_received(:warn).with(/could not save the server log: No such file/)
  end

  it 'still saves the log when the error cannot be saved' do
    File.write("#{log_folder}/test.log", "APPCLEANED\nfailed test\n")
    Dir.mkdir("#{log_folder}/title.json")
    expect { run('title') }.to raise_error(Errno::EISDIR)
    expect(File.read("#{log_folder}/title.log")).to eq("APPCLEANED\nfailed test\n")
  end
end
