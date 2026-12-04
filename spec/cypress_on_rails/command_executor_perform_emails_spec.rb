require 'cypress_on_rails/command_executor'

# Runs the generated app_commands/emails.rb with a fake ActionMailer; the rails_8 example app
# reads real deliveries.
RSpec.describe CypressOnRails::CommandExecutor, '.perform emails' do
  let(:command_file) do
    File.expand_path('../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/emails.rb', __dir__)
  end
  let(:deliveries) { [] }

  # The parts of a Mail::Message the command reads. A message with parts is multipart.
  fake_mail = Struct.new(:to, :cc, :bcc, :from, :subject, :mime_type, :decoded, :content_disposition, :parts,
                         keyword_init: true) do
    def multipart? = !parts.nil?
    def attachment? = content_disposition.to_s.include?('filename=')
  end

  define_method(:part) do |mime_type, body, content_disposition = nil, parts: nil|
    fake_mail.new(mime_type: mime_type, decoded: body, content_disposition: content_disposition, parts: parts)
  end

  define_method(:mail) do |parts: nil, mime_type: 'text/plain', body: 'Hello', content_disposition: nil, **headers|
    fake_mail.new(to: ['user@example.com'], from: ['app@example.com'], subject: 'Welcome', **headers,
                  mime_type: parts ? 'multipart/alternative' : mime_type, decoded: body,
                  content_disposition: content_disposition, parts: parts)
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
    deliveries << mail(subject: 'First', parts: [part('text/plain', 'Hi'), part('text/html', '<p>Hi</p>')])
    deliveries << mail(subject: 'Second', to: ['other@example.com'], cc: ['cc@example.com'])

    expect(run).to eq(
      [{ 'to' => ['user@example.com'], 'cc' => [], 'bcc' => [], 'from' => ['app@example.com'],
         'subject' => 'First', 'html' => '<p>Hi</p>', 'text' => 'Hi' },
       { 'to' => ['other@example.com'], 'cc' => ['cc@example.com'], 'bcc' => [], 'from' => ['app@example.com'],
         'subject' => 'Second', 'html' => nil, 'text' => 'Hello' }]
    )
    expect(deliveries.size).to eq(2)
  end

  it 'returns a single-part HTML mail as html' do
    deliveries << mail(mime_type: 'text/html', body: '<p>Hi</p>')
    expect(run.first.values_at('html', 'text')).to eq(['<p>Hi</p>', nil])
  end

  it 'never returns an attachment as a body, even one without a filename' do
    deliveries << mail(mime_type: 'application/pdf', body: '%PDF')
    deliveries << mail(body: 'report,rows', content_disposition: 'attachment')
    deliveries << mail(parts: [part('text/html', '<p>Hi</p>'), part('text/plain', 'report,rows', 'attachment')])
    deliveries << mail(parts: [part('text/plain', 'notes', 'inline; filename=notes.txt'), part('text/html', '<p>Hi</p>')])

    expect(run.map { |email| email.values_at('html', 'text') })
      .to eq([[nil, nil], [nil, nil], ['<p>Hi</p>', nil], ['<p>Hi</p>', nil]])
  end

  it 'skips the parts inside an attached multipart document' do
    document = part('multipart/alternative', nil, 'attachment', parts: [part('text/html', '<p>Document</p>')])
    deliveries << mail(parts: [part('text/plain', 'Body'), document])
    expect(run.first.values_at('html', 'text')).to eq([nil, 'Body'])
  end

  it 'returns valid UTF-8 for an address, subject or body with invalid bytes' do
    deliveries << mail(bcc: ["a\xFF@example.com".b], subject: "Re\xFF".b, body: "caf\xE9".b)
    expect(run.first.values_at('bcc', 'subject', 'text')).to eq([["a\uFFFD@example.com"], "Re\uFFFD", "caf\uFFFD"])
  end

  it 'empties the list when asked to clear it, returning nothing' do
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
