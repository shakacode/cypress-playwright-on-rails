require 'cypress_on_rails/command_executor'
require 'active_support/core_ext/string/inflections'
require 'rack'
require_relative 'log_in_command/fakes'

# Runs the generated app_commands/log_in.rb through CommandExecutor.perform with a
# stand-in for Devise and Warden. The end-to-end example app in specs_e2e/rails_8
# signs in through the real Devise.
RSpec.describe CypressOnRails::CommandExecutor, '.perform' do
  let(:command_file) do
    File.expand_path('../../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/log_in.rb', __dir__)
  end
  let(:warden) { LogInCommandFakes::Warden.new }
  let(:request) { Rack::Request.new('warden' => warden) }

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
    User.records.replace([User.new(id: 1, email: 'user@example.com'),
                          User.new(id: 2, email: 'pending@example.com', active: false)])
    Spree::User.records.replace([Spree::User.new(id: 7, email: 'shopper@example.com')])

    mappings = { user: mapping(User), spree_user: mapping(Spree::User), admin: mapping(User) }
    stub_const('Devise', Module.new)
    Devise.define_singleton_method(:mappings) { mappings }
    stub_const('Devise::Mapping', Class.new)
    Devise::Mapping.define_singleton_method(:find_scope!) do |user|
      mappings.find { |_scope, mapping| user.is_a?(mapping.to) }.first
    end
  end

  it 'signs the user in to the scope Devise maps to the default User model' do
    expect(run({ 'email' => 'user@example.com' })).to eq('id' => 1, 'scope' => 'user')
    expect(warden.signed_in).to eq([User.find_by(id: 1), { scope: :user, event: :authentication }])
    expect(warden.session).to eq(user: User.find_by(id: 1))
  end

  it 'draws lazily loaded Rails routes before reading the Devise scopes' do
    # Like a fresh Rails 8 server: devise_for has not run, so there are no mappings until routes are drawn.
    drawn = { user: mapping(User), spree_user: mapping(Spree::User), admin: mapping(User) }
    mappings = {}
    Devise.define_singleton_method(:mappings) { mappings }
    application = Object.new
    application.define_singleton_method(:reload_routes_unless_loaded) { mappings.replace(drawn) }
    stub_const('Rails', Module.new)
    Rails.define_singleton_method(:application) { application }

    expect(run({ 'email' => 'user@example.com', 'scope' => 'admin' })).to eq('id' => 1, 'scope' => 'admin')
  end

  it 'finds the user by id' do
    run({ 'id' => 1 })
    expect(warden.signed_in.first.email).to eq('user@example.com')
  end

  it "finds the user by id through the model's primary key" do
    stub_const('Account', Class.new(LogInCommandFakes::Model) do
      def self.name = 'Account'
      def self.primary_key = 'uuid'
      def self.columns = %w[uuid email]
      def uuid = id
    end)
    Account.records.replace([Account.new(id: 'a-1', email: 'account@example.com')])
    Devise.mappings[:account] = mapping(Account)

    expect(run({ 'id' => 'a-1', 'scope' => 'account' })).to eq('id' => 'a-1', 'scope' => 'account')
  end

  it "uses the scope's model when only a scope is given" do
    expect(run({ 'email' => 'shopper@example.com', 'scope' => 'spree_user' })).to eq('id' => 7, 'scope' => 'spree_user')
    expect(warden.signed_in.last).to eq(scope: :spree_user, event: :authentication)
  end

  it 'finds the scope from a model given alone' do
    expect(run({ 'email' => 'shopper@example.com', 'model' => 'Spree::User' })).to eq('id' => 7, 'scope' => 'spree_user')
  end

  it 'signs in to the scope given even when the model maps to another one first' do
    expect(run({ 'email' => 'user@example.com', 'scope' => 'admin' })).to eq('id' => 1, 'scope' => 'admin')
  end

  it 'names the known scopes when the scope is unknown' do
    expect { run({ 'email' => 'user@example.com', 'scope' => 'customer' }) }
      .to raise_error(ArgumentError, /unknown Devise scope :customer. Known scopes: :user, :spree_user, :admin/)
    expect(warden.signed_in).to be_nil
  end

  it 'fails without an email or id' do
    expect { run({ 'email' => '' }) }.to raise_error(ArgumentError, 'log_in needs an email or id option')
    expect { run(nil) }.to raise_error(ArgumentError, 'log_in needs an email or id option')
  end

  it 'fails when no user matches' do
    expect { run({ 'email' => 'nobody@example.com' }) }
      .to raise_error(ArgumentError, /log_in: no User with \{"email" ?=> ?"nobody@example.com"\}/)
  end

  it 'fails with the reason when Devise would refuse the user' do
    expect { run({ 'email' => 'pending@example.com' }) }
      .to raise_error(ArgumentError, /cannot sign in \(unconfirmed\)/)
    expect(warden.signed_in).to be_nil
  end

  it 'fails with the details when a Warden hook throws :warden' do
    warden.throw_after_set_user = { scope: :user, message: :timeout }
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /hook refused to sign in User .*\(\{.*timeout.*\}\)/)
    # Warden stores the user before the hooks run, so the refusal must sign them out again.
    expect(warden.session).to eq({})
    expect(warden.logged_out).to eq([:user])
  end

  it 'signs the user out again and re-raises when a Warden hook raises' do
    warden.raise_after_set_user = RuntimeError.new('lockout service is down')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, 'lockout service is down')
    expect(warden.session).to eq({})
    expect(warden.logged_out).to eq([:user])
  end

  it 'fails when the scope signs in a different model than the one given' do
    expect { run({ 'email' => 'shopper@example.com', 'model' => 'Spree::User', 'scope' => 'user' }) }
      .to raise_error(ArgumentError, 'log_in: Devise scope :user signs in User, not Spree::User. ' \
                                     'Pass a matching scope and model, or only one of them.')
    expect(warden.signed_in).to be_nil
  end

  it 'fails when a Warden hook signs the user out again' do
    warden.sign_out_after_set_user = true
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /was signed out again by a Warden after_set_user hook/)
  end

  it 'still deletes the stored user and reports the original failure when a before_logout hook raises' do
    warden.raise_after_set_user = RuntimeError.new('lockout service is down')
    warden.raise_before_logout = RuntimeError.new('audit log is down')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, 'lockout service is down')
    expect(warden.session).to eq({})
  end

  it 'fails when Warden does not store the sign-in in the session' do
    warden.skip_session = true
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /Warden did not store User with .* in the session/)
  end

  it 'fails, and signs the scope out, when the session still holds another user' do
    other_user = User.new(id: 3, email: 'other@example.com')
    warden.session[:user] = other_user
    warden.skip_session = true
    expect { run({ 'email' => 'user@example.com' }) }
      .to raise_error(RuntimeError, /Warden did not store User with .* in the session/)
    expect(warden.session).to eq({})
  end

  it 'fails when the request has no Warden' do
    expect { run({ 'email' => 'user@example.com' }, Rack::Request.new({})) }
      .to raise_error(RuntimeError, /found no Warden in this request/)
    expect { run({ 'email' => 'user@example.com' }, nil) }
      .to raise_error(RuntimeError, /found no Warden in this request/)
  end

  it 'fails when Devise is not loaded' do
    hide_const('Devise')
    expect { run({ 'email' => 'user@example.com' }) }.to raise_error(RuntimeError, /log_in needs Devise/)
  end
end
