module DatabaseResetFakes
  # Answers the queries MySQL would, and remembers what it was asked.
  Connection = Struct.new(:adapter_name, :stats_expiry, :used, :statements, :without_ids) do
    def tables = %w[posts users countries] + without_ids
    def uncached = yield
    def execute(sql) = statements << sql

    def select_rows(sql)
      statements << sql
      stats_expiry ? [['information_schema_stats_expiry', stats_expiry]] : []
    end

    def select_values(sql)
      statements << sql
      sql.include?('auto_increment > 1') ? used.dup : tables - without_ids
    end
  end

  Registered = Struct.new(:orm, :db)

  # Stands in for DatabaseCleaner. `after_clean` is what a late request does meanwhile.
  Cleaner = Struct.new(:connection, :calls, :registered, :after_clean, :refusal) do
    def cleaners = registered.to_h { |cleaner| [cleaner, cleaner] }

    def clean_with(strategy, options)
      calls << [strategy, options]
      connection.used.select! { |table| options[:only] ? !options[:only].include?(table) : options[:except].include?(table) }
      after_clean&.call
      cleaners
    end

    def to_module
      cleaner = self
      Module.new do
        const_set(:Safeguard, Class.new { define_method(:run) { raise cleaner.refusal if cleaner.refusal } })
        define_singleton_method(:cleaners) { cleaner.cleaners }
        define_singleton_method(:clean_with) { |*args| cleaner.clean_with(*args) }
      end
    end
  end

  # Has no `connection`, because Active Record can be set to refuse it.
  Base = Struct.new(:leased) do
    def connection_pool = self
    def with_connection = yield(leased)
  end
end
