# Migrating from cypress-rails

Keep your root `cypress.config.js`, `cypress/` and specs. With the default
token settings, `cy.request('/cypress_rails_reset_state')` still works.
**A reset now clears tables, including data loaded before the suite.**

[cypress-rails 0.9.2](https://github.com/testdouble/cypress-rails/blob/v0.9.2/CHANGELOG.md)
supports Rails 7.2 and 8.0. [Our CI](https://github.com/shakacode/cypress-playwright-on-rails/actions/workflows/ruby.yml)
also tests both. You might switch to `cypress-on-rails` 1.21 to call Ruby
from Cypress or share setup with [Playwright](../playwright.md).

## What a reset does

Both gems accept the default GET and return 200 after cleanup. The body
changes from `Reset` to `State reset completed`. POST works too.

- cypress-rails rolls back and restarts its transaction, or leaves cleanup
  to your hook if transactions are off.
- cypress-on-rails runs `DatabaseCleaner.clean_with(:truncation)` if loaded.
  Otherwise it deletes rows from the current Active Record connection's
  tables except `schema_migrations` and `ar_internal_metadata`.
  It clears the Rails cache, then calls `after_state_reset`.

**Use a separate test database and cache per worker.** Keep resetting between
tests. With `c.transactional_server = true` (default), the rake process opens
one Active Record transaction and rolls it back at shutdown. Rails runs in
another process. Its writes survive rollback even with one Puma thread.
Setting `c.transactional_server = false` disables the rake transaction only.

## Convert your suite

### 1. Swap gems

Save your hook bodies and remove the old `CypressRails.hooks` initializer
before Rails boots. In your Gemfile's development and test groups, replace
`gem 'cypress-rails'` with `gem 'cypress-on-rails', '~> 1.21'`.
Run `bundle install` from the Rails root.

### 2. Generate the initializer

Skip package installation to keep your Cypress version.

```sh
bin/rails g cypress_on_rails:install --install_with=skip
```

Keep `config/initializers/cypress_on_rails.rb`. The generator creates a second
project in `e2e/`, with its own `cypress.config.js` and `cypress/`. Keep your
original project. Set the new `e2e/` files aside for [optional helpers](#security-and-optional-helpers)
or discard them if you only need resets.

### 3. Set the project root and move hooks

In the generated `CypressOnRails.configure do |c|` block, replace these settings.

```ruby
c.install_folder = Rails.root.to_s
c.use_middleware = Rails.env.test?
```

The task passes `install_folder` as `--project`, the directory containing
your Cypress config. Use `Rails.env.test?` because the generated
`!Rails.env.production?` also exposes the reset endpoint in development,
where one request can empty your database. Leave `use_state_reset_middleware`
enabled (default).

**Do not write to the database in `after_transaction_start`.** The server
cannot see rake's uncommitted rows. On SQLite, the transaction can block
writes and resets. Move database setup to `after_state_reset`.

The first reset deletes fixtures loaded in `before_server_start`. To reload
`test/fixtures/posts.yml` on every reset, add this inside the same block.

```ruby
load_fixtures = lambda do
  require 'active_record/fixtures'
  ActiveRecord::FixtureSet.reset_cache
  ActiveRecord::FixtureSet.create_fixtures(Rails.root.join('test/fixtures').to_s, %w[posts])
end
c.after_state_reset = load_fixtures
```

Without `reset_cache`, Rails can skip the second load. If the first spec
needs fixtures before any reset, also set `c.before_server_start = load_fixtures`.

Replace `CypressRails.hooks.name do ... end` with `c.name = -> { ... }`.
Combine callbacks for each name in order. A second assignment replaces the first.

| Hook | cypress-rails 0.9.2 | cypress-on-rails |
| --- | --- | --- |
| `before_server_start` | Before transaction and server | In rake before spawning Rails |
| `after_server_start` | After boot, inside any transaction | In rake after readiness, before the transaction |
| `after_transaction_start` | Before boot and after each transactional reset | Once in rake after readiness, only with Active Record and transactions enabled |
| `after_state_reset` | After any transaction restart | In Rails after cleanup, before responding |
| `before_server_stop` | At exit after rollback | In rake before rollback and shutdown |

If you're coming from 0.8.0, map `after_reset_requested` to `after_state_reset`.

### 4. Run the suite

Keep your usual asset build. Set `RAILS_ENV` explicitly so rake and Rails
both use the test database.

```sh
RAILS_ENV=test bin/rails db:prepare
RAILS_ENV=test bundle exec rake cypress:run
```

Use `RAILS_ENV=test bundle exec rake cypress:open` for the UI. Skip
`cypress:init` here. It only ensures the project directory exists.

The tasks use Yarn if installed, otherwise npx or `cypress` on PATH.
If GET `/` doesn't return 2xx or 3xx, set `c.server_readiness_path` to a
route that does.

## Settings map

| cypress-rails setting | cypress-on-rails behavior |
| --- | --- |
| `CYPRESS_RAILS_HOST` | Sets `c.server_host` for binding and the browser URL. Default changes from `127.0.0.1` to `localhost`. |
| `CYPRESS_RAILS_PORT` | Sets `c.server_port`. Both pick a free port if unset. |
| `CYPRESS_RAILS_DIR` | Ignored. Run rake from the Rails root. |
| `CYPRESS_RAILS_CYPRESS_DIR` | Ignored. Set `c.install_folder` to the Cypress project root. |
| `CYPRESS_RAILS_BASE_PATH` | Ignored. The task passes `--config baseUrl=http://host:port` without a path. |
| `CYPRESS_RAILS_TRANSACTIONAL_SERVER` | Ignored. Set `c.transactional_server` explicitly. See [reset behavior](#what-a-reset-does). |
| `CYPRESS_RAILS_CYPRESS_OPTS` | Ignored. Move options into Cypress config where possible, e.g. `defaultBrowser: 'chrome'` on Cypress 14. |
| `CYPRESS_RAILS_SERVER_THREADS` | Ignored. Configure threads in `config/puma.rb`. |

For a base path or CLI flags like `--spec`, run Cypress directly against a
separately started test server. This bypasses the rake lifecycle hooks.

The tasks also read `CYPRESS_RAILS_READINESS_PATH` (default `/`),
`CYPRESS_RAILS_READINESS_TIMEOUT` (5 seconds per HTTP check) and
`CYPRESS_RAILS_SHUTDOWN_TIMEOUT` (10 seconds from TERM to KILL).

## Security and optional helpers

Keep Rails on loopback. The command middleware can execute Ruby.
With a nonempty `CYPRESS_ON_RAILS_TOKEN`, a bare reset returns 403.
Send the matching `X-Cypress-On-Rails-Token` header or use the generated
`cy.appResetState()` helper. See the [security model](https://github.com/shakacode/cypress-playwright-on-rails#security-model).

For [app commands](../app-commands.md), move the generated `app_commands/`
and `e2e_helper.rb` to `install_folder`. Copy `e2e/cypress/support/on-rails.js`
into `cypress/support/` and add `import './on-rails'` to your support file.
This adds [`cy.appFactories`](../factory-bot.md), `cy.appEval` and
[`cy.appScenario`](../scenarios.md). [VCR middleware](../VCR_GUIDE.md) is optional.
