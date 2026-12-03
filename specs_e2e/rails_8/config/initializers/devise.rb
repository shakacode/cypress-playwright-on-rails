Devise.setup do |config|
  require 'devise/orm/active_record'

  config.mailer_sender = 'e2e@example.com'
end
