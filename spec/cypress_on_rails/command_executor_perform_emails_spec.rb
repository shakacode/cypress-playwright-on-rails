require 'cypress_on_rails/command_executor'

# Runs the generated app_commands/emails.rb with a fake ActionMailer; the rails_8 example app
# reads real deliveries.
RSpec.describe CypressOnRails::CommandExecutor, '.perform emails' do
  let(:command_file) do
    File.expand_path('../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/emails.rb', __dir__)
  end
  let(:deliveries) { [] }

  # The parts of a Mail::Message the command reads.
  fake_mail = Struct.new(:to, :cc, :bcc, :from, :subject, :mime_type, :decoded, :html_part, :text_part,
                         keyword_init: true) do
    def multipart? = !(html_part || text_part).nil?
  end
  fake_part = Struct.new(:decoded)

  define_method(:mail) do |html: nil, text: nil, mime_type: 'text/plain', body: 'Hello', **headers|
    fake_mail.new(to: ['user@example.com'], from: ['app@example.com'], subject: 'Welcome', **headers,
                  mime_type: mime_type, decoded: body,
                  html_part: html && fake_part.new(html), text_part: text && fake_part.new(text))
  end

  def run(options = nil)
    described_class.perform(command_file, options)
  end

  before do
    CypressOnRails.configuration.install_folder = "#{__dir__}/command_executor"
    stub_const('ActionMailer::Base', Class.new)
    sent = deliveries
    ActionMailer::Base.define_singleton_method(:deliveries) { sent }
    ActionMailer::Base.define_singleton_method(:delivery_method) { :test }
  end

  it 'returns the sent mail, oldest first, with its HTML and text parts' do
    deliveries << mail(subject: 'First', html: '<p>Hi</p>', text: 'Hi')
    deliveries << mail(subject: 'Second', to: ['other@example.com'], cc: ['cc@example.com'], bcc: ['bcc@example.com'])

    expect(run).to eq(
      [{ 'to' => ['user@example.com'], 'cc' => [], 'bcc' => [], 'from' => ['app@example.com'],
         'subject' => 'First', 'html' => '<p>Hi</p>', 'text' => 'Hi' },
       { 'to' => ['other@example.com'], 'cc' => ['cc@example.com'], 'bcc' => ['bcc@example.com'], 'from' => ['app@example.com'],
         'subject' => 'Second', 'html' => nil, 'text' => 'Hello' }]
    )
    expect(deliveries.size).to eq(2)
  end

  it 'returns a single-part HTML mail as html, and no body for a single-part file' do
    deliveries << mail(mime_type: 'text/html', body: '<p>Hi</p>')
    deliveries << mail(mime_type: 'application/pdf', body: '%PDF')
    expect(run.map { |email| email.values_at('html', 'text') }).to eq([['<p>Hi</p>', nil], [nil, nil]])
  end

  it 'empties the list when asked to clear it, returning an empty list' do
    deliveries << mail
    expect(run({ 'clear' => true })).to eq([])
    expect(deliveries).to be_empty
  end

  it 'fails readably when mail is not delivered with the :test method' do
    ActionMailer::Base.define_singleton_method(:delivery_method) { :smtp }
    expect { run }.to raise_error(RuntimeError, /delivery_method is :smtp. Set config.action_mailer.delivery_method = :test/)
  end

  it 'fails readably without ActionMailer' do
    hide_const('ActionMailer::Base')
    expect { run }.to raise_error(RuntimeError, 'emails needs ActionMailer.')
  end
end
