module DatabaseResetFakes
  # Compares with a version string, as the Active Record class does.
  Version = Struct.new(:parts) do
    include Comparable

    def <=>(other) = parts <=> other.split('.').map(&:to_i)
  end

  # Answers the queries MySQL would, and remembers what it was asked.
  Connection = Struct.new(:adapter_name, :mariadb, :with_rows, :with_used_ids, :uncommitted, :statements) do
    alias_method :mariadb?, :mariadb

    def tables = %w[posts users countries schema_migrations]
    def database_version = Version.new([8, 0, 36])
    def uncached = yield
    def transaction_open? = false

    def transaction(isolation:)
      self.isolation = isolation
      yield
    ensure
      self.isolation = nil
    end

    def quote(value) = "'#{value}'"
    def quote_table_name(name) = "`#{name}`"
    def execute(sql) = statements << sql

    def select_values(sql)
      statements << sql
      return with_used_ids if sql.include?('information_schema')

      visible = isolation == :read_uncommitted ? with_rows | uncommitted : with_rows
      visible.select { |table| sql.include?("`#{table}`") }
    end

    private

    attr_accessor :isolation
  end

  # The cleaner for the main database. `after_clean` stands in for a late request.
  Cleaner = Struct.new(:connection, :calls, :after_clean) do
    def clean_with(strategy, options)
      calls << [strategy, options]
      [connection.with_rows, connection.with_used_ids, connection.uncommitted].each do |tables|
        tables.reject! { |table| Array(options[:only]).include?(table) }
      end
      after_clean&.call
    end
  end

  # Has no top-level clean_with, because that would clean every registered database.
  def self.database_cleaner(cleaner)
    Module.new do
      const_set(:Safeguard, Class.new { def run = nil })
      define_singleton_method(:[]) { |orm| { active_record: cleaner }.fetch(orm) }
    end
  end

  Base = Struct.new(:connection) do
    def schema_migrations_table_name = 'schema_migrations'
    def internal_metadata_table_name = 'ar_internal_metadata'
  end
end
