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

# Valid UTF-8, so the reply always encodes as JSON.
utf8 = ->(string) { string&.encode('UTF-8', invalid: :replace, undef: :replace)&.scrub }

# The parts a reader sees: leaves outside any attachment, even one without a filename.
body_parts = lambda do |part|
  next [] if part.attachment? || part.content_disposition.to_s.start_with?('attachment')

  part.multipart? ? part.parts.flat_map(&body_parts) : [part]
end

if command_options.is_a?(Hash) && command_options['clear'] == true
  ActionMailer::Base.deliveries.clear
  []
else
  ActionMailer::Base.deliveries.dup.map do |mail|
    parts = body_parts.call(mail)
    html = parts.find { |part| part.mime_type == 'text/html' }
    text = parts.find { |part| [nil, 'text/plain'].include?(part.mime_type) }
    { 'to' => Array(mail.to).map(&utf8), 'cc' => Array(mail.cc).map(&utf8), 'bcc' => Array(mail.bcc).map(&utf8),
      'from' => Array(mail.from).map(&utf8), 'subject' => utf8.call(mail.subject),
      'html' => utf8.call(html&.decoded), 'text' => utf8.call(text&.decoded) }
  end
end
