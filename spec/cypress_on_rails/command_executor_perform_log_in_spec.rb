require 'cypress_on_rails/command_executor'
require 'active_support/core_ext/string/inflections'
require 'rack'
require_relative 'log_in_command/fakes'

# Runs the generated log_in.rb with fake Devise and Warden; specs_e2e/rails_8 uses the real ones.
RSpec.describe CypressOnRails::CommandExecutor, '.perform' do
  let(:command_file) do
    File.expand_path('../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/log_in.rb', __dir__)
  end
  let(:warden) { LogInCommandFakes::Warden.new }
  let(:request) { Rack::Request.new('warden' => warden) }
  let(:mappings) { { user: mapping(User), spree_user: mapping(Spree::User), admin: mapping(User) } }

  def mapping(model)
    Struct.new(:to).new(model)
  end

  def run(options, command_request = request)
    CypressOnRails::CommandExecutor.perform(command_file, options, command_request)
  end

  before do
    CypressOnRails.configuration.install_folder = "#{__dir__}/command_executor"

    stub_const('User', Class.new(LogInCommandFakes::Model) { def self.name = 'User' })
    stub_const('Spree::User', Class.new(LogInCommandFakes::Model) { def self.name = 'Spree::User' })
    User.records.replace([User.new(id: 1, email: 'user@example.com')])
    Spree::User.records.replace([Spree::User.new(id: 7, email: 'shopper@example.com')])

    devise_mappings = mappings
    stub_const('Devise', Module.new)
    Devise.define_singleton_method(:mappings) { devise_mappings }
    Devise.define_singleton_method(:default_scope) { devise_mappings.keys.first }
    stub_const('Devise::Mapping', Class.new)
    Devise::Mapping.define_singleton_method(:find_scope!) do |user|
      devise_mappings.find { |_scope, mapping| user.is_a?(mapping.to) }.first
    end
  end

  it "signs the user in to Devise's default scope" do
    expect(run({ 'email' => 'user@example.com' })).to eq('id' => 1, 'scope' => 'user')
    expect(warden.session).to eq(user: User.find_by(id: 1))
  end

  it 'finds the user by email as the Devise sign-in form does' do
    expect(run({ 'email' => ' User@Example.com ' })).to eq('id' => 1, 'scope' => 'user')
  end

  it 'finds the user by email on a model without :database_authenticatable' do
    stub_const('Member', Class.new(LogInCommandFakes::Model) do
      def self.name = 'Member'
      singleton_class.send(:undef_method, :find_for_database_authentication)
    end)
    Member.records.replace([Member.new(id: 5, email: 'member@example.com')])
    mappings[:member] = mapping(Member)

    expect(run({ 'email' => 'Member@Example.com', 'scope' => 'member' })).to eq('id' => 5, 'scope' => 'member')
  end

  it "finds the user by id through the model's primary key" do
    stub_const('Account', Class.new(LogInCommandFakes::Model) do
      def self.name = 'Account'
      def self.primary_key = 'uuid'
      def self.columns = %w[uuid email]
      def uuid = id
    end)
    Account.records.replace([Account.new(id: 'a-1', email: 'account@example.com')])
    mappings[:account] = mapping(Account)

    expect(run({ 'id' => 'a-1', 'scope' => 'account' })).to eq('id' => 'a-1', 'scope' => 'account')
  end

  it "uses the scope's model when a scope is given" do
    expect(run({ 'email' => 'shopper@example.com', 'scope' => 'spree_user' })).to eq('id' => 7, 'scope' => 'spree_user')
  end

  it "uses the model's scope when a model is given" do
    expect(run({ 'email' => 'shopper@example.com', 'model' => 'Spree::User' })).to eq('id' => 7, 'scope' => 'spree_user')
  end

  it 'signs in to the scope given when the model maps to more than one' do
    expect(run({ 'email' => 'user@example.com', 'scope' => 'admin' })).to eq('id' => 1, 'scope' => 'admin')
    expect(warden.session).to eq(admin: User.find_by(id: 1))
  end

  it 'draws lazily loaded Rails routes before reading the Devise scopes' do
    # Like a fresh Rails 8 server: no mappings until routes are drawn.
    devise_mappings = mappings
    drawn = devise_mappings.dup
    devise_mappings.clear
    application = Object.new
    application.define_singleton_method(:reload_routes_unless_loaded) { devise_mappings.replace(drawn) }
    stub_const('Rails', Module.new)
    Rails.define_singleton_method(:application) { application }

    expect(run({ 'email' => 'user@example.com', 'scope' => 'admin' })).to eq('id' => 1, 'scope' => 'admin')
  end

  it 'starts from a signed-out scope, dropping what an earlier user left in the session' do
    warden.session.merge!(user: User.new(id: 3, email: 'earlier@example.com'), 'warden.user.user.session' => 'stale')
    run({ 'email' => 'user@example.com' })
    expect(warden.session).to eq(user: User.find_by(id: 1))
  end

  it 'gives logout hooks the earlier user' do
    earlier = User.new(id: 3, email: 'earlier@example.com')
    warden.session[:user] = earlier
    logged_out = []
    warden.before_logout = ->(user) { logged_out << user }
    run({ 'email' => 'user@example.com' })
    expect(logged_out).to eq([earlier])
  end

  it 'runs no logout hooks, but drops stale session data, when nobody is signed in' do
    warden.session['warden.user.user.session'] = 'stale'
    warden.before_logout = :email.to_proc
    expect(run({ 'email' => 'user@example.com' })).to eq('id' => 1, 'scope' => 'user')
    expect(warden.session).to eq(user: User.find_by(id: 1))
  end

  it 'names the known scopes when the scope is unknown' do
    expect { run({ 'email' => 'user@example.com', 'scope' => 'customer' }) }
      .to raise_error(ArgumentError, /unknown Devise scope :customer. Known scopes: :user, :spree_user, :admin/)
  end

  it 'fails when given both a scope and a model' do
    expect { run({ 'email' => 'user@example.com', 'scope' => 'user', 'model' => 'User' }) }
      .to raise_error(ArgumentError, 'log_in: pass scope or model, not both')
  end

  it 'fails, leaving the session as it was, when given both an email and an id' do
    earlier = User.new(id: 3, email: 'earlier@example.com')
    warden.session[:user] = earlier
    expect { run({ 'email' => 'user@example.com', 'id' => 1 }) }
      .to raise_error(ArgumentError, 'log_in: pass email or id, not both')
    expect(warden.session).to eq(user: earlier)
  end

  it 'fails without an email or id' do
    expect { run({ 'email' => '' }) }.to raise_error(ArgumentError, 'log_in needs an email or id option')
    expect { run(nil) }.to raise_error(ArgumentError, 'log_in needs an email or id option')
  end

  it 'fails when no user matches' do
    expect { run({ 'email' => 'nobody@example.com' }) }
      .to raise_error(ArgumentError, /log_in: no User with \{"email" ?=> ?"nobody@example.com"\}/)
  end

  it 'fails with the details, signed out, when a Warden hook refuses the sign-in' do
    warden.throw_after_set_user = { scope: :user, message: :unconfirmed }
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /Warden refused to sign in User .*\(\{.*unconfirmed.*\}\)/)
    expect(warden.session).to eq({})
  end

  it 'passes on the error, signed out, when a Warden hook raises' do
    warden.raise_after_set_user = RuntimeError.new('lockout service is down')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, 'lockout service is down')
    expect(warden.session).to eq({})
  end

  it 'leaves the session as it was when the options are wrong or the user is missing' do
    earlier = User.new(id: 3, email: 'earlier@example.com')
    warden.session[:user] = earlier
    expect { run({ 'email' => 'nobody@example.com' }) }.to raise_error(ArgumentError, /no User/)
    expect(warden.session).to eq(user: earlier)
  end

  it 'fails readably when Devise has no scopes' do
    mappings.clear
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, 'log_in: Devise has no scopes. Add devise_for to your routes.')
  end

  it 'removes a refused user without running logout hooks, which could fail too' do
    warden.throw_after_set_user = { scope: :user, message: :unconfirmed }
    warden.raise_before_logout_after_set_user = RuntimeError.new('audit log is down')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, /Warden refused to sign in User/)
    expect(warden.session).to eq({})
  end

  it 'fails when a Warden hook signs the user out again' do
    warden.sign_out_after_set_user = true
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /User with .* is not signed in. A Warden hook \(such as a two-factor check\)/)
  end

  it 'fails, signed out, when Warden does not store the user in the session' do
    warden.skip_session = true
    warden.session[:user] = User.new(id: 3, email: 'earlier@example.com')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, /is not signed in/)
    expect(warden.session).to eq({})
  end

  it 'fails when the request has no Warden' do
    expect { run({ 'email' => 'user@example.com' }, Rack::Request.new({})) }
      .to raise_error(RuntimeError, /found no Warden in this request/)
  end

  it 'fails when it does not receive the request, as through a custom executor' do
    expect { run({ 'email' => 'user@example.com' }, nil) }
      .to raise_error(RuntimeError, /did not receive the request/)
  end

  it 'fails when Devise is not loaded' do
    hide_const('Devise')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, /log_in needs Devise/)
  end
end
