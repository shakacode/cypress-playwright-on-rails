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
                         :attachment, keyword_init: true) do
    def multipart? = !(html_part || text_part).nil?
    def attachment? = attachment == true
  end
  fake_part = Struct.new(:decoded)

  define_method(:mail) do |mime_type: 'text/plain', body: 'Hello', html_part: nil, text_part: nil, attachment: false,
                           **headers|
    defaults = { to: ['user@example.com'], cc: nil, bcc: nil, from: ['app@example.com'], subject: 'Welcome' }
    fake_mail.new(**defaults, **headers, mime_type: mime_type, decoded: body, attachment: attachment,
                                         html_part: html_part && fake_part.new(html_part), text_part: text_part && fake_part.new(text_part))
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
    deliveries << mail(subject: 'First', html_part: '<p>Hi</p>', text_part: 'Hi')
    deliveries << mail(subject: 'Second', to: ['other@example.com'], cc: ['cc@example.com'])

    expect(run).to eq([
                        { 'to' => ['user@example.com'], 'cc' => [], 'bcc' => [], 'from' => ['app@example.com'],
                          'subject' => 'First', 'html' => '<p>Hi</p>', 'text' => 'Hi' },
                        { 'to' => ['other@example.com'], 'cc' => ['cc@example.com'], 'bcc' => [], 'from' => ['app@example.com'],
                          'subject' => 'Second', 'html' => nil, 'text' => 'Hello' }
                      ])
    expect(deliveries.size).to eq(2)
  end

  it 'returns a single-part HTML mail as html' do
    deliveries << mail(mime_type: 'text/html', body: '<p>Hi</p>')
    expect(run.first.values_at('html', 'text')).to eq(['<p>Hi</p>', nil])
  end

  it 'returns neither html nor text for a single-part attachment' do
    deliveries << mail(mime_type: 'application/pdf', body: "%PDF-1.7\xFF".b)
    expect(run.first.values_at('html', 'text')).to eq([nil, nil])
  end

  it 'returns neither html nor text for a single-part text attachment' do
    deliveries << mail(mime_type: 'text/plain', body: 'report,rows', attachment: true)
    expect(run.first.values_at('html', 'text')).to eq([nil, nil])
  end

  it 'returns valid UTF-8 for a text part with invalid bytes' do
    deliveries << mail(body: "caf\xE9".b)
    expect(run.first['text']).to eq("caf\uFFFD")
    expect(run.first['text'].encoding).to eq(Encoding::UTF_8)
  end

  it 'clears only the mail it returns, keeping mail another call read or the app sent meanwhile' do
    read = mail(subject: 'Read')
    newer = mail(subject: 'Newer')
    deliveries << read
    list = deliveries
    # Right after this call copies the list, another clear removes the mail and the app sends more.
    deliveries.define_singleton_method(:dup) { super().tap { list.shift && (list << newer) } }

    expect(run({ 'clear' => true }).map { |email| email['subject'] }).to eq(['Read'])
    expect(deliveries).to eq([newer])
  end

  it 'empties the list when asked to clear it' do
    deliveries << mail
    expect(run({ 'clear' => true }).size).to eq(1)
    expect(deliveries).to be_empty
    expect(run).to eq([])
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
