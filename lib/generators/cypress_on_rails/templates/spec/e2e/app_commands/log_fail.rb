# This file is called when a cypress spec fails and allows for extra logging to be captured
filename = command_options.fetch('runnable_full_title', 'no title').gsub(/[^[:print:]]/, '').gsub('/', '%2F')

# save the log since the last "APPCLEANED", which clean.rb logs, reading back at most 10 MB
begin
  log_file = "#{Rails.root}/log/#{Rails.env}.log"
  max_bytes = 10 * 1024 * 1024
  recent_log = File.binread(log_file, max_bytes, [File.size(log_file) - max_bytes, 0].max).to_s
  File.binwrite("#{Rails.root}/log/#{filename}.log", recent_log[(recent_log.rindex('APPCLEANED') || 0)..])
rescue SystemCallError => e
  logger.warn "could not save the server log: #{e.message}"
end

# create a json debug file for server debugging
json_result = {}
json_result['error'] = command_options.fetch('error_message', 'no error message')

if defined?(ActiveRecord::Base)
  json_result['records'] =
    ActiveRecord::Base.descendants.each_with_object({}) do |record_class, records|
      begin
        records[record_class.to_s] = record_class.limit(100).map(&:attributes)
      rescue
      end
    end
end

File.open("#{Rails.root}/log/#{filename}.json", "w+") do |file|
  file << JSON.pretty_generate(json_result)
end
