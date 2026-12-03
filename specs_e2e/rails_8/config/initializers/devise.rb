Devise.setup do |config|
  require 'devise/orm/active_record'

  config.mailer_sender = 'e2e@example.com'
end

# For the forceLogin e2e specs: refuses one user the way a two-factor or lockout hook might,
# by throwing :warden without signing them out, so the specs can check the browser stays signed out.
Warden::Manager.after_set_user(only: :authentication) do |user, _auth, _opts|
  throw(:warden, message: :refused_for_test) if user.email == 'refused@example.com'
end
