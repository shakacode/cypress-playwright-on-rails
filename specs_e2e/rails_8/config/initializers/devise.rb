Devise.setup do |config|
  require 'devise/orm/active_record'

  config.mailer_sender = 'e2e@example.com'
end

# Refuses one user after Warden stored them, like a two-factor hook, so the forceLogin specs can
# check the browser stays signed out.
Warden::Manager.after_set_user(only: :authentication) do |user, _auth, _opts|
  throw(:warden, message: :refused_for_test) if user.email == 'refused@example.com'
end
