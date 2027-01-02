# frozen_string_literal: true

namespace :cypress_on_rails do
  desc 'Diagnose CypressOnRails setup (pass DOCTOR_JSON=1 or -- --json for JSON output)'
  task :doctor, [:format] do |_task, args|
    require 'cypress_on_rails/doctor'

    json = CypressOnRails::Doctor.json_output?(argv: ARGV, env: ENV, format: args[:format])
    boot_error = nil
    original_stdout = $stdout
    saved_stdout = nil
    # Match CypressOnRails::Server#start_server by setting CYPRESS=1 outside production when unset or blank.
    target_env = [ENV.fetch('RAILS_ENV', nil), ENV.fetch('RACK_ENV', nil)].find { |value| value && !value.empty? }
    had_cypress = ENV.key?('CYPRESS')
    previous_cypress = ENV.fetch('CYPRESS', nil)
    injected_cypress = previous_cypress.to_s.strip.empty? && target_env != 'production'
    ENV['CYPRESS'] = '1' if injected_cypress
    begin
      # Redirect fd 1 (and $stdout) to stderr during boot and checks in JSON mode so STDOUT/Logger output stays off stdout.
      if json
        if $stdout.respond_to?(:reopen) && $stdout.respond_to?(:fileno) && $stderr.respond_to?(:fileno)
          saved_stdout = $stdout.dup
          $stdout.reopen($stderr)
        else
          $stdout = $stderr
        end
      end
      begin
        Rake::Task[:environment].invoke if Rake::Task.task_defined?(:environment)
      rescue SyntaxError, LoadError, StandardError => e
        boot_error = e
      end

      doctor = CypressOnRails::Doctor.new(boot_error: boot_error)
      doctor.run
    ensure
      if injected_cypress
        had_cypress ? ENV['CYPRESS'] = previous_cypress : ENV.delete('CYPRESS')
      end
      if saved_stdout
        $stdout.reopen(saved_stdout)
        saved_stdout.close
      end
      $stdout = original_stdout
    end

    puts doctor.report(json: json)

    # Consume --json when passed after `--` so Rake does not treat it as another task.
    Rake::Task.define_task('--json') if ARGV.include?('--json') && !Rake::Task.task_defined?('--json')

    exit(doctor.exit_code) unless doctor.healthy?
  end
end
