module CypressOnRails
  # Truncates every table except the given ones, quickly on MySQL.
  #
  # MySQL truncates one table at a time and is slow even on empty ones, so there
  # this skips tables whose next id is still 1. In every other case it is the
  # same as DatabaseCleaner.clean_with(:truncation).
  def self.reset_database(except: [])
    DatabaseReset.call(Array(except).map(&:to_s))
  end

  module DatabaseReset
    class << self
      def call(except)
        DatabaseCleaner::Safeguard.new.run
        if only_mysql?
          # Repeat, because a late request can write while truncating waits for it.
          3.times do
            tables = used_tables + tables_without_ids - except
            # MySQL would read a name like `other.posts` as a table in another database.
            break if tables.grep(/\./).any?

            # DatabaseCleaner reads an empty `only` as every table, and 1.x refuses `only` with `except`.
            DatabaseCleaner.clean_with(:truncation, only: tables) if tables.any?
            return if (used_tables - except).empty?
          end
        end
        DatabaseCleaner.clean_with(:truncation, except: except)
        nil # the middleware would send DatabaseCleaner's result to the browser
      end

      private

      # DatabaseCleaner can also be set up to clean other databases.
      def only_mysql?
        return false unless DatabaseCleaner.respond_to?(:cleaners)

        cleaners = DatabaseCleaner.cleaners.values.map { |cleaner| [cleaner.orm, cleaner.db] }
        cleaners == [%i[active_record default]] &&
          with_connection { |connection| %w[Mysql2 Trilogy].include?(connection.adapter_name) }
      end

      # The next id moves as soon as a request inserts a row, even before it commits.
      # MySQL 8 caches it for a day unless this setting is 0. MariaDB and MySQL 5.7
      # have neither the cache nor the setting.
      def used_tables
        with_connection do |connection|
          expiry = connection.select_rows("SHOW VARIABLES LIKE 'information_schema_stats_expiry'").dig(0, 1)
          connection.execute('SET SESSION information_schema_stats_expiry = 0') if expiry
          connection.select_values(<<~SQL)
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = DATABASE() AND auto_increment > 1
          SQL
        ensure
          connection.execute("SET SESSION information_schema_stats_expiry = #{expiry}") if expiry
        end
      end

      def tables_without_ids
        with_connection do |connection|
          connection.tables - connection.select_values(<<~SQL)
            SELECT table_name FROM information_schema.columns
            WHERE table_schema = DATABASE() AND extra LIKE '%auto_increment%'
          SQL
        end
      end

      def with_connection
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.uncached { yield connection }
        end
      end
    end
  end
end
