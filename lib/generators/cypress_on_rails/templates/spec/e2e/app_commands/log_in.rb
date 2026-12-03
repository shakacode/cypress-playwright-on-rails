# Signs a user in for the browser that sent this command, so a test can start
# signed in without filling in the sign-in form. cy.forceLogin (Cypress) and
# forceLogin (Playwright) call it. It uses Devise; edit this file if your app
# signs users in another way.
#
# Options (send email or id, and scope or model):
#   email - find the user by email, as the Devise sign-in form does
#   id    - find the user by primary key
#   scope - Devise scope to sign in to, such as "user" or "spree_user".
#           Defaults to Devise's default scope.
#   model - model class name, such as "Account". Signs in to that model's scope.

raise 'log_in needs Devise. Edit app_commands/log_in.rb to sign users in another way.' unless defined?(Devise)

unless request
  raise 'log_in did not receive the request. It must run through the cypress-on-rails middleware with ' \
        'its built-in command executor.'
end

warden = request.env['warden']
unless warden
  raise 'log_in found no Warden in this request: Warden::Manager (added by Devise) must come before the ' \
        'cypress-on-rails middleware in the middleware stack.'
end

# Rails 8 draws routes lazily in development and test, and devise_for fills Devise.mappings while
# they are drawn. This command can be a fresh server's first request, so draw them now.
rails_app = Rails.application if defined?(Rails) && Rails.respond_to?(:application)
rails_app.reload_routes_unless_loaded if rails_app.respond_to?(:reload_routes_unless_loaded)

login_options = (command_options || {}).to_h.transform_keys(&:to_s).reject { |_key, value| value.to_s.empty? }
raise ArgumentError, 'log_in: pass scope or model, not both' if login_options.key?('scope') && login_options.key?('model')
raise ArgumentError, 'log_in: pass email or id, not both' if login_options.key?('email') && login_options.key?('id')

scope = login_options['scope']&.to_sym
if scope && !Devise.mappings.key?(scope)
  raise ArgumentError, "log_in: unknown Devise scope #{scope.inspect}. " \
                       "Known scopes: #{Devise.mappings.keys.map(&:inspect).join(', ')}"
end
scope ||= Devise.default_scope unless login_options.key?('model')
raise 'log_in: Devise has no scopes. Add devise_for to your routes.' unless scope || login_options.key?('model')

model = scope ? Devise.mappings[scope].to : login_options['model'].constantize

finder = login_options.slice('email', 'id')
user = if finder.key?('id')
         model.find_by(model.primary_key => finder['id'])
       elsif finder.key?('email')
         # The finder Devise's sign-in form uses, with its case and whitespace handling. Models without
         # :database_authenticatable (OmniAuth or passwordless sign-in) have only the general one.
         finder_method = model.respond_to?(:find_for_database_authentication) ? :find_for_database_authentication : :find_for_authentication
         model.public_send(finder_method, email: finder['email'])
       else
         raise ArgumentError, 'log_in needs an email or id option'
       end
raise ArgumentError, "log_in: no #{model.name} with #{finder.inspect}" unless user

scope ||= Devise::Mapping.find_scope!(user)

# Start from a signed-out scope, so nothing an earlier user left in this browser's session carries over.
warden.logout(scope)
begin
  # A Warden hook can refuse the sign-in by throwing :warden, as Devise does for an unconfirmed or
  # locked user. Uncaught, that would turn this request into a sign-in redirect.
  result = catch(:warden) do
    warden.set_user(user, scope: scope, event: :authentication)
    :signed_in
  end
  raise "log_in: Warden refused to sign in #{model.name} with #{finder.inspect} (#{result.inspect})" unless result == :signed_in

  # The next request reads the user from the session.
  unless warden.session_serializer.fetch(scope) == user
    raise "log_in: #{model.name} with #{finder.inspect} is not signed in. A Warden hook (such as a two-factor " \
          'check) signed them out, the app has no session middleware before the cypress-on-rails middleware, ' \
          "or the #{scope.inspect} scope sets store: false."
  end
rescue StandardError
  # Warden stores the user before its hooks run. Delete them from the session directly, rather than
  # through logout, whose hooks could fail too, so the browser stays signed out.
  warden.session_serializer.delete(scope)
  raise
end

{ 'id' => user.id, 'scope' => scope.to_s }
