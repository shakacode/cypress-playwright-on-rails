# Environments and Code Reloading

Your Cypress or Playwright tests drive a real Rails server. You choose which Rails
environment that server runs in:

| | Test environment | Development environment |
| --- | --- | --- |
| Settings | Same as your RSpec or Minitest suite | Your development settings |
| Database | Test database | Development database, unless you switch it |
| Picks up code changes without a restart | Only with the setting below | Yes |
| Used by default by | `bin/rails cypress:open` and the other rake tasks | `CYPRESS=1 bin/rails server` |

## Run against the test environment with reloading

Use this when your tests need test-only settings, such as API keys, storage
buckets, or emulators, and you still want your edits to show up while the tests
are open.

1. Turn on reloading for end-to-end runs only, in `config/environments/test.rb`:

   ```ruby
   # Rails 7.1 and later: replace config.enable_reloading = false with
   config.enable_reloading = ENV["CYPRESS"].present?

   # Rails 7.0 and earlier: add at the end of the configure block
   if ENV["CYPRESS"].present?
     config.cache_classes = false
     config.action_view.cache_template_loading = false
   end
   ```

   The rake tasks set `CYPRESS=1` on the server they start, so your RSpec and
   Minitest runs keep their current settings. Don't export `CYPRESS=1` in your
   shell, or they will reload too.

2. Start the tests in the test environment:

   ```shell
   RAILS_ENV=test bin/rails cypress:open
   ```

   The same works for `cypress:run`, `playwright:open`, and `playwright:run`.
   Without `RAILS_ENV=test`, the server still runs in test, but the rake task
   itself loads development, so server hooks such as `before_server_start` run
   against the development database.

   If you start the server yourself, run `RAILS_ENV=test CYPRESS=1 bin/rails server -p 5017`.

Ruby code and views now reload when you save them. If a bundler builds your
JavaScript or CSS, such as jsbundling, cssbundling, or Shakapacker, keep its
watch process running so the server serves fresh builds.

## Run against the development environment

Development reloads code with no extra setup. Point it at your test database
while tests run, because resetting test state deletes every row:

```yaml
development:
  <<: *default
  database: <%= ENV['CYPRESS'] ? 'my_db_test' : 'my_db_development' %>
```

Then start the server with `CYPRESS=1 bin/rails server -p 5017`. The trade-off
is that your tests run with development settings, which can differ from your test
suite's.

## Notes

- Your end-to-end tests now share the test database with RSpec or Minitest.
  Don't run both at once, because each state reset deletes the rows the other
  suite is using. Resets happen before each test, so rows remain after a run;
  if your suite expects an empty database, run `bin/rails db:test:prepare` first.
- For gems that only your end-to-end tests need, you can add a separate
  environment: copy `test.rb` to `config/environments/e2e.rb`, add an `e2e`
  entry to `database.yml`, and run `RAILS_ENV=e2e bin/rails cypress:run`.
