# E2E on Rails — Agent User Guide

Operational guide for AI coding agents working inside a **host Rails application**
that uses **E2E on Rails** ("the Rails test bridge for Cypress and Playwright").

- **Docs site:** [https://e2eonrails.com](https://e2eonrails.com)
- **Machine-readable index:** [`llms.txt`](llms.txt) at the repository root (publishing to [https://e2eonrails.com/llms.txt](https://e2eonrails.com/llms.txt) per ADR-0002)
- **Gem name (1.x):** Install as `cypress-on-rails` (or the thin alias gem `e2e_on_rails` from v1.21.0; module namespace is `CypressOnRails` through 1.x and renames to `E2eOnRails` at 2.0).

---

## 1. Detect E2E on Rails in a Host App

Check these files before installing or writing a test:

1. **Gemfile / Gemfile.lock:** Look for `cypress-on-rails` (or `e2e_on_rails`, which depends on `cypress-on-rails`).
2. **Initializer:** Read `config/initializers/cypress_on_rails.rb` and note:
   - `c.install_folder` — where `e2e_helper.rb`, `app_commands/`, and runner configs live. The generator defaults to `e2e/`, unconfigured apps default to `spec/e2e`, and custom apps often use `test` or `spec/cypress`. **Always use the configured `install_folder`.** If no initializer exists yet, check existing scripts or CI workflows for a project-specific `--install_folder` before defaulting to `e2e`.
   - `c.api_prefix` — defaults to `""`. When non-empty (for example `"/api"`), the middleware listens at `<api_prefix>/__e2e__/command`. Because the generator copies `support/on-rails.js` with hardcoded `/__e2e__/command`, verify whether `support/on-rails.js` (or an upstream proxy) adds the same prefix.
   - `c.use_middleware` — defaults to `!Rails.env.production?` since v1.21.0.
   - `c.middleware_token` — added in v1.21.0; defaults to `ENV['CYPRESS_ON_RAILS_TOKEN']`. When set, requests must carry `X-Cypress-On-Rails-Token`. Earlier versions (`<= 1.20.1`) ignore this setting; upgrade to v1.21.0+ before exposing the server beyond localhost (otherwise keep it local-only or disable middleware).
   - `c.use_state_reset_middleware`, `c.use_vcr_middleware`, `c.use_vcr_use_cassette_middleware`.
3. **Runner and config files:**
   - **Playwright:** `<install_folder>/playwright.config.{js,ts,mjs,cjs}` (or a repo-root `playwright.config.*`), `<install_folder>/playwright/support/on-rails.js`, `<install_folder>/playwright/e2e/`, and `@playwright/test` in `package.json`.
   - **Cypress:** `<install_folder>/cypress.config.{js,ts,mjs,cjs}` (or a repo-root `cypress.config.*`), `<install_folder>/cypress/support/on-rails.js`, `<install_folder>/cypress/e2e/`, and `cypress` in `package.json`.
4. **Factory setup:** Inspect `<install_folder>/e2e_helper.rb` and `Gemfile`:
   - If `factory_bot_rails` is installed, `appFactories` calls `FactoryBot` using factory files configured in `e2e_helper.rb` (default: `spec/factories.rb` and `spec/factories/**/*.rb`).
   - If `factory_bot_rails` is absent, `e2e_helper.rb` falls back to `CypressOnRails::SimpleRailsFactory`, which maps `'post'` directly to `Post.create!(attributes)` (supports `create` and `create_list` without factory definitions). The first command logs `cannot load such file -- factory_bot_rails` (and `factory_girl_rails`); this fallback output is expected and harmless.
5. **Legacy layout check (pre-v1.20.0):** If `e2e_helper.rb` or `app_commands/` sits inside `<install_folder>/cypress/` or `<install_folder>/playwright/`, there is **no warning at Rails boot**. `CommandExecutor` only logs a deprecation warning when a command runs and falls back to the legacy `e2e_helper.rb`, and if `app_commands/` is also in the legacy subdirectory, `Middleware` returns a 404 before `CommandExecutor` ever runs. Place new files at `<install_folder>/` root.

---

## 2. Install and Generate (Post-v1.20 Layout)

Add the gem to `Gemfile`:

```ruby
group :test, :development do
  gem 'cypress-on-rails', '~> 1.0'
end
```

Install and run the generator:

```bash
bundle install

# Cypress (default)
bin/rails g cypress_on_rails:install

# Playwright
bin/rails g cypress_on_rails:install --framework playwright
```

### Generator Flags

| Flag | Default | Purpose |
| --- | --- | --- |
| `--framework` | `cypress` | `cypress` or `playwright`. |
| `--install_folder` | `e2e` | Root directory for `e2e_helper.rb`, `app_commands/`, and runner files. |
| `--install_with` | `yarn` | `yarn`, `npm`, or `skip`. Match the app's lockfile (`--install_with=npm` for `package-lock.json`), or use `--install_with=skip` when the JS packages are already installed. |
| `--api_prefix` | `""` | URL prefix mounted ahead of `/__e2e__/command` (for example `/api`). Unless a proxy adds the prefix, also prefix `commandPath` (Playwright) or `/__e2e__/command` (Cypress) in `<install_folder>/<framework>/support/on-rails.js`. |
| `--experimental` | `false` | Uncomments VCR middleware and `vcr_options` in the initializer. |

For Playwright, install the browser binaries required by the generated `playwright.config.js` (`chromium`, `firefox`, and `webkit`) if they are not already present:

```bash
npx playwright install
```

If you only run single-browser checks with `--project=chromium` (or restrict `projects` in `playwright.config.js`), `npx playwright install chromium` is sufficient.

### Generated Directory Layout

`e2e_helper.rb` and `app_commands/` live at the **root** of `install_folder` so Cypress and Playwright share the same Rails commands:

```text
config/initializers/cypress_on_rails.rb
<install_folder>/
├── playwright.config.js          # (or cypress.config.js)
├── e2e_helper.rb                 # loads DatabaseCleaner, FactoryBot/SimpleRailsFactory
├── app_commands/                 # Ruby files executed via /__e2e__/command
│   ├── clean.rb                  # resets DB + reloads factories + resets VCR
│   ├── factory_bot.rb            # dispatches appFactories to SmartFactoryWrapper
│   ├── eval.rb                   # runs Kernel.eval(command_options)
│   ├── activerecord_fixtures.rb
│   ├── log_in.rb                 # Devise forceLogin backend
│   ├── emails.rb                 # ActionMailer::Base.deliveries reader/clearer
│   ├── log_fail.rb
│   └── scenarios/
│       └── basic.rb
└── playwright/                   # (or cypress/)
    ├── support/
    │   ├── index.js
    │   └── on-rails.js           # JS bridge helpers
    └── e2e/
        └── rails_examples/       # starter example specs
```

**Relative import path in Playwright specs:**
- A spec directly in `<install_folder>/playwright/e2e/my_feature.spec.js` imports from `'../support/on-rails'`.
- A spec in a nested directory `<install_folder>/playwright/e2e/rails_examples/my_feature.spec.js` imports from `'../../support/on-rails'`.

---

## 3. Seed State from Browser Tests

Both frameworks talk to the same Rails middleware (`POST /__e2e__/command`) through generated helpers in `support/on-rails.js`:

| Capability | Playwright (`support/on-rails.js`) | Cypress (`cy.*`) |
| --- | --- | --- |
| Clean DB / reset | `await app('clean')` or `await appResetState()` | `cy.app('clean')` or `cy.appResetState()` |
| Factories | `await appFactories([...])` | `cy.appFactories([...])` |
| Named scenario | `await appScenario('name', opts)` | `cy.appScenario('name', opts)` |
| Arbitrary Ruby | `await appEval('...')` | `cy.appEval('...')` |
| Custom command | `await app('cmd_name', opts)` | `cy.app('cmd_name', opts)` |
| Devise login (v1.22.0+) | `await forceLogin(page, { email })` | `cy.forceLogin({ email })` |
| Sent mail (v1.22.0+) | `await appEmails()` / `await appEmails({ clear: true })` | `cy.appEmails()` / `cy.appEmails({ clear: true })` |

Upgrading the gem does not modify files generated by an earlier install. Apps installed before v1.22.0 must copy the `log_in.rb` / `emails.rb` commands and JS helpers per [Authentication](https://e2eonrails.com/docs/authentication) and [Checking Sent Emails](https://e2eonrails.com/docs/emails).

Always reset state in `beforeEach`. Inspect `<install_folder>/app_commands/clean.rb` to confirm it cleans your app's tables (without `database_cleaner`, the generated template only calls `Post.delete_all`).

### Factories (`appFactories` / `cy.appFactories`)

Pass an array of tuples: `[method, factory_name, ...traits_or_count, attributes_hash]`.
Supported methods are `create`, `create_list`, `build`, and `build_list` (`SimpleRailsFactory` supports `create` and `create_list`). With `FactoryBot`, `appFactories` resolves to an array with one serialized record (or array of records for `create_list`) per tuple. Without `FactoryBot`, `SimpleRailsFactory.create` returns the created record, while `SimpleRailsFactory.create_list` returns the integer count (for example `[2]`), not the created records — use `create` tuples or `appEval` if you need created record IDs under `SimpleRailsFactory`.

**Playwright example** (`<install_folder>/playwright/e2e/posts.spec.js`):

```js
import { test, expect } from '@playwright/test';
import { app, appFactories } from '../support/on-rails';

test.describe('Posts', () => {
  test.beforeEach(async () => {
    await app('clean');
  });

  test('renders a factory-seeded post', async ({ page }) => {
    const [post] = await appFactories([
      ['create', 'post', { title: 'Seeded Post' }],
    ]);

    await page.goto('/');
    await expect(page.getByText(post.title)).toBeVisible();
  });
});
```

**Cypress example** (`<install_folder>/cypress/e2e/posts.cy.js`):

```js
describe('Posts', () => {
  beforeEach(() => {
    cy.app('clean');
  });

  it('renders factory-seeded posts', () => {
    cy.appFactories([
      ['create_list', 'post', 2],
      ['create', 'post', { title: 'Seeded Post' }],
    ]);

    cy.visit('/');
    cy.contains('Seeded Post').should('be.visible');
  });
});
```

Batch multiple factory calls in one `appFactories([...])` array to avoid extra HTTP round trips.

### Named Scenarios (`app_commands/scenarios/*.rb`)

A scenario is a plain Ruby script (not a class) under `<install_folder>/app_commands/scenarios/`. Every command file can read `command_options` (the options sent from JS) and, since v1.22.0, `request` (the `Rack::Request`, when using the built-in executor).

```ruby
# <install_folder>/app_commands/scenarios/published_posts.rb
count = (command_options && command_options['count']) || 2
count.times.map do |i|
  Post.create!(title: "Published #{i + 1}", published: true)
end
```

```js
// Playwright
const posts = await appScenario('published_posts', { count: 3 });

// Cypress
cy.appScenario('published_posts', { count: 3 });
```

### Inline Ruby Evaluation (`appEval` / `cy.appEval`)

Pass a **Ruby code string** directly (not an object `{ code: ... }`). `app_commands/eval.rb` runs `Kernel.eval(command_options)` and returns the JSON-serialized result:

```js
// Playwright
const count = await appEval('Post.count');

// Cypress
cy.appEval('Post.count').then((count) => {
  expect(count).to.equal(1);
});
```

---

## 4. Run One Test Headlessly and Read Results

On a fresh checkout, prepare the test database first:

```bash
RAILS_ENV=test bin/rails db:prepare
```

### Full Suite with the Managed Rails Server

The Rake tasks start a Rails server with `CYPRESS=1`, pick a free port (or `CYPRESS_RAILS_PORT`), export `BASE_URL` for Playwright (or `--config baseUrl=...` for Cypress), run the full suite headlessly, and shut down the server cleanly:

```bash
RAILS_ENV=test bin/rails playwright:run
RAILS_ENV=test bin/rails cypress:run
```

Always set `RAILS_ENV=test` so the Rake task and lifecycle hooks (`before_server_start`, etc.) use the test database rather than development. When no `playwright.config.*` exists at the Rails root, `playwright:run` automatically passes `--config <install_folder>`. Note that the generated `playwright.config.js` defaults to `fullyParallel: true`, three browsers (`chromium`, `firefox`, `webkit`), and unlimited local workers — when specs share one database cleaned by `app('clean')`, set `workers: 1` (or run single-spec with `--workers=1 --project=chromium`) to prevent cross-test truncation races.

### Filtering to a Single Spec Headlessly

`bin/rails playwright:run` and `bin/rails cypress:run` run the entire suite and do not forward single-spec CLI filter flags. To run **one spec file** headlessly without colliding with an existing developer server (which could truncate the wrong database) or leaving an orphaned Rails process behind, run this snippet from the **Rails app root** as a script or inside a subshell `( ... )` so `trap ... EXIT` stops the server cleanly:

```bash
PORT=$(ruby -rsocket -e 's = TCPServer.new("127.0.0.1", 0); puts s.addr[1]; s.close')
PID_FILE="tmp/pids/e2e_${PORT}.pid"
RAILS_ENV=test CYPRESS=1 WEB_CONCURRENCY=0 \
  bin/rails server -p "$PORT" -b 127.0.0.1 -P "$PID_FILE" > log/e2e_server.log 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; rm -f "$PID_FILE"' EXIT

READY=0
for _ in $(seq 1 60); do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "Rails server exited before becoming ready:" >&2
    cat log/e2e_server.log >&2
    exit 1
  fi
  # Confirm our spawned Puma server reports listening on $PORT before probing HTTP
  # (adapt the grep pattern if your app uses a non-Puma server; replace / with /up if root returns 4xx).
  if grep -q "Listening on .*:$PORT" log/e2e_server.log 2>/dev/null \
     && curl -sf --connect-timeout 1 --max-time 2 "http://127.0.0.1:$PORT/" > /dev/null \
     && kill -0 "$SERVER_PID" 2>/dev/null; then
    READY=1
    break
  fi
  sleep 0.5
done
test "$READY" -eq 1 || { cat log/e2e_server.log >&2; exit 1; }

# Playwright (single file, Chromium, single worker, concise stdout):
BASE_URL="http://127.0.0.1:$PORT" npx playwright test \
  --config <install_folder>/playwright.config.js \
  <install_folder>/playwright/e2e/posts.spec.js \
  --project=chromium \
  --workers=1 \
  --reporter=list

# Or Cypress (single file, headless):
# npx cypress run \
#   --project <install_folder> \
#   --config "baseUrl=http://127.0.0.1:$PORT" \
#   --spec <install_folder>/cypress/e2e/posts.cy.js
```

If `node_modules` lives inside `<install_folder>` or its parent directory (where the generator installs packages for nested paths such as `--install_folder=spec/e2e`) rather than the Rails app root, keep the Rails server lines at the app root and run the runner command from the directory containing `node_modules` with paths adjusted relative to it (for example `(cd <install_folder> && BASE_URL="http://127.0.0.1:$PORT" npx playwright test --config playwright.config.js playwright/e2e/posts.spec.js --project=chromium --workers=1 --reporter=list)` or `(cd <install_folder> && npx cypress run --config "baseUrl=http://127.0.0.1:$PORT" --spec cypress/e2e/posts.cy.js)`). Starting `bin/rails server` directly also skips `CypressOnRails::Server` lifecycle hooks (`before_server_start`, `after_server_start`, etc.); invoke any setup those hooks perform explicitly if your suite relies on them.

For Playwright, pass `--grep "renders a factory-seeded post"` to run a single test case. Confirm `baseURL` in `<install_folder>/playwright.config.js` reads `process.env.BASE_URL` (the default generated config does), because `support/on-rails.js` imports `baseURL` from that config file.

### Exit Codes and Failure Artifacts

- **Exit codes:** `0` means all tests passed; non-zero (`1` for `bin/rails playwright:run`, `bin/rails cypress:run`, and `npx playwright test`; failed test count or `1` for `npx cypress run`) means failure or runner error.
- **Playwright outputs:**
  - Stdout (use `--reporter=list` or `--reporter=line` for clean terminal logs; note that passing `--reporter=list` replaces the config's HTML reporter, so `playwright-report/` is only written when using the HTML reporter).
  - The generated `playwright.config.js` sets `trace: 'on-first-retry'` with `retries: 0` locally (`2` in CI) and leaves screenshots and video off by default. To capture a trace on a local failure without retries, pass `--trace=retain-on-failure` (inspect under `test-results/` with `npx playwright show-trace <path>`).
- **Cypress outputs:**
  - Stdout summary table and assertion errors.
  - `<install_folder>/cypress/screenshots/`: PNG screenshots captured automatically on headless failure.
  - `<install_folder>/cypress/videos/`: MP4 videos when video recording is enabled.
- **Rails server logs:** Inspect `log/test.log` or `log/e2e_server.log` for full Ruby backtraces logged by `CypressOnRails::CommandExecutor`.

---

## 5. Interpret Middleware Errors

`lib/cypress_on_rails/middleware.rb` and `lib/cypress_on_rails/token_authentication.rb` return structured JSON responses:

| HTTP Status | JSON Body Shape | Meaning and Fix |
| --- | --- | --- |
| `201` | `[result, ...]` (or `{"message":"Cannot convert to json"}` on `NoMethodError`) | Command(s) succeeded. `app()` / `cy.app()` unwraps `body[0]`. |
| `500` | `{"message":"<error message>","class":"<RubyErrorClass>"}` | `StandardError` subclass raised inside the command file (for example `ActiveRecord::RecordInvalid`, `NameError`, `KeyError` for an unregistered factory). Read `message`, `class`, and `log/test.log` for the backtrace. |
| `500` | Non-JSON / Rails error page | `ScriptError` subclass (`SyntaxError`, `LoadError`) escapes `rescue => e` in `middleware.rb` without returning JSON, so Playwright reports a bare HTTP 500. Run `ruby -c <file>` on the command or scenario and inspect `log/test.log` / `log/e2e_server.log`. |
| `404` | `{"message":"could not find command file: <install_folder>/app_commands/<name>.rb"}` | Missing command file or mismatched `c.install_folder`. Verify the file exists at `<install_folder>/app_commands/<name>.rb`. |
| `404` | Standard Rails `RoutingError` / HTML 404 | Either the middleware is not mounted (`c.use_middleware`, `ENV['CYPRESS']` gating, `c.use_vcr_middleware`, `c.use_state_reset_middleware`, or `RAILS_ENV=production`), **or** `c.api_prefix` is set in the initializer without updating `commandPath` / `/__e2e__/command` in `support/on-rails.js`. |
| `403` | `{"message":"invalid or missing token"}` | Server expects `c.middleware_token` (`ENV['CYPRESS_ON_RAILS_TOKEN']`) in `X-Cypress-On-Rails-Token`. Export the same `CYPRESS_ON_RAILS_TOKEN` to both the Rails server and the test runner (or set it in `cypress.env.json`); apps installed before v1.21.0 must also update `support/on-rails.js` from the current template so it sends the header. |
| `401` / `403` | Custom response body | Halted by a custom `c.before_request` hook in `config/initializers/cypress_on_rails.rb`. |

In Playwright (v1.22.0+), `appCommands` surfaces the server error directly as:
`Error: cypress-on-rails command failed with HTTP <status>: <message>`.

---

## 6. Security Rails

The middleware executes arbitrary Ruby (`app_commands/` and `eval.rb`) and can truncate the database. Follow these guardrails unconditionally:

1. **Never enable middleware in production.** Keep `c.use_middleware = !Rails.env.production?` (also the Rails library default since v1.21.0), and keep `c.use_vcr_middleware` and `c.use_vcr_use_cassette_middleware` gated off in production as well (`railtie.rb` mounts VCR middleware independently of `use_middleware`). Never set any of them to `true` in production. In non-Rails Rack apps (`config.ru`), `RACK_ENV=production` is **not** checked automatically — guard both `c.use_middleware` and `use CypressOnRails::Middleware` explicitly.
2. **Use `middleware_token` (v1.21.0+) whenever the server can be reached beyond localhost.** Upgrade to `cypress-on-rails` v1.21.0 or later before relying on token protection (earlier versions ignore `CYPRESS_ON_RAILS_TOKEN`, and `c.before_request` guards only `/__e2e__/command` — never `/__cypress__/reset_state` or VCR — so keep older versions bound to localhost only or disable the middleware). Set `c.middleware_token = ENV['CYPRESS_ON_RAILS_TOKEN']` (default) and export the same random secret to the Rails server and test runner:
   ```bash
   export CYPRESS_ON_RAILS_TOKEN=$(openssl rand -hex 16)
   ```
   - Guards `/__e2e__/command`, `/__cypress__/command`, `/__cypress__/reset_state`, `/cypress_rails_reset_state`, and `/__e2e__/vcr/{insert,eject}` with constant-time comparison on `X-Cypress-On-Rails-Token`.
   - Generated Playwright helpers read `process.env.CYPRESS_ON_RAILS_TOKEN`.
   - Generated Cypress helpers read `Cypress.env('CYPRESS_ON_RAILS_TOKEN')` and fall back to `Cypress.env('ON_RAILS_TOKEN')` (Cypress strips the `CYPRESS_` prefix from OS env vars), so `cypress.env.json`, `export CYPRESS_ON_RAILS_TOKEN=...`, and `export CYPRESS_CYPRESS_ON_RAILS_TOKEN=...` all work.
   - Apps installed before v1.21.0 must also copy the token header code from the current `support/on-rails.js` template; upgrading the gem does not rewrite existing generated helpers.
   - A blank string (`""`) counts as unset and disables the check; `true` raises `ArgumentError`.
3. **Bind locally.** Use `127.0.0.1` or `localhost`, not `0.0.0.0`, for local and agent test runs.
4. **Protect development data.** Run tests with `RAILS_ENV=test` (or switch `database.yml` to the test database when `ENV['CYPRESS']` is set). See [Environments and Code Reloading](https://e2eonrails.com/docs/ENVIRONMENTS).
5. **Avoid shared-database races.** `app('clean')` and `appResetState()` truncate tables. Run with `--workers=1` on a single database, or set `c.use_state_reset_middleware = false` and isolate databases/cleanup per worker.

---

## Further Reading on e2eonrails.com

- [Getting Started](https://e2eonrails.com/docs/getting-started)
- [Playwright](https://e2eonrails.com/docs/playwright) · [Cypress](https://e2eonrails.com/docs/cypress)
- [FactoryBot](https://e2eonrails.com/docs/factory-bot) · [Scenarios](https://e2eonrails.com/docs/scenarios) · [App Commands](https://e2eonrails.com/docs/app-commands)
- [Authentication (`forceLogin`)](https://e2eonrails.com/docs/authentication) · [Sent Emails (`appEmails`)](https://e2eonrails.com/docs/emails)
- [Environments and Code Reloading](https://e2eonrails.com/docs/ENVIRONMENTS) · [VCR Guide](https://e2eonrails.com/docs/VCR_GUIDE)
- [Streamed and Multi-process Applications](https://e2eonrails.com/docs/STREAMING_AND_MULTI_PROCESS_APPS)
- [Profiling Slow Test Setup](https://e2eonrails.com/docs/profiling) · [Troubleshooting](https://e2eonrails.com/docs/TROUBLESHOOTING)
- [Migrating from cypress-rails](https://e2eonrails.com/docs/migration/from-cypress-rails)
