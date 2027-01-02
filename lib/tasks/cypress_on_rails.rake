# frozen_string_literal: true

namespace :cypress_on_rails do
  desc 'Diagnose CypressOnRails setup (pass DOCTOR_JSON=1 or -- --json for JSON output)'
  task :doctor, [:format] do |_task, args|
    require 'cypress_on_rails/doctor'

    json = CypressOnRails::Doctor.json_output?(argv: ARGV, env: ENV, format: args[:format])
    boot_error = nil
    original_stdout = $stdout
    begin
      # Keep boot-time chatter off stdout in JSON mode so stdout stays a single JSON document.
      $stdout = $stderr if json
      Rake::Task[:environment].invoke if Rake::Task.task_defined?(:environment)
    rescue SyntaxError, LoadError, StandardError => e
      boot_error = e
    ensure
      $stdout = original_stdout
    end

    doctor = CypressOnRails::Doctor.new(boot_error: boot_error)
    doctor.run
    puts doctor.report(json: json)

    # Consume --json when passed after `--` so Rake does not treat it as another task.
    Rake::Task.define_task('--json') if ARGV.include?('--json') && !Rake::Task.task_defined?('--json')

    exit(doctor.exit_code) unless doctor.healthy?
  end
end
