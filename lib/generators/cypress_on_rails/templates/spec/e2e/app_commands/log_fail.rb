# This file is called when a cypress spec fails and allows for extra logging to be captured
filename = command_options.fetch('runnable_full_title', 'no title').gsub(/[^[:print:]]/, '').tr('/', '-')

# save the log since the last "APPCLEANED", which clean.rb logs, reading back at most 10 MB
log_file = "#{Rails.root}/log/#{Rails.env}.log"
if File.exist?(log_file)
  recent_log = File.open(log_file, 'rb') do |file|
    file.seek(-[file.size, 10 * 1024 * 1024].min, IO::SEEK_END)
    file.read
  end
  File.binwrite("#{Rails.root}/log/#{filename}.log", recent_log[(recent_log.rindex('APPCLEANED') || 0)..])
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
