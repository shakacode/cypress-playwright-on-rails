# Returns the mail the app has sent, oldest first; cy.appEmails and appEmails call it.
# It reads ActionMailer's :test deliveries, so the server must use that delivery method and
# send the mail in its own process (deliver_now, or jobs run inline or worked off in the server).
# Options: clear - true also empties the list, so the next call returns only newer mail.

raise 'emails needs ActionMailer.' unless defined?(ActionMailer::Base)

unless ActionMailer::Base.delivery_method == :test
  raise "emails reads ActionMailer's :test deliveries, but delivery_method is " \
        "#{ActionMailer::Base.delivery_method.inspect}. Set config.action_mailer.delivery_method = :test " \
        'in the environment the test server runs in.'
end

clear = command_options.is_a?(Hash) && [true, 'true'].include?(command_options['clear'] || command_options[:clear])
deliveries = ActionMailer::Base.deliveries
sent = clear ? deliveries.shift(deliveries.size) : deliveries.dup

sent.map do |mail|
  html = mail.multipart? ? mail.html_part : (mail if mail.mime_type == 'text/html')
  text = mail.multipart? ? mail.text_part : (mail unless mail.mime_type == 'text/html')
  { 'to' => mail.to, 'cc' => mail.cc, 'bcc' => mail.bcc, 'from' => mail.from, 'subject' => mail.subject,
    'html' => html&.decoded, 'text' => text&.decoded }
end
