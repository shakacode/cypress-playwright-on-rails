# Timed only when the profiler is on, see docs/profiling.md in the cypress-on-rails repository
CypressOnRails::Profiler.measure(:database_reset, 'clean') do
  if defined?(DatabaseCleaner)
    # cleaning the database using database_cleaner
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.clean
  else
    logger.warn "add database_cleaner or update cypress/app_commands/clean.rb"
    Post.delete_all if defined?(Post)
  end
end

CypressOnRails::SmartFactoryWrapper.reload

if defined?(VCR)
  VCR.eject_cassette # make sure we no cassette inserted before the next test starts
  VCR.turn_off!
  WebMock.disable! if defined?(WebMock)
end

Rails.logger.info "APPCLEANED" # used by log_fail.rb
