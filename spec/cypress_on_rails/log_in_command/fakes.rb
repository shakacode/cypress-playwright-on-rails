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

  # A Warden proxy that records who was signed in to which scope.
  class Warden
    attr_reader :signed_in, :logged_out

    # Stand in for after_set_user hooks that sign the user out again, or that
    # refuse the sign-in by throwing :warden with these options.
    attr_accessor :sign_out_after_set_user, :throw_after_set_user

    # Stands in for a request with no session, or a scope with store: false.
    attr_accessor :skip_session

    def session_serializer
      warden = self
      Object.new.tap do |serializer|
        serializer.define_singleton_method(:stored?) { |scope| !warden.skip_session && !warden.user(scope: scope, run_callbacks: false).nil? }
      end
    end

    def set_user(user, options)
      @signed_in = [user, options]
      throw(:warden, throw_after_set_user) if throw_after_set_user
      @signed_in = nil if sign_out_after_set_user
    end

    def logout(scope)
      @signed_in = nil if @signed_in && @signed_in.last[:scope] == scope
      (@logged_out ||= []) << scope
    end

    def user(options)
      raise ArgumentError, 'expected run_callbacks: false' unless options[:run_callbacks] == false

      @signed_in.first if @signed_in && @signed_in.last[:scope] == options[:scope]
    end
  end
end
