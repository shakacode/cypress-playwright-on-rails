Devise.setup do |config|
  require 'devise/orm/active_record'

  config.mailer_sender = 'e2e@example.com'
end

# For the forceLogin e2e specs: hooks that fail after Warden has stored the user, without
# signing them out, so the specs can check that the browser stays signed out. One refuses the
# user the way a two-factor or lockout hook might; the other raises, like a hook whose
# service is down.
Warden::Manager.after_set_user(only: :authentication) do |user, _auth, _opts|
  throw(:warden, message: :refused_for_test) if user.email == 'refused@example.com'
  raise 'hook failed for test' if user.email == 'raising@example.com'
end
