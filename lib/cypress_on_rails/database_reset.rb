module CypressOnRails
  # Empties the database with DatabaseCleaner's truncation.
  #
  # MySQL truncates one table at a time and is slow even on empty ones, so there
  # this first finds the tables that were used and truncates only those. In every
  # other case it is the same as DatabaseCleaner.clean_with(:truncation).
  def self.reset_database(only: nil, except: [])
    DatabaseReset.call(only: only, except: except)
  end

  module DatabaseReset
    MYSQL_ADAPTERS = %w[Mysql2 Trilogy].freeze
    # A late request can write again while a table is being truncated.
    MAX_PASSES = 3

    class << self
      def call(only: nil, except: [])
        only &&= Array(only).map(&:to_s)
        except = Array(except).map(&:to_s)
        # DatabaseCleaner reads an empty `only` as "every table".
        return if only && only.empty?

        MAX_PASSES.times do
          used = find_used_tables(only, except)
          break if used.nil?
          return if used.empty?

          truncate(only: used)
        end
        truncate(only: only, except: except)
      end

      private

      # Returns nil when it can't tell, so everything has to be truncated.
      def find_used_tables(only, except)
        return unless main_database_only?

        ActiveRecord::Base.connection_pool.with_connection do |connection|
          used_tables(connection, only, except) if searchable?(connection)
        end
      end

      def truncate(options)
        options = options.reject { |_, tables| tables.nil? || tables.empty? }
        DatabaseCleaner.clean_with(:truncation, *[options].reject(&:empty?))
      end

      # DatabaseCleaner can also be set up to clean other databases.
      def main_database_only?
        return false unless defined?(ActiveRecord::Base) && DatabaseCleaner.respond_to?(:cleaners)

        DatabaseCleaner.cleaners.values.map { |cleaner| [cleaner.orm, cleaner.db] } == [%i[active_record default]]
      end

      # An open transaction may not see rows that other connections have added since.
      def searchable?(connection)
        MYSQL_ADAPTERS.include?(connection.adapter_name) && !connection.transaction_open?
      end

      # An empty table still counts as used when its next id is not 1.
      # Returns nil for a name like `other.posts`, which would be read as another database's table.
      def used_tables(connection, only, except)
        connection.uncached do
          tables = connection.tables - except - rails_tables
          tables &= only if only
          next [] if tables.empty?
          next if tables.any? { |table| table.include?('.') }

          tables & (tables_with_rows(connection, tables) | tables_with_used_ids(connection))
        end
      end

      def rails_tables
        base = ActiveRecord::Base
        names = [base.schema_migrations_table_name, base.internal_metadata_table_name]
        names | names.map { |name| "#{base.table_name_prefix}#{name}#{base.table_name_suffix}" }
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

      def tables_with_used_ids(connection)
        with_live_table_statistics(connection) do
          connection.select_values(<<~SQL)
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = DATABASE() AND auto_increment > 1
          SQL
        end
      end

      # MySQL 8 caches auto_increment for a day by default. MariaDB and MySQL 5.7 do not.
      def with_live_table_statistics(connection)
        return yield if connection.mariadb? || connection.database_version < '8.0'

        expiry = connection.select_value('SELECT @@SESSION.information_schema_stats_expiry').to_i
        begin
          connection.execute('SET SESSION information_schema_stats_expiry = 0')
          yield
        ensure
          connection.execute("SET SESSION information_schema_stats_expiry = #{expiry}")
        end
      end
    end
  end
end
