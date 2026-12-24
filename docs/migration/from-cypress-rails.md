# Migrating from cypress-rails

This guide moves a working [cypress-rails](https://github.com/testdouble/cypress-rails) suite to `cypress-on-rails`. Your Cypress folder, config and spec files stay as they are, including calls to `cy.request('/cypress_rails_reset_state')`.

Switch if you want to run Ruby from your tests, for example to create factory_bot records, or to add [Playwright](../playwright.md). If you only need Rails 7.2 or 8.0 support, cypress-rails 0.9.2 has that too.

**Before you start:** a reset now empties your test database. cypress-rails rolls back to the data you loaded before the run, such as fixtures or seeds. Here you reload that data after each reset, as step 4 shows.

## Steps

### 1. Swap the gem

Copy any hooks out of your cypress-rails initializer, then delete that file. In your Gemfile, replace `cypress-rails` with:

```ruby
gem 'cypress-on-rails', '~> 1.21'
```

Then run `bundle install`. Version 2.0 will rename the gem to `e2e_on_rails`, and the old name will keep working.

### 2. Generate the new initializer

```sh
bin/rails g cypress_on_rails:install --install_with=skip --install_folder=tmp/cypress_on_rails
```

This creates `config/initializers/cypress_on_rails.rb` and keeps the Cypress version you already have. It also puts a sample Cypress project in `tmp/cypress_on_rails/`. Delete that folder. If you want to [run Ruby from your tests](#run-ruby-from-your-tests), move the files listed there first.

### 3. Point it at your suite

In the new initializer, set:

```ruby
c.install_folder = Rails.root.to_s
c.use_middleware = Rails.env.test?
c.transactional_server = false
```

- `install_folder` is the folder that contains your Cypress config. The task runs `yarn cypress` if Yarn is installed, or `npx cypress` if not, so check that it works from the Rails root.
- `use_middleware` keeps the reset endpoint out of development, where one request would empty your database. Keep the test server on `localhost` too, because anyone who can reach it can reset it.
- `transactional_server` is off because its transaction [doesn't cover the Rails server](#resets).

### 4. Move your hooks

The hook names are the same, but you assign a lambda instead of passing a block:

```ruby
# cypress-rails
CypressRails.hooks.after_state_reset do
  Rails.application.load_seed
end

# cypress-on-rails
c.after_state_reset = -> { Rails.application.load_seed }
```

Each hook holds one lambda, so combine the code if you registered a hook more than once. `after_state_reset` runs in the Rails server and the other hooks run in the rake task, so they can't share variables.

With the settings above, the hooks run at the same points as before, except `after_transaction_start`, which doesn't run.

Move code that loads data into `after_state_reset`, because the first reset deletes anything loaded earlier. For example, to reload fixtures:

```ruby
c.after_state_reset = lambda do
  require 'active_record/fixtures'
  ActiveRecord::FixtureSet.reset_cache # otherwise Rails skips fixtures it has already loaded
  ActiveRecord::FixtureSet.create_fixtures(Rails.root.join('test/fixtures').to_s, %w[users posts])
end
```

### 5. Start each run clean

cypress-rails undoes everything when a run ends. Here, what the last test wrote is still there for the next run. If your suite doesn't already reset before its first test, add this to your Cypress support file. It runs before each spec file's own setup:

```js
before(() => {
  cy.request('/cypress_rails_reset_state')
})
```

### 6. Run your tests

```sh
RAILS_ENV=test bin/rails db:prepare
RAILS_ENV=test bundle exec rake cypress:run
```

Use `cypress:open` instead of `cypress:run` for the Cypress app.

If the task times out waiting for the server, your home page may be returning an error. Set `c.server_readiness_path` to a page that loads.

## What works differently

### Resets

A reset empties the tables in your app's main database, with `DatabaseCleaner` if you have it. It then clears the Rails cache and runs `after_state_reset`. If your app uses other databases, clear them in that hook.

cypress-rails runs your app in the same process as its transaction, so it can roll back what your app writes. This gem starts Rails as a separate process, so `transactional_server` can't undo those writes. Reset between tests instead.

If you run tests in parallel, give each worker its own database and Rails cache. Otherwise one worker's reset clears another's data.

### Settings

| cypress-rails | cypress-on-rails |
| --- | --- |
| `CYPRESS_RAILS_HOST` | Works. The default is now `localhost` instead of `127.0.0.1`. |
| `CYPRESS_RAILS_PORT` | Works. |
| `CYPRESS_RAILS_DIR` | Run rake from the Rails root. |
| `CYPRESS_RAILS_CYPRESS_DIR` | Set `c.install_folder`. |
| `CYPRESS_RAILS_TRANSACTIONAL_SERVER` | Set `c.transactional_server`. |
| `CYPRESS_RAILS_SERVER_THREADS` | Set threads in `config/puma.rb`. |
| `CYPRESS_RAILS_CYPRESS_OPTS` | No equivalent. Use your Cypress config where you can. |
| `CYPRESS_RAILS_BASE_PATH` | No equivalent. |

To pass options such as `--spec`, start the server and Cypress yourself, in two terminals. Point `--project` at the folder that contains your Cypress config. Resets still work, but only the `after_state_reset` hook runs.

```sh
CYPRESS=1 RAILS_ENV=test bin/rails server -b localhost -p 5017
npx cypress run --project . --config baseUrl=http://localhost:5017 --spec cypress/e2e/posts.cy.js
```

## Run Ruby from your tests

To use [`cy.appFactories`](../factory-bot.md), [`cy.appScenario`](../scenarios.md) and other [app commands](../app-commands.md):

1. From `tmp/cypress_on_rails/`, move `app_commands/` and `e2e_helper.rb` to the folder you set as `install_folder`.
2. Move `cypress/support/on-rails.js` from there to your own `cypress/support/`.
3. Add `import './on-rails'` to your Cypress support file.

These commands can run any Ruby code. To require a token, see the [security model](https://github.com/shakacode/cypress-playwright-on-rails#security-model). Once a token is set, use `cy.appResetState()` to reset, because a plain `cy.request` gets a 403.
