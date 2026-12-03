# Stand-ins for the parts of Devise and Warden that app_commands/log_in.rb uses,
# for spec/cypress_on_rails/command_executor_perform_log_in_spec.rb.
module LogInCommandFakes
  # A Devise model class: find_by plus Devise's activatable methods.
  class Model
    attr_reader :id, :email

    def self.records
      @records ||= []
    end

    def self.primary_key = 'id'

    def self.columns = %w[id email]

    def self.find_by(conditions)
      unknown = conditions.keys.map(&:to_s) - columns
      raise ArgumentError, "no column #{unknown.join(', ')}" unless unknown.empty?

      records.find { |record| conditions.all? { |key, value| record.public_send(key).to_s == value.to_s } }
    end

    def initialize(id:, email:, active: true)
      @id = id
      @email = email
      @active = active
    end

    def active_for_authentication?
      @active
    end

    def inactive_message
      :unconfirmed
    end
  end

  # A Warden proxy. Like Warden, set_user stores the user in the session (unless
  # skip_session) before running the after_set_user hooks, and logout clears both.
  class Warden
    attr_reader :signed_in, :logged_out, :session

    # Stand in for after_set_user hooks that sign the user out again, that refuse the
    # sign-in by throwing :warden with these options, or that raise this error.
    attr_accessor :sign_out_after_set_user, :throw_after_set_user, :raise_after_set_user

    # Stands in for a request with no session, or a scope with store: false.
    attr_accessor :skip_session

    # Stands in for a before_logout hook that raises this error before the user is deleted.
    attr_accessor :raise_before_logout

    def initialize(session = {})
      @session = session
    end

    def set_user(user, options)
      @signed_in = [user, options]
      session[options[:scope]] = user unless skip_session
      throw(:warden, throw_after_set_user) if throw_after_set_user
      raise raise_after_set_user if raise_after_set_user

      logout(options[:scope]) if sign_out_after_set_user
    end

    def logout(scope)
      raise raise_before_logout if raise_before_logout

      @signed_in = nil if @signed_in && @signed_in.last[:scope] == scope
      session.delete(scope)
      (@logged_out ||= []) << scope
    end

    def session_serializer
      session = self.session
      Object.new.tap do |serializer|
        serializer.define_singleton_method(:fetch) { |scope| session[scope] }
        serializer.define_singleton_method(:delete) { |scope| session.delete(scope) }
      end
    end

    def user(options)
      raise ArgumentError, 'expected run_callbacks: false' unless options[:run_callbacks] == false

      @signed_in.first if @signed_in && @signed_in.last[:scope] == options[:scope]
    end
  end
end
