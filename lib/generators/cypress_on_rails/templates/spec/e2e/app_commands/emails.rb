# Returns the mail the app has sent, oldest first; cy.appEmails and appEmails call it.
# It reads ActionMailer's :test deliveries, so the server must use that delivery method and
# send the mail in its own process (deliver_now, or jobs run inline or worked off in the server).
# Options: clear - true empties the list instead, and returns [].

raise 'emails needs ActionMailer.' unless defined?(ActionMailer::Base)

unless ActionMailer::Base.delivery_method == :test
  raise "emails reads ActionMailer's :test deliveries, but delivery_method is " \
        "#{ActionMailer::Base.delivery_method.inspect}. Set config.action_mailer.delivery_method = :test " \
        'in the environment the test server runs in.'
end

if command_options.is_a?(Hash) && command_options['clear'] == true
  ActionMailer::Base.deliveries.clear
  []
else
  ActionMailer::Base.deliveries.map do |mail|
    # Mail's html_part and text_part skip attachments; a single-part mail is its own body.
    html = mail.multipart? ? mail.html_part : (mail if mail.mime_type == 'text/html')
    text = mail.multipart? ? mail.text_part : (mail if [nil, 'text/plain'].include?(mail.mime_type))
    { 'to' => Array(mail.to), 'cc' => Array(mail.cc), 'bcc' => Array(mail.bcc), 'from' => Array(mail.from),
      'subject' => mail.subject, 'html' => html&.decoded, 'text' => text&.decoded }
  end
end
