require 'cypress-on-rails'
require_relative 'database_reset/fakes'

RSpec.describe CypressOnRails::DatabaseReset do
  let(:connection) { DatabaseResetFakes::Connection.new('Mysql2', false, ['schema_migrations'], [], [], []) }
  let(:cleaner) { DatabaseResetFakes::Cleaner.new(connection, []) }

  before do
    stub_const('DatabaseCleaner', DatabaseResetFakes.database_cleaner(cleaner))
    stub_const('ActiveRecord::Base', DatabaseResetFakes::Base.new(connection))
  end

  context 'with MySQL' do
    it 'truncates tables that have rows or used ids, and leaves the rest alone' do
      connection.with_rows << 'posts'
      connection.with_used_ids << 'users'

      CypressOnRails.reset_database

      expect(cleaner.calls).to eq([[:truncation, { only: %w[posts users] }]])
    end

    it 'does nothing when no table was used' do
      CypressOnRails.reset_database

      expect(cleaner.calls).to be_empty
    end

    it 'ignores used tables outside only, and names that do not exist' do
      connection.with_rows.push('posts', 'users')

      CypressOnRails.reset_database(only: %w[posts missing])

      expect(cleaner.calls).to eq([[:truncation, { only: ['posts'] }]])
      expect(connection.statements.join).not_to include('missing')
    end

    it 'keeps the tables in except' do
      connection.with_rows.push('posts', 'countries')
      connection.with_used_ids << 'countries'

      CypressOnRails.reset_database(except: [:countries])

      expect(cleaner.calls).to eq([[:truncation, { only: ['posts'] }]])
    end

    it 'truncates a table a late request is still writing to' do
      connection.uncommitted << 'posts'

      CypressOnRails.reset_database

      expect(cleaner.calls).to eq([[:truncation, { only: ['posts'] }]])
    end

    it 'looks again after truncating, in case a late request wrote elsewhere meanwhile' do
      connection.with_rows << 'posts'
      cleaner.after_clean = -> { connection.with_rows << 'users' if cleaner.calls.one? }

      CypressOnRails.reset_database

      expect(cleaner.calls.map(&:last)).to eq([{ only: ['posts'] }, { only: ['users'] }])
    end

    it 'reads live id counters instead of the ones MySQL 8 caches' do
      CypressOnRails.reset_database

      setting = connection.statements.index('SET SESSION information_schema_stats_expiry = 0')
      expect(setting).to be < connection.statements.index { |sql| sql.include?('auto_increment') }
    end

    it 'does not send the MySQL 8 setting to MariaDB, which rejects it' do
      connection.mariadb = true

      CypressOnRails.reset_database

      expect(connection.statements.join).not_to include('information_schema_stats_expiry')
    end
  end

  context 'with another database' do
    it 'leaves finding the tables to DatabaseCleaner' do
      connection.adapter_name = 'PostgreSQL'

      CypressOnRails.reset_database(except: ['countries'])

      expect(cleaner.calls).to eq([[:truncation, { except: ['countries'] }]])
      expect(connection.statements).to be_empty
    end
  end

  %w[Mysql2 PostgreSQL].each do |adapter|
    it "resets nothing for an empty only list on #{adapter}, rather than everything" do
      connection.adapter_name = adapter
      connection.with_rows << 'posts'

      CypressOnRails.reset_database(only: [])

      expect(cleaner.calls).to be_empty
    end
  end
end
