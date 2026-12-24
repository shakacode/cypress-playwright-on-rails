# Stand-ins for the parts of Devise and Warden that app_commands/log_in.rb uses.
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

  # A Warden proxy: set_user stores the user before its hooks run, as Warden does.
  class Warden
    attr_reader :session

    # after_set_user hooks that throw :warden, raise, or sign the user out again.
    attr_accessor :throw_after_set_user, :raise_after_set_user, :sign_out_after_set_user

    # No session, or a scope with store: false.
    attr_accessor :skip_session

    # A before_logout hook that raises once a user has been set.
    attr_accessor :raise_before_logout_after_set_user

    # A before_logout hook, called with the user Warden has loaded for the scope.
    attr_accessor :before_logout

    def initialize
      @session = {}
      @users = {}
    end

    alias raw_session session

    # Loads the user from the session, which logout does not do.
    def user(scope:, run_callbacks:)
      raise ArgumentError, 'log_in must not run fetch hooks' if run_callbacks

      @users[scope] ||= session[scope]
    end

    def set_user(user, options)
      @user_set = true
      @users[options[:scope]] = user
      session[options[:scope]] = user unless skip_session
      throw(:warden, throw_after_set_user) if throw_after_set_user
      raise raise_after_set_user if raise_after_set_user

      logout(options[:scope]) if sign_out_after_set_user
    end

    def logout(scope)
      raise raise_before_logout_after_set_user if raise_before_logout_after_set_user && @user_set

      user = @users.delete(scope)
      before_logout&.call(user)
      session.delete(scope)
      session.delete("warden.user.#{scope}.session")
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
