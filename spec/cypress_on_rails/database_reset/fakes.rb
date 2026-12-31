module DatabaseResetFakes
  # Answers the queries MySQL would, and remembers what it was asked.
  Connection = Struct.new(:adapter_name, :mariadb, :with_rows, :with_used_ids, :statements) do
    alias_method :mariadb?, :mariadb

    def tables = %w[posts users countries schema_migrations]
    def database_version = Gem::Version.new('8.0.36')
    def uncached = yield
    def quote(value) = "'#{value}'"
    def quote_table_name(name) = "`#{name}`"
    def execute(sql) = statements << sql

    def select_values(sql)
      statements << sql
      return with_used_ids if sql.include?('information_schema')

      with_rows.select { |table| sql.include?("`#{table}`") }
    end
  end

  Cleaner = Struct.new(:calls) do
    def clean_with(*args) = calls << args
  end

  Base = Struct.new(:connection)
end
