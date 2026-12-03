# Stand-ins for the parts of Devise and Warden that app_commands/log_in.rb uses,
# for spec/cypress_on_rails/command_executor_perform_log_in_spec.rb.
module LogInCommandFakes
  # A Devise model class with the finders log_in uses.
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

    # Like Devise with its default case_insensitive_keys and strip_whitespace_keys.
    def self.find_for_authentication(conditions)
      find_by(conditions.transform_values { |value| value.to_s.strip.downcase })
    end

    # Added by Devise's :database_authenticatable.
    def self.find_for_database_authentication(conditions)
      find_for_authentication(conditions)
    end

    def initialize(id:, email:)
      @id = id
      @email = email
    end
  end

  # A Warden proxy. Like Warden, set_user stores the user in the session (unless
  # skip_session) before the after_set_user hooks run, and logout clears the scope.
  class Warden
    attr_reader :session

    # Stand in for after_set_user hooks that throw :warden with these options, raise
    # this error, or sign the user out again.
    attr_accessor :throw_after_set_user, :raise_after_set_user, :sign_out_after_set_user

    # Stands in for a request with no session, or a scope with store: false.
    attr_accessor :skip_session

    # Stands in for a before_logout hook that raises this error once a user has been set.
    attr_accessor :raise_before_logout_after_set_user

    def initialize
      @session = {}
    end

    def set_user(user, options)
      @user_set = true
      session[options[:scope]] = user unless skip_session
      throw(:warden, throw_after_set_user) if throw_after_set_user
      raise raise_after_set_user if raise_after_set_user

      logout(options[:scope]) if sign_out_after_set_user
    end

    def logout(scope)
      raise raise_before_logout_after_set_user if raise_before_logout_after_set_user && @user_set

      session.delete(scope)
      session.delete("#{scope}.data")
    end

    def session_serializer
      session = self.session
      Object.new.tap do |serializer|
        serializer.define_singleton_method(:fetch) { |scope| session[scope] }
        serializer.define_singleton_method(:delete) { |scope| session.delete(scope) }
      end
    end
  end
end
