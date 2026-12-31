module CypressOnRails
  # Empties the main database with DatabaseCleaner's truncation.
  #
  # MySQL truncates one table at a time, and each one is slow even when it is
  # empty. So on MySQL this first asks, in two queries, which tables were used
  # and truncates only those. Other databases get DatabaseCleaner's own behavior.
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

        DatabaseCleaner::Safeguard.new.run
        return truncate({ only: only, except: except }.compact) unless mysql?

        MAX_PASSES.times do
          used = connection.uncached { used_tables((only || connection.tables) - except - rails_tables) }
          break if used.empty?

          truncate(only: used)
        end
      end

      private

      # Top-level DatabaseCleaner.clean_with would also clean any other
      # databases the app registered.
      def truncate(options)
        DatabaseCleaner[:active_record].clean_with(:truncation, options)
      end

      def connection
        ActiveRecord::Base.connection
      end

      def mysql?
        defined?(ActiveRecord::Base) && MYSQL_ADAPTERS.include?(connection.adapter_name)
      end

      def rails_tables
        [ActiveRecord::Base.schema_migrations_table_name, ActiveRecord::Base.internal_metadata_table_name]
      end

      # An empty table still counts as used when its next id is not 1.
      def used_tables(tables)
        tables &= connection.tables
        return [] if tables.empty?

        tables & (tables_with_rows(tables) | tables_with_used_ids)
      end

      def tables_with_rows(tables)
        queries = tables.map do |table|
          "SELECT #{connection.quote(table)} FROM DUAL " \
            "WHERE EXISTS (SELECT 1 FROM #{connection.quote_table_name(table)})"
        end
        read_uncommitted { connection.select_values(queries.join(' UNION ALL ')) }
      end

      # Sees rows a late request is still writing. Truncating then waits for it.
      def read_uncommitted(&block)
        return yield if connection.transaction_open?

        connection.transaction(isolation: :read_uncommitted, &block)
      end

      def tables_with_used_ids
        read_live_table_statistics
        connection.select_values(
          'SELECT table_name FROM information_schema.tables ' \
          'WHERE table_schema = DATABASE() AND auto_increment > 1'
        )
      end

      # MySQL 8 caches these statistics for a day by default, which would hide
      # ids used since then. MariaDB and older MySQL versions have no such cache.
      def read_live_table_statistics
        return if connection.mariadb? || connection.database_version < '8.0'

        connection.execute('SET SESSION information_schema_stats_expiry = 0')
      end
    end
  end
end
