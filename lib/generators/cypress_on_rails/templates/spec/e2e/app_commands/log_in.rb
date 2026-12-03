# Signs a user in for the browser that sent this command, so a test can start
# signed in without filling in the sign-in form. cy.forceLogin (Cypress) and
# forceLogin (Playwright) call it. It uses Devise; edit this file if your app
# signs users in another way.
#
# Options (send email or id):
#   email - find the user by email
#   id    - find the user by primary key
#   scope - Devise scope to sign in to, such as "user" or "spree_user".
#           Defaults to the scope Devise maps to the user's model.
#   model - model class name. Defaults to the scope's model, otherwise "User".

raise 'log_in needs Devise. Edit app_commands/log_in.rb to sign users in another way.' unless defined?(Devise)

warden = request && request.env['warden']
unless warden
  raise 'log_in found no Warden in this request. It must run through the cypress-on-rails ' \
        'middleware, and Warden::Manager (added by Devise) must come before it in the middleware stack.'
end

# Rails 8 draws routes lazily in development and test, and devise_for fills Devise.mappings while
# they are drawn. This command can be a fresh server's first request, so draw them now.
rails_app = Rails.application if defined?(Rails) && Rails.respond_to?(:application)
rails_app.reload_routes_unless_loaded if rails_app.respond_to?(:reload_routes_unless_loaded)

login_options = (command_options || {}).to_h.transform_keys(&:to_s)
finder = login_options.slice('email', 'id').reject { |_key, value| value.nil? || value.to_s.empty? }
raise ArgumentError, 'log_in needs an email or id option' if finder.empty?

scope = login_options['scope'].to_s.empty? ? nil : login_options['scope'].to_sym
if scope && !Devise.mappings.key?(scope)
  raise ArgumentError, "log_in: unknown Devise scope #{scope.inspect}. " \
                       "Known scopes: #{Devise.mappings.keys.map(&:inspect).join(', ')}"
end

model_name = login_options['model'].to_s
model = if !model_name.empty?
          model_name.constantize
        elsif scope
          Devise.mappings[scope].to
        else
          'User'.constantize
        end

user = model.find_by(finder)
raise ArgumentError, "log_in: no #{model.name} with #{finder.inspect}" unless user

scope ||= Devise::Mapping.find_scope!(user)
unless user.is_a?(Devise.mappings[scope].to)
  raise ArgumentError, "log_in: Devise scope #{scope.inspect} signs in #{Devise.mappings[scope].to.name}, " \
                       "not #{model.name}. Pass a matching scope and model, or only one of them."
end

# Devise refuses to sign in an inactive user (unconfirmed, locked, ...) by throwing
# :warden, which would turn this request into a sign-in redirect. Fail with the reason.
if user.respond_to?(:active_for_authentication?) && !user.active_for_authentication?
  raise ArgumentError, "log_in: #{model.name} with #{finder.inspect} cannot sign in " \
                       "(#{user.inactive_message})"
end

# An after_set_user hook can refuse the sign-in by throwing :warden, which would
# otherwise turn this request into a sign-in redirect. Catch it and fail with its details.
signed_in = false
refusal = catch(:warden) do
  warden.set_user(user, scope: scope, event: :authentication)
  signed_in = true
  nil
end
unless signed_in
  raise "log_in: a Warden after_set_user hook refused to sign in #{model.name} with " \
        "#{finder.inspect} (#{refusal.inspect})"
end

# A hook can also sign the user straight back out, as a two-factor check might.
unless warden.user(scope: scope, run_callbacks: false)
  raise "log_in: #{model.name} with #{finder.inspect} was signed out again by a Warden " \
        'after_set_user hook, such as a two-factor check'
end

{ 'id' => user.id, 'scope' => scope.to_s }
