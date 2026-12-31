# frozen_string_literal: true

require 'json'
require 'cypress_on_rails/profiler'

module CypressOnRails
  # Adds up every timings file below a folder, so the files of several server
  # processes or CI shards make one report.
  class ProfilerReport
    SLOWEST_LIMIT = 20
    NAME_WIDTH = 40
    CATEGORY_WIDTH = 16
    NUMBER_WIDTH = 11

    def initialize(folder)
      @folder = File.expand_path(folder)
      @files = Dir.glob(File.join('**', Profiler::FILE_PATTERN), File::FNM_DOTMATCH, base: @folder)
                  .select { |file| File.file?(File.join(@folder, file)) }.sort
      @unreadable = 0
      @events = @files.flat_map { |file| read(File.join(@folder, file)) }
    end

    def to_s
      return ["No profiler timings found in #{@folder}", *skipped].join("\n") if @events.empty?

      [heading, category_table, slowest_table].join("\n\n")
    end

    private

    # A server killed while writing can leave half a line behind.
    def read(path)
      File.foreach(path, encoding: 'UTF-8').filter_map do |line|
        event = JSON.parse(line)
        next event if event.is_a?(Hash) && event['ms'].is_a?(Numeric) && event['own_ms'].is_a?(Numeric)

        @unreadable += 1
        nil
      rescue JSON::ParserError
        @unreadable += 1
        nil
      end
    end

    def heading
      ["Rails time spent on test commands: #{ms(own_total)} ms " \
       "(#{@events.size} timings, #{@files.size} files in #{@folder})", *skipped].join("\n")
    end

    def skipped
      ["Skipped #{@unreadable} unreadable lines"] if @unreadable.positive?
    end

    def category_table
      rows = @events.group_by { |event| event['category'] }.map { |category, events| [category, sum(events, 'own_ms')] }
      rows = rows.sort_by { |category, own| [-own, category.to_s] }.map do |category, own|
        table_row([category], [ms(own), "#{ms(own_total.zero? ? 0 : own * 100.0 / own_total)}%"])
      end
      ['By category, own time only (adds up to the time above)',
       table_row(['category'], ['own ms', 'share']), *rows].join("\n")
    end

    def slowest_table
      groups = @events.group_by { |event| event.values_at('category', 'name') }
      # Not by total time: the requests and scenarios around slow work would push it off the list.
      slowest = groups.sort_by { |key, events| [-sum(events, 'own_ms'), -sum(events, 'ms'), key.join(' ')] }
                      .first(SLOWEST_LIMIT)
      title = "Slowest by own time (#{slowest.size} of #{groups.size}), total includes nested work"
      [title, table_row(%w[category name], ['count', 'total ms', 'own ms', 'avg ms', 'p95 ms', 'max ms', 'failed']),
       *slowest.map { |key, events| slowest_row(key, events) }].join("\n")
    end

    def slowest_row((category, name), events)
      durations = events.map { |event| event['ms'] }.sort
      table_row([category, shorten(name.to_s)],
                [events.size, ms(durations.sum), ms(sum(events, 'own_ms')), ms(durations.sum.fdiv(durations.size)),
                 ms(durations[(durations.size * 0.95).ceil - 1]), ms(durations.last),
                 events.count { |event| event['failed'] }])
    end

    # Labels may come from another machine's file, so control characters are not printed.
    def table_row(labels, numbers)
      widths = [CATEGORY_WIDTH, NAME_WIDTH]
      (labels.zip(widths).map { |label, width| label.to_s.scrub('?').gsub(/[[:cntrl:]]/, '?').ljust(width) } +
        numbers.map { |number| number.to_s.rjust(NUMBER_WIDTH) }).join(' ')
    end

    def own_total
      @own_total ||= sum(@events, 'own_ms')
    end

    def sum(events, key)
      events.sum { |event| event[key] }
    end

    def ms(value)
      format('%.1f', value)
    end

    def shorten(name)
      name.length > NAME_WIDTH ? "#{name[0, NAME_WIDTH - 3]}..." : name
    end
  end
end
