# Stand-ins for the parts of Devise and Warden that app_commands/log_in.rb uses,
# for spec/cypress_on_rails/log_in_command_spec.rb.
module LogInCommandFakes
  # A Devise model class: find_by plus Devise's activatable methods.
  class Model
    attr_reader :id, :email

    def self.records
      @records ||= []
    end

    def self.find_by(conditions)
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
    attr_reader :signed_in

    # Stands in for an after_set_user hook that signs the user out again.
    attr_accessor :sign_out_after_set_user

    def set_user(user, options)
      @signed_in = [user, options]
      @signed_in = nil if sign_out_after_set_user
    end

    def user(options)
      raise ArgumentError, 'expected run_callbacks: false' unless options[:run_callbacks] == false

      @signed_in.first if @signed_in && @signed_in.last[:scope] == options[:scope]
    end
  end
end
