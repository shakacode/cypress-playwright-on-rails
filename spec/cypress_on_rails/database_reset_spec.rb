require 'cypress-on-rails'
require_relative 'database_reset/fakes'

RSpec.describe CypressOnRails::DatabaseReset do
  let(:connection) { DatabaseResetFakes::Connection.new('Mysql2', '86400', [], [], ['posts_tags']) }
  let(:main) { DatabaseResetFakes::Registered.new(:active_record, :default) }
  let(:cleaner) { DatabaseResetFakes::Cleaner.new(connection, [], [main]) }

  before do
    stub_const('DatabaseCleaner', cleaner.to_module)
    stub_const('ActiveRecord::Base', DatabaseResetFakes::Base.new(connection))
  end

  context 'with MySQL' do
    it 'truncates used tables, then the ones without ids' do
      connection.used << 'users'

      CypressOnRails.reset_database

      expect(cleaner.calls).to eq([[:truncation, { only: %w[users posts_tags], except: [] }]])
    end

    it 'keeps the tables in except' do
      connection.used.push('posts', 'countries')

      CypressOnRails.reset_database(except: [:countries])

      expect(cleaner.calls).to eq([[:truncation, { only: %w[posts countries posts_tags], except: ['countries'] }]])
    end

    it 'truncates nothing when no table was used' do
      connection.without_ids.clear

      CypressOnRails.reset_database

      expect(cleaner.calls).to be_empty
    end

    it 'leaves a name MySQL would read as another database to DatabaseCleaner' do
      connection.without_ids << 'other.links'

      CypressOnRails.reset_database

      expect(cleaner.calls).to eq([[:truncation, { except: [] }]])
    end

    it 'truncates everything when late requests keep writing' do
      cleaner.after_clean = -> { connection.used << 'posts' if connection.used.empty? }

      CypressOnRails.reset_database

      expect(cleaner.calls.size).to eq(4)
      expect(cleaner.calls.last).to eq([:truncation, { except: [] }])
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
    'when DatabaseCleaner cleans a second database' => lambda { |_, cleaner|
      cleaner.registered << DatabaseResetFakes::Registered.new(:active_record, :reports)
    },
    'when DatabaseCleaner cleans a different database' => ->(_, cleaner) { cleaner.registered[0].db = :reports }
  }.each do |situation, set_up|
    it "makes the plain DatabaseCleaner call #{situation}" do
      set_up.call(connection, cleaner)

      expect(CypressOnRails.reset_database(except: ['countries'])).to be_nil

      expect(cleaner.calls).to eq([[:truncation, { except: ['countries'] }]])
      expect(connection.statements).to be_empty
    end
  end
end
