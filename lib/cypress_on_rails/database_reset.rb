module CypressOnRails
  # Truncates every table except the given ones.
  #
  # MySQL truncates one table at a time and is slow even on empty ones, so there
  # this truncates only the tables that were used. In every other case it is the
  # same as DatabaseCleaner.clean_with(:truncation).
  def self.reset_database(except: [])
    DatabaseReset.call(Array(except).map(&:to_s))
  end

  module DatabaseReset
    class << self
      def call(except)
        # Look again after truncating, because a late request can write meanwhile.
        3.times do
          used = used_tables(except)
          break if used.nil?
          return if used.empty?

          DatabaseCleaner.clean_with(:truncation, only: used)
        end
        DatabaseCleaner.clean_with(:truncation, except: except)
      end

      private

      # Returns nil when every table has to be truncated.
      def used_tables(except)
        return unless main_database_only?

        DatabaseCleaner::Safeguard.new.run
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          next unless %w[Mysql2 Trilogy].include?(connection.adapter_name)
          # An open transaction may not see rows added since it started.
          next if connection.transaction_open?

          connection.uncached { find_used_tables(connection, except) }
        end
      end

      def main_database_only?
        DatabaseCleaner.respond_to?(:cleaners) &&
          DatabaseCleaner.cleaners.values.map { |cleaner| [cleaner.orm, cleaner.db] } == [%i[active_record default]]
      end

      def find_used_tables(connection, except)
        # The same two tables that DatabaseCleaner always keeps.
        tables = connection.tables - except -
                 [DatabaseCleaner::ActiveRecord::Base.migration_table_name,
                  ActiveRecord::Base.internal_metadata_table_name]
        return [] if tables.empty?
        # MySQL would read `other.posts` as a table in another database.
        return if tables.any? { |table| table.include?('.') }

        # An empty table still counts as used when its next id is not 1.
        tables & (tables_with_rows(connection, tables) | tables_with_used_ids(connection))
      end

      # Reading uncommitted rows finds tables a late request is still writing to.
      # Truncating them then waits for it.
      def tables_with_rows(connection, tables)
        queries = tables.map do |table|
          "SELECT #{connection.quote(table)} FROM DUAL " \
            "WHERE EXISTS (SELECT 1 FROM #{connection.quote_table_name(table)})"
        end
        connection.transaction(isolation: :read_uncommitted) do
          connection.select_values(queries.join(' UNION ALL '))
        end
      end

      # MySQL 8 caches auto_increment for a day unless this setting is 0.
      # MariaDB and MySQL 5.7 have neither the cache nor the setting.
      def tables_with_used_ids(connection)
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
  end
end
