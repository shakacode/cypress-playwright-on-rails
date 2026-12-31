module DatabaseResetFakes
  # Answers the queries MySQL would, and remembers what it was asked.
  Connection = Struct.new(:adapter_name, :transaction_open, :stats_expiry, :with_rows, :with_used_ids, :uncommitted,
                          :statements, keyword_init: true) do
    alias_method :transaction_open?, :transaction_open

    def tables = %w[posts users countries schema_migrations]
    def uncached = yield
    def quote(value) = "'#{value}'"
    def quote_table_name(name) = "`#{name}`"
    def execute(sql) = statements << sql

    def transaction(isolation:)
      @isolation = isolation
      yield
    ensure
      @isolation = nil
    end

    def select_rows(sql)
      statements << sql
      stats_expiry ? [['information_schema_stats_expiry', stats_expiry]] : []
    end

    def select_values(sql)
      statements << sql
      return with_used_ids if sql.include?('information_schema')

      visible = @isolation == :read_uncommitted ? with_rows | uncommitted : with_rows
      visible.select { |table| sql.include?("`#{table}`") }
    end
  end

  Registered = Struct.new(:orm, :db)

  # Stands in for DatabaseCleaner. `after_clean` is what a late request does meanwhile.
  Cleaner = Struct.new(:connection, :calls, :registered, :after_clean, :refusal) do
    def cleaners = registered.to_h { |cleaner| [cleaner, cleaner] }

    def clean_with(strategy, options)
      calls << [strategy, options]
      [connection.with_rows, connection.with_used_ids, connection.uncommitted].each do |tables|
        tables.reject! { |table| options.fetch(:only, [table]).include?(table) }
      end
      after_clean&.call
    end

    def to_module
      cleaner = self
      Module.new do
        const_set(:Safeguard, Class.new { define_method(:run) { raise cleaner.refusal if cleaner.refusal } })
        const_set(:ActiveRecord, Module.new)
        self::ActiveRecord.const_set(:Base, Class.new { def self.migration_table_name = 'schema_migrations' })
        define_singleton_method(:cleaners) { cleaner.cleaners }
        define_singleton_method(:clean_with) { |*args| cleaner.clean_with(*args) }
      end
    end
  end

  # Has no `connection`, because Active Record can be set to refuse it.
  Base = Struct.new(:leased) do
    def connection_pool = self
    def with_connection = yield(leased)
    def internal_metadata_table_name = 'ar_internal_metadata'
  end
end
