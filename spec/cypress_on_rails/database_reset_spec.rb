require 'cypress-on-rails'
require_relative 'database_reset/fakes'

RSpec.describe CypressOnRails::DatabaseReset do
  let(:connection) do
    DatabaseResetFakes::Connection.new(adapter_name: 'Mysql2', stats_expiry: '86400', with_rows: ['schema_migrations'],
                                       with_used_ids: [], uncommitted: [], statements: [])
  end
  let(:main) { DatabaseResetFakes::Registered.new(:active_record, :default) }
  let(:cleaner) { DatabaseResetFakes::Cleaner.new(connection, [], [main]) }

  before do
    stub_const('DatabaseCleaner', cleaner.to_module)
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

    it 'keeps the tables in except' do
      connection.with_rows.push('posts', 'countries')

      CypressOnRails.reset_database(except: [:countries])

      expect(cleaner.calls).to eq([[:truncation, { only: ['posts'] }]])
    end

    it 'truncates a table a late request is still writing to' do
      connection.uncommitted << 'posts'

      CypressOnRails.reset_database

      expect(cleaner.calls).to eq([[:truncation, { only: ['posts'] }]])
    end

    it 'truncates everything when late requests keep writing' do
      connection.with_rows << 'posts'
      cleaner.after_clean = -> { connection.with_rows << 'posts' }

      CypressOnRails.reset_database(except: ['countries'])

      expect(cleaner.calls).to eq(([[:truncation, { only: ['posts'] }]] * 3) << [:truncation, { except: ['countries'] }])
    end

    it 'reads live id counters, then restores the setting' do
      CypressOnRails.reset_database

      expect(connection.statements.last(3)).to match([/expiry = 0/, /auto_increment/, /expiry = 86400/])
    end

    it 'leaves the setting alone where it does not exist, as on MariaDB' do
      connection.stats_expiry = nil

      CypressOnRails.reset_database

      expect(connection.statements.join).not_to include('SET SESSION')
    end

    it 'runs no query when DatabaseCleaner refuses the database' do
      cleaner.refusal = 'production'

      expect { CypressOnRails.reset_database }.to raise_error('production')
      expect(connection.statements).to be_empty
    end
  end

  {
    'on another database' => ->(connection, _) { connection.adapter_name = 'PostgreSQL' },
    'inside a transaction' => ->(connection, _) { connection.transaction_open = true },
    'when DatabaseCleaner cleans a second database' => lambda { |_, cleaner|
      cleaner.registered << DatabaseResetFakes::Registered.new(:active_record, :reports)
    },
    'when DatabaseCleaner cleans a different database' => ->(_, cleaner) { cleaner.registered[0].db = :reports }
  }.each do |situation, set_up|
    it "makes the plain DatabaseCleaner call #{situation}" do
      set_up.call(connection, cleaner)

      CypressOnRails.reset_database(except: ['countries'])

      expect(cleaner.calls).to eq([[:truncation, { except: ['countries'] }]])
      expect(connection.statements).to be_empty
    end
  end
end
