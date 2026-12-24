# Signs a Devise user in for the browser that sent this command; cy.forceLogin and
# forceLogin call it. Edit it if your app signs users in another way.
# Options: email or id, and optionally scope (default: Devise's default scope) or model.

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

# Rails 8 draws routes lazily, and Devise.mappings stays empty until they are drawn.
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
         # The sign-in form's finder; models without :database_authenticatable have only the general one.
         finder_method = model.respond_to?(:find_for_database_authentication) ? :find_for_database_authentication : :find_for_authentication
         model.public_send(finder_method, email: finder['email'])
       else
         raise ArgumentError, 'log_in needs an email or id option'
       end
raise ArgumentError, "log_in: no #{model.name} with #{finder.inspect}" unless user

scope ||= Devise::Mapping.find_scope!(user)

# Start signed out, so nothing an earlier user left in the session carries over. Like Devise's sign_out, load that
# user first so logout hooks receive them. With no user, skip the hooks, which may expect one.
if warden.user(scope: scope, run_callbacks: false)
  warden.logout(scope)
else
  warden.raw_session&.delete("warden.user.#{scope}.session")
end
begin
  # Hooks refuse a sign-in (unconfirmed, locked) by throwing :warden.
  result = catch(:warden) do
    warden.set_user(user, scope: scope, event: :authentication)
    :signed_in
  end
  raise "log_in: Warden refused to sign in #{model.name} with #{finder.inspect} (#{result.inspect})" unless result == :signed_in

  unless warden.session_serializer.fetch(scope) == user
    raise "log_in: #{model.name} with #{finder.inspect} is not signed in. A Warden hook (such as a two-factor " \
          'check) signed them out, the app has no session middleware before the cypress-on-rails middleware, ' \
          "or the #{scope.inspect} scope sets store: false."
  end
rescue StandardError
  # Warden stored the user before its hooks ran. Delete them directly, since logout hooks could fail too.
  warden.session_serializer.delete(scope)
  raise
end

{ 'id' => user.id, 'scope' => scope.to_s }
