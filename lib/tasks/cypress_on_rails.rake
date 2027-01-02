# frozen_string_literal: true

namespace :cypress_on_rails do
  desc 'Diagnose CypressOnRails setup (pass DOCTOR_JSON=1 or -- --json for JSON output)'
  task :doctor, [:format] => :environment do |_task, args|
    require 'cypress_on_rails/doctor'

    json = CypressOnRails::Doctor.json_output?(argv: ARGV, env: ENV, format: args[:format])
    doctor = CypressOnRails::Doctor.new
    doctor.run
    puts doctor.report(json: json)

    # Consume --json when passed after `--` so Rake does not treat it as another task.
    Rake::Task.define_task('--json') if ARGV.include?('--json') && !Rake::Task.task_defined?('--json')

    exit(doctor.exit_code) unless doctor.healthy?
  end
end
