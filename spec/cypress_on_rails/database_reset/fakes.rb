module DatabaseResetFakes
  # Compares with a version string, as the Active Record class does.
  Version = Struct.new(:parts) do
    include Comparable

    def <=>(other) = parts <=> other.split('.').map(&:to_i)
  end

  # Answers the queries MySQL would, and remembers what it was asked.
  Connection = Struct.new(:adapter_name, :mariadb, :with_rows, :with_used_ids, :uncommitted, :statements,
                          :transaction_open) do
    alias_method :mariadb?, :mariadb
    alias_method :transaction_open?, :transaction_open

    def tables = %w[posts users countries schema_migrations]
    def database_version = Version.new([8, 0, 36])
    def uncached = yield

    def transaction(isolation:)
      self.isolation = isolation
      yield
    ensure
      self.isolation = nil
    end

    def quote(value) = "'#{value}'"
    def quote_table_name(name) = "`#{name}`"
    def execute(sql) = statements << sql

    def select_value(sql)
      statements << sql
      86_400
    end

    def select_values(sql)
      statements << sql
      return with_used_ids if sql.include?('information_schema')

      visible = isolation == :read_uncommitted ? with_rows | uncommitted : with_rows
      visible.select { |table| sql.include?("`#{table}`") }
    end

    private

    attr_accessor :isolation
  end

  Registered = Struct.new(:orm, :db)

  # Stands in for DatabaseCleaner. `after_clean` is what a late request does meanwhile.
  Cleaner = Struct.new(:connection, :calls, :registered, :after_clean) do
    def cleaners = registered.to_h { |cleaner| [cleaner, cleaner] }

    def clean_with(*args)
      calls << args
      only = args.last[:only] if args.last.is_a?(Hash)
      [connection.with_rows, connection.with_used_ids, connection.uncommitted].each do |tables|
        tables.reject! { |table| only.nil? || only.include?(table) }
      end
      after_clean&.call
    end
  end

  # Has no `connection`, because Active Record can be set to refuse it.
  Base = Struct.new(:leased, :table_name_prefix, :table_name_suffix) do
    def connection_pool = self
    def with_connection = yield(leased)
    def schema_migrations_table_name = 'schema_migrations'
    def internal_metadata_table_name = 'ar_internal_metadata'
  end
end
