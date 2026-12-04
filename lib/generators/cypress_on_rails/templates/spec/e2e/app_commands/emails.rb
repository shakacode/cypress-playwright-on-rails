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

clear = command_options.is_a?(Hash) && command_options['clear'] == true
deliveries = ActionMailer::Base.deliveries
sent = deliveries.dup
# Valid UTF-8, so the reply always encodes as JSON, even for a part in an unexpected charset.
body = ->(part) { part && part.decoded.encode('UTF-8', invalid: :replace, undef: :replace).scrub }

emails = sent.map do |mail|
  single = !mail.multipart? && !mail.attachment?
  html = mail.multipart? ? mail.html_part : (mail if single && mail.mime_type == 'text/html')
  text = mail.multipart? ? mail.text_part : (mail if single && [nil, 'text/plain'].include?(mail.mime_type))
  { 'to' => Array(mail.to), 'cc' => Array(mail.cc), 'bcc' => Array(mail.bcc), 'from' => Array(mail.from),
    'subject' => mail.subject, 'html' => body.call(html), 'text' => body.call(text) }
end
# Removes only the mail this call returns, so mail sent meanwhile, or read by another call, stays.
deliveries.delete_if { |mail| sent.any? { |returned| returned.equal?(mail) } } if clear
emails
