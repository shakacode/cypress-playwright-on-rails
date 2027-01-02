# Cypress and Playwright on Rails

![Build Status](https://github.com/shakacode/cypress-on-rails/actions/workflows/ruby.yml/badge.svg)
[![cypress-on-rails](https://img.shields.io/endpoint?url=https://dashboard.cypress.io/badge/simple/2b6cjr/master&style=plastic&logo=cypress)](https://dashboard.cypress.io/projects/2b6cjr/runs)
[![Gem Version](https://badge.fury.io/rb/cypress-on-rails.svg)](https://badge.fury.io/rb/cypress-on-rails)

> **E2E on Rails documentation:** https://e2eonrails.com
>
> E2E on Rails is the public brand for this project. The 1.x gem is still
> installed as `cypress-on-rails`; the staged `e2e_on_rails` gem flip comes
> later.

[Migrating from cypress-rails](docs/migration/from-cypress-rails.md)

----

This project is sponsored by the software consulting firm [ShakaCode](https://www.shakacode.com), creator of the [React on Rails Gem](https://github.com/shakacode/react_on_rails). 

### ShakaCode Support

[ShakaCode](https://www.shakacode.com) focuses on helping Ruby on Rails teams use React and Webpack better. We can upgrade your project and improve your development and customer experiences, allowing you to focus on building new features or fixing bugs instead. 

For an overview of working with us, see our [Client Engagement Model](https://www.shakacode.com/blog/client-engagement-model/) article and [how we bill for time](https://www.shakacode.com/blog/shortcut-jira-trello-github-toggl-time-and-task-tracking/).

We also specialize in helping development teams lower infrastructure and CI costs. Check out our project [Control Plane Flow](https://github.com/shakacode/control-plane-flow/), which can allow you to get the ease of Heroku with the power of Kubernetes and big cost savings.

If you think ShakaCode can help your project, [click here](https://meetings.hubspot.com/justingordon/30-minute-consultation) to book a call with [Justin Gordon](mailto:justin@shakacode.com), the creator of React on Rails and Shakapacker.

Here's a testimonial of how ShakaCode can help from [Florian Gößler](https://github.com/FGoessler) of [Blinkist](https://www.blinkist.com/), January 2, 2023:
> Hey Justin 👋
>
> I just wanted to let you know that we today shipped the webpacker to shakapacker upgrades and it all seems to be running smoothly! Thanks again for all your support and your teams work! 😍
>
> On top of your work, it was now also very easy for me to upgrade Tailwind and include our external node_module based web component library which we were using for our other (more modern) apps already. That work is going to be shipped later this week though as we are polishing the last bits of it. 😉
>
> Have a great 2023 and maybe we get to work together again later in the year! 🙌

Read the [full review here](https://clutch.co/profile/shakacode#reviews?sort_by=date_DESC#review-2118154).

---

Feel free to engage in discussions around this gem at our [Slack Channel](https://join.slack.com/t/reactrails/shared_invite/enQtNjY3NTczMjczNzYxLTlmYjdiZmY3MTVlMzU2YWE0OWM0MzNiZDI0MzdkZGFiZTFkYTFkOGVjODBmOWEyYWQ3MzA2NGE1YWJjNmVlMGE) or our [forum category for Cypress](https://forum.shakacode.com/c/cypress-on-rails/55).

Need help with cypress-on-rails? Contact [Justin Gordon](mailto:justin@shakacode.com).

----

# New to Cypress?
Consider first learning the basics of Cypress before attempting to integrate with Ruby on Rails.

* [Good start Here](https://docs.cypress.io/examples/tutorials.html#Best-Practices)

# Totally new to Playwright?
Consider first learning the basics of Playwright before attempting to integrate with Ruby on Rails.

* [Good start Here](https://playwright.dev/docs/writing-tests)

## Quick Start

```bash
# 1. Add to Gemfile
gem 'cypress-on-rails', '~> 1.0'

# 2. Install and generate
bundle install
bin/rails g cypress_on_rails:install

# 3. Run tests (new rake tasks!)
bin/rails cypress:open    # Open Cypress UI
bin/rails cypress:run     # Run headless
```

For Playwright:
```bash
bin/rails g cypress_on_rails:install --framework playwright
bin/rails playwright:open  # Open Playwright UI
bin/rails playwright:run   # Run headless
```

## Overview

Gem for using [cypress.io](http://github.com/cypress-io/) or [playwright.dev](https://playwright.dev/) in Rails and Ruby Rack applications to control state as mentioned in [Cypress Best Practices](https://docs.cypress.io/guides/references/best-practices.html#Organizing-Tests-Logging-In-Controlling-State). 

It allows you to run code in the context of the application when executing Cypress or Playwright tests.
Do things like:
* use database_cleaner before each test
* seed the database with default data for each test
* use factory_bot to set up data
* create scenario files used for specific tests

Has examples of setting up state with:
* factory_bot
* rails test fixtures
* scenarios
* custom commands

## Documentation

### 📚 Essential Guides
* **[E2E on Rails Docs](https://e2eonrails.com)** - Canonical docs and landing page
* **[Best Practices Guide](docs/BEST_PRACTICES.md)** - Recommended patterns and practices
* **[Troubleshooting Guide](docs/TROUBLESHOOTING.md)** - Solutions to common issues
* **[Environments and Code Reloading](docs/ENVIRONMENTS.md)** - Run against the test environment and still pick up code changes
* **[Playwright Guide](docs/PLAYWRIGHT_GUIDE.md)** - Complete Playwright documentation
* **[VCR Integration Guide](docs/VCR_GUIDE.md)** - HTTP recording and mocking
* **[DX Improvements](docs/DX_IMPROVEMENTS.md)** - Recent improvements based on user feedback

### 🎥 Resources
* [Video of getting started with this gem](https://grant-ps.blog/2018/08/10/getting-started-with-cypress-io-and-ruby-on-rails/)
* [Article: Introduction to Cypress on Rails](https://www.shakacode.com/blog/introduction-to-cypress-on-rails/)

## Installation

Add this to your `Gemfile`:

```ruby
group :test, :development do
  gem 'cypress-on-rails', '~> 1.0'
end
```

Starting with 1.21.0 the gem is also published as `e2e_on_rails`, the future 2.0 name (see [ADR-0001](docs/adr/0001-reserve-e2e_on_rails-rename-at-2.0.md)).

Generate the boilerplate code using:

```shell
# by default installs only cypress
bin/rails g cypress_on_rails:install

# if you have/want a different cypress folder (default is e2e)
bin/rails g cypress_on_rails:install --install_folder=spec/cypress

# to install playwright instead of cypress
bin/rails g cypress_on_rails:install --framework playwright

# if you target the Rails server with a path prefix to your URL
bin/rails g cypress_on_rails:install --api_prefix=/api

# if you want to install with npm instead
bin/rails g cypress_on_rails:install --install_with=npm

# if you already have cypress installed globally
bin/rails g cypress_on_rails:install --install_with=skip

# to update the generated files run
bin/rails g cypress_on_rails:install --install_with=skip
```

The generator creates the following structure in your application:

**For Cypress:**
```
e2e/
  cypress.config.js              # Cypress configuration
  e2e_helper.rb                  # Helper code for factory_bot, database_cleaner, etc.
  app_commands/                  # Your custom commands and scenarios
    clean.rb
    factory_bot.rb
    scenarios/
      basic.rb
  fixtures/
    vcr_cassettes/               # VCR recordings (if using VCR)
  cypress/
    support/
      index.js
      commands.js
      on-rails.js                # Cypress on Rails support code
    e2e/
      rails_examples/            # Example tests
```

**For Playwright:**
```
e2e/
  playwright.config.js           # Playwright configuration
  e2e_helper.rb                  # Helper code for factory_bot, database_cleaner, etc.
  app_commands/                  # Your custom commands and scenarios (shared with Cypress)
  fixtures/
    vcr_cassettes/               # VCR recordings (if using VCR)
  playwright/
    support/
      index.js
      on-rails.js                # Playwright on Rails support code
    e2e/
      rails_examples/            # Example tests
```

**Additional files:**
* `config/initializers/cypress_on_rails.rb` - Configuration for Cypress on Rails

**Important:** Note that `e2e_helper.rb` and `app_commands/` are at the root of the install folder (e.g., `e2e/`), NOT inside the framework subdirectory (e.g., `e2e/cypress/`). This allows both Cypress and Playwright to share the same commands and helpers when using both frameworks.

If you are not using `database_cleaner` look at `e2e/app_commands/clean.rb`.
If you are not using `factory_bot` look at `e2e/app_commands/factory_bot.rb`.

Now you can create scenarios and commands that are plain Ruby files that get loaded through middleware, the ruby sky is your limit.

### Update your database.yml

When writing and running tests on your local computer, it's recommended to start your server in development mode so that changes you
make are picked up without having to restart your local server. To run against the test environment and still pick up changes,
see [Environments and Code Reloading](docs/ENVIRONMENTS.md).

It's recommended you update your `database.yml` to check if the `CYPRESS` environment variable is set and switch it to the test database
otherwise, cypress will keep clearing your development database.

For example:
```yaml
development:
  <<: *default
  database: <%= ENV['CYPRESS'] ? 'my_db_test' : 'my_db_development' %>
test:
  <<: *default
  database: my_db_test
```

<a id="warning"></a>
## Security model

CypressOnRails mounts a rack middleware that runs the ruby files in your
`app_commands` folder, and the generated `eval.rb` command runs whatever ruby the
test runner sends it. Anything that can reach those endpoints can therefore execute
arbitrary code, truncate your database, and read whatever the Rails process can read.
Treat it like `web-console` or `better_errors`: a development tool that must never be
reachable from production or from an untrusted network.

The endpoints are `/__e2e__/command` (plus the deprecated `/__cypress__/command`), the
VCR `insert`/`eject` endpoints, and the state reset endpoints
(`/__cypress__/reset_state`, `/cypress_rails_reset_state`).

**Defaults.** The library default for `use_middleware` is now "everywhere except
`Rails.env.production?`". It is resolved lazily, when the middleware would be mounted,
so it does not depend on load order: an app that configures the gem by hand still gets
the right answer. The generated initializer keeps the explicit
`c.use_middleware = !Rails.env.production?` line. An explicit value always wins, so
setting `c.use_middleware = true` in production re-enables remote code execution — don't.

**The default only reads `Rails.env`, so plain rack apps must opt out themselves.**
Without Rails there is nothing for the default to inspect — `RACK_ENV=production` is
**not** consulted, and the default resolves to enabled. The railtie is also the only
thing that applies `use_middleware?`, so mounting `CypressOnRails::Middleware` yourself
in `config.ru` bypasses the check even when it is set to `false`. Outside Rails, set
`c.use_middleware` explicitly and mount conditionally, as the
[rack example](#usage-with-other-rack-applications) does.

**Parallel workers sharing one database.** The state reset endpoints truncate every
table. When several test workers (Playwright `workers`, parallel CI shards) run against one
server and one database, a reset from one worker deletes the rows of the tests running
beside it. Leave them unmounted and use cleanup scoped to each test's records instead:

```ruby
CypressOnRails.configure do |c|
  c.use_state_reset_middleware = false
end
```

The generated `appResetState()` (Playwright) and `cy.appResetState()` (Cypress) helpers then
get a 404, so remove those calls.

This setting does not isolate concurrent tests. The command middleware stays enabled,
so `app('clean')` / `cy.app('clean')` still runs the generated `clean.rb`, which uses
DatabaseCleaner's truncation strategy. Replace that cleanup with deletion scoped to the
test or worker's own records, or give each worker a separate database. Keeping the
generated truncating cleanup on a shared database can still delete other workers' data.

**Still be careful outside production.** Binding your server to `0.0.0.0`, running the
gem on a shared review app, or serving a permissive CORS policy makes these endpoints
reachable by other machines on your network, or by any web page your browser visits.

### Requiring a token

Set a shared secret and every command, VCR and state reset request must carry it:

```ruby
CypressOnRails.configure do |c|
  # defaults to ENV['CYPRESS_ON_RAILS_TOKEN'], and is disabled when that is not set
  c.middleware_token = ENV['CYPRESS_ON_RAILS_TOKEN']
end
```

Requests without a matching `X-Cypress-On-Rails-Token` header are answered with
`403 {"message":"invalid or missing token"}`; the comparison is constant time. A blank
value counts as unset and leaves the check disabled — worth knowing if your CI expands a
missing secret to an empty string. The generated `on-rails.js` helpers send the header
for you when the value is present:

```shell
# the same value for the rails server and for the test runner
export CYPRESS_ON_RAILS_TOKEN=$(openssl rand -hex 16)
```

* Cypress: the generated helpers read `Cypress.env('CYPRESS_ON_RAILS_TOKEN')` and fall
  back to `Cypress.env('ON_RAILS_TOKEN')`, so all three of these work:
  * `cypress.env.json` containing `{ "CYPRESS_ON_RAILS_TOKEN": "..." }`
  * the plain `export CYPRESS_ON_RAILS_TOKEN=...` shown above — Cypress strips the
    `CYPRESS_` prefix from OS environment variables, so the helpers see it as
    `ON_RAILS_TOKEN`, which is why that fallback exists
  * `export CYPRESS_CYPRESS_ON_RAILS_TOKEN=...`, which strips down to
    `CYPRESS_ON_RAILS_TOKEN`
* Playwright reads `process.env.CYPRESS_ON_RAILS_TOKEN`. Playwright does no prefix
  stripping, so that single spelling is all it needs.

The generated helpers cover every gem endpoint, including `cy.appResetState()` /
`appResetState()` for the state reset endpoint. If you call a gem endpoint yourself with
a raw `cy.request`, `fetch` or `curl`, you have to send the `X-Cypress-On-Rails-Token`
header yourself once a token is configured, or the request is rejected with a 403.

The optional `use_cassette` VCR middleware wraps ordinary application requests instead
of exposing an endpoint of its own, so it is not affected by the token.

### Custom authentication

[`before_request`](#authenticate-cypressonrails) is the general purpose hook for
anything the token cannot express: warden, an IP allowlist, request signing, metrics.

**`before_request` guards the command endpoint only.** It is invoked by
`CypressOnRails::Middleware`, which serves `/__e2e__/command` and the deprecated
`/__cypress__/command`. The state reset endpoints (`/__cypress__/reset_state`,
`/cypress_rails_reset_state`) and the VCR `insert`/`eject` endpoints are served by
separate middlewares that never call it. `middleware_token` is checked by all of them.

So a `before_request` hook is not a substitute for `middleware_token` on a shared
development or review server: an unauthenticated request can still reset your database
or swap VCR cassettes even though the hook rejects commands. Set `middleware_token` as
well, or leave `use_middleware` / `use_vcr_middleware` off, wherever the server is
reachable by anything other than your own machine.

## Usage

Getting started on your local environment

### Using Rake Tasks (Recommended)

The easiest way to run tests is using the provided rake tasks, which automatically manage the Rails server:

```shell
# For Cypress
bin/rails cypress:open  # Opens Cypress test runner UI
bin/rails cypress:run   # Runs Cypress tests in headless mode

# For Playwright
bin/rails playwright:open  # Opens Playwright test runner UI
bin/rails playwright:run   # Runs Playwright tests in headless mode
```

These tasks will:
- Start the Rails test server automatically
- Execute your tests
- Stop the server when done

### Manual Server Management

You can also manage the server manually:

```shell
# start rails
CYPRESS=1 bin/rails server -p 5017

# in separate window start cypress
yarn cypress open --project ./e2e
# or for npm
npx cypress open --project ./e2e
# or for playwright
yarn playwright test --ui
# or using npm
npx playwright test --ui
```

How to run cypress on CI

```shell
# setup rails and start server in background
# ...

yarn run cypress run --project ./e2e
# or for npm
npx cypress run --project ./e2e
```

### Example of using factory bot

You can run your [factory_bot](https://github.com/thoughtbot/factory_bot) directly as well

then in Cypress
```js
// spec/cypress/e2e/simple.cy.js
describe('My First Test', () => {
  it('visit root', () => {
    // This calls to the backend to prepare the application state
    cy.appFactories([
      ['create_list', 'post', 10],
      ['create', 'post', {title: 'Hello World'} ],
      ['create', 'post', 'with_comments', {title: 'Factory_bot Traits here'} ] // use traits
    ])

    // Visit the application under test
    cy.visit('/')

    cy.contains('Hello World')

    // Accessing result
    cy.appFactories([['create', 'invoice', { paid: false }]]).then((records) => {
     cy.visit(`/invoices/${records[0].id}`);
    });
  })
})
```

then in Playwright
```js
const { test, expect, request } = require('@playwright/test');

test.describe('My First Test', () => {
    test('visit root', async ({ page }) => {
        // This calls to the backend to prepare the application state
        await appFactories([
            ['create_list', 'post', 10],
            ['create', 'post', { title: 'Hello World' }],
            ['create', 'post', 'with_comments', { title: 'Factory_bot Traits here' }]
        ]);

        // Visit the application under test
        await page.goto('/');
        
        await expect(page).toHaveText('Hello World');

        // Accessing result
        const records = await appFactories([['create', 'invoice', { paid: false }]]);
        await page.goto(`/invoices/${records[0].id}`);
    });
});
```

You can check the [association docs](docs/factory_bot_associations.md) on more ways to setup association with the correct data.

In some cases, using static Cypress fixtures may not provide sufficient flexibility when mocking HTTP response bodies. It's possible to use `FactoryBot.build` to generate Ruby hashes that can then be used as mock JSON responses:
```ruby
FactoryBot.define do
  factory :some_web_response, class: Hash do
    initialize_with { attributes.deep_stringify_keys }

    id { 123 }
    name { 'Mr Blobby' }
    occupation { 'Evil pink clown' }
  end
end

FactoryBot.build(:some_web_response => { 'id' => 123, 'name' => 'Mr Blobby', 'occupation' => 'Evil pink clown' })
```

This can then be combined with Cypress mocks:
```js
describe('My First Test', () => {
  it('visit root', () => {
    // This calls to the backend to generate the mocked response
    cy.appFactories([
      ['build', 'some_web_response', { name: 'Baby Blobby' }]
    ]).then(([responseBody]) => {
      cy.intercept('http://some-external-url.com/endpoint', {
        body: responseBody
      });

      // Visit the application under test
      cy.visit('/')
    })

    cy.contains('Hello World')
  })
})
```

### Example of loading Rails test fixtures
```ruby
# spec/e2e/app_commands/activerecord_fixtures.rb
require "active_record/fixtures"

fixtures_dir = ActiveRecord::Tasks::DatabaseTasks.fixtures_path
fixture_files = Dir["#{fixtures_dir}/**/*.yml"].map { |f| f[(fixtures_dir.size + 1)..-5] }

logger.debug "loading fixtures: { dir: #{fixtures_dir}, files: #{fixture_files} }"
ActiveRecord::FixtureSet.reset_cache
ActiveRecord::FixtureSet.create_fixtures(fixtures_dir, fixture_files)
```

```js
// spec/cypress/e2e/simple.cy.js
describe('My First Test', () => {
  it('visit root', () => {
    // This calls to the backend to prepare the application state
    cy.appFixtures()

    // Visit the application under test
    cy.visit('/')

    cy.contains('Hello World')
  })
})
```

### Example of using scenarios

Scenarios are named `before` blocks that you can reference in your test.

You define a scenario in the `spec/e2e/app_commands/scenarios` directory:
```ruby
# spec/cypress/app_commands/scenarios/basic.rb
Profile.create name: "Cypress Hill"

# or if you have factory_bot enabled in your cypress_helper
CypressOnRails::SmartFactoryWrapper.create(:profile, name: "Cypress Hill")
```

Then reference the scenario in your test:
```js
// spec/cypress/e2e/scenario_example.cy.js
describe('My First Test', () => {
  it('visit root', () => {
    // This calls to the backend to prepare the application state
    cy.appScenario('basic')

    cy.visit('/profiles')

    cy.contains('Cypress Hill')
  })
})
```

### Example of using app commands

Create a Ruby file in the `spec/e2e/app_commands` directory:
```ruby
# spec/e2e/app_commands/load_seed.rb
load "#{Rails.root}/db/seeds.rb"
```

Then reference the command in your test with `cy.app('load_seed')`:
```js
// spec/cypress/e2e/simple.cy.js
describe('My First Test', () => {
  beforeEach(() => { cy.app('load_seed') })

  it('visit root', () => {
    cy.visit('/')

    cy.contains("Seeds")
  })
})
```

A command file can read two local variables: `command_options`, the options the test sent, and
`request`, the `Rack::Request` that sent them (`nil` with a custom command executor).

For apps that use Devise, `cy.forceLogin({ email: 'someuser@mail.com' })` (Cypress) and `forceLogin`
(Playwright) sign a user in; see [Signing in a user](docs/authentication.md).

### Checking sent emails

`cy.appEmails()` (Cypress) and `appEmails()` (Playwright) return the mail the app sent, so a test
can check it and follow its links without a mail server. See [Checking sent emails](docs/emails.md).

### Finding slow test setup

Set `CYPRESS_ON_RAILS_PROFILE=1` to time database resets, factories, scenarios and command responses in Rails,
then run `RAILS_ENV=test bin/rails cypress:profile_report`. See [Profiling slow test setup](docs/profiling.md).

### Example of using scenario with Playwright

Scenarios are named `before` blocks that you can reference in your test.

You define a scenario in the `spec/e2e/app_commands/scenarios` directory:
```ruby
# spec/e2e/app_commands/scenarios/basic.rb
Profile.create name: "Cypress Hill"

# or if you have factory_bot enabled in your cypress_helper
CypressOnRails::SmartFactoryWrapper.create(:profile, name: "Cypress Hill")
```

Then reference the scenario in your test:
```js
// spec/playwright/e2e/scenario_example.spec.js
import { test, expect } from "@playwright/test";
import { app, appScenario } from '../../support/on-rails';

test.describe("Rails using scenarios examples", () => {
  test.beforeEach(async ({ page }) => {
    await app('clean');
  });

  test("setup basic scenario", async ({ page }) => {
    await appScenario('basic');
    await page.goto("/");
  });
});
```

## Experimental Features (matching npm package)

Please test and give feedback.

Add the npm package:

```
yarn add cypress-on-rails --dev
```

### for VCR

This only works when you start the Rails server with a single worker and single thread
It can be used in two modes:
- with separate insert/eject calls (more general, recommended way)
- with use_cassette wrapper (supports only GraphQL integration)

#### basic setup

Add your VCR configuration to your `config/cypress_on_rails.rb`

```ruby
c.vcr_options = {
  hook_into: :webmock,
  default_cassette_options: { record: :once },
  cassette_library_dir: File.expand_path("#{__dir__}/../../e2e/fixtures/vcr_cassettes")
}
```

Add to your `cypress/support/index.js`:

```js
import 'cypress-on-rails/support/index'
```

Add to your `cypress/app_commands/clean.rb`:

```ruby
VCR.eject_cassette # make sure we no cassettes inserted before the next test starts
VCR.turn_off!
WebMock.disable! if defined?(WebMock)
```

#### insert/eject setup

Add to your `config/cypress_on_rails.rb`:

```ruby
  c.use_vcr_middleware = !Rails.env.production? && ENV['CYPRESS'].present?
  # c.use_vcr_use_cassette_middleware = !Rails.env.production? && ENV['CYPRESS'].present?
```

#### insert/eject usage

You have `vcr_insert_cassette` and `vcr_eject_cassette` available. https://www.rubydoc.info/github/vcr/vcr/VCR:insert_cassette


```js
describe('My First Test', () => {
  beforeEach(() => { cy.app('load_seed') })

  it('visit root', () => {
    cy.app('clean') // have a look at e2e/app_commands/clean.rb

    cy.vcr_insert_cassette('cats', { record: "new_episodes" })
    cy.visit('/using_vcr/index')

    cy.get('a').contains('Cats').click()
    cy.contains('Wikipedia has a recording of a cat meowing, because why not?')

    cy.vcr_eject_cassette()

    cy.vcr_insert_cassette('cats')
    cy.visit('/using_vcr/record_cats')
    cy.contains('Wikipedia has a recording of a cat meowing, because why not?')
  })
})
```

#### use_cassette setup

Add to your `config/cypress_on_rails.rb`:

```ruby
  # c.use_vcr_middleware = !Rails.env.production? && ENV['CYPRESS'].present?
  c.use_vcr_use_cassette_middleware = !Rails.env.production? && ENV['CYPRESS'].present?
```

Adjust record mode in `config/cypress_on_rails.rb` if needed:

```ruby
c.vcr_options = {
  hook_into: :webmock,
  default_cassette_options: { record: :once },
} 
```

Add to your `cypress/support/command.js`:

```js
  // Add proxy-like mock to add operation name into query string
  Cypress.Commands.add('mockGraphQL', () => {
    cy.on('window:before:load', (win) => {
      const originalFetch = win.fetch;
      const fetch = (path, options, ...rest) => {
        if (options && options.body) {
          try {
            const body = JSON.parse(options.body);
            if (body.operationName) {
              return originalFetch(`${path}?operation=${body.operationName}`, options, ...rest);
            }
          } catch (e) {
            return originalFetch(path, options, ...rest);
          }
        }
        return originalFetch(path, options, ...rest);
      };
      cy.stub(win, 'fetch', fetch);
    });
  });
```

Add to your `cypress/support/on-rails.js`, to `beforeEach`:

```js
  cy.mockGraphQL() // for GraphQL usage with use_cassette, see cypress/support/commands.rb
```

#### use_cassette usage

There is nothing special to be called during the Cypress scenario. Each request is wrapped with `VCR.use_cassette`.
Consider VCR configuration in `cypress_helper.rb` to ignore hosts.

All cassettes will be recorded and saved automatically, using the pattern `<vcs_cassettes_path>/graphql/<operation_name>`


## Server Hooks Configuration

When using the rake tasks (`cypress:open`, `cypress:run`, `playwright:open`, `playwright:run`), you can configure lifecycle hooks to customize test server behavior:

```ruby
CypressOnRails.configure do |c|
  # Run code before Rails server starts
  c.before_server_start = -> { 
    puts "Preparing test environment..."
  }
  
  # Run code after Rails server is ready
  c.after_server_start = -> {
    puts "Server is ready for testing!"
  }
  
  # Run code after the rake task's transaction begins (transactional mode only)
  c.after_transaction_start = -> {
    puts "Rake transaction started"
  }
  
  # Run code after application state is reset
  c.after_state_reset = -> {
    Rails.cache.clear
  }
  
  # Run code before Rails server stops
  c.before_server_stop = -> {
    puts "Cleaning up test environment..."
  }
  
  # Configure server settings
  c.server_host = 'localhost'  # or use ENV['CYPRESS_RAILS_HOST']
  c.server_port = 3001         # or use ENV['CYPRESS_RAILS_PORT']
  c.transactional_server = true  # Doesn't undo what your app writes; reset between tests for that
  c.server_shutdown_timeout = 10 # or use ENV['CYPRESS_RAILS_SHUTDOWN_TIMEOUT']
end
```

The Rails server runs in its own process, so `transactional_server` doesn't undo what your app writes.
Reset between tests instead, for example with `cy.appResetState()`. If you used cypress-rails, see
[what works differently](docs/migration/from-cypress-rails.md#what-works-differently).

### `server_shutdown_timeout`

Seconds to wait after sending `TERM` to the test server before escalating to
`KILL`. Defaults to `10`, and can also be set with the
`CYPRESS_RAILS_SHUTDOWN_TIMEOUT` environment variable. It must be a finite
number greater than zero; anything else raises an `ArgumentError` when you
configure it, rather than producing an unbounded wait at shutdown.

Raise it if your application needs longer to finish in-flight requests and
release resources on shutdown. Lower it to fail faster in CI. After `KILL` the
server is given a further fixed 5 second grace to be reaped, so a stop can
never take longer than `server_shutdown_timeout + 5` seconds.

## `before_request` configuration

You may perform any custom action before running a CypressOnRails command, such as authentication, or sending metrics.  Please set `before_request` as part of the CypressOnRails configuration.

You should get familiar with [Rack middlewares](https://www.rubyguides.com/2018/09/rack-middleware/).
If your function returns a `[status, header, body]` response, CypressOnRails will halt, and your command will not be executed. To execute the command, `before_request` should return `nil`.

### Authenticate CypressOnRails

For a plain shared secret, prefer the built-in
[`middleware_token`](#security-model): it uses a constant-time comparison, is sent
automatically by the generated helpers, and — unlike `before_request`, which only runs
for the command endpoint — it also guards the state reset and VCR insert/eject
endpoints. Use `before_request` when you need something the token cannot express:

```ruby
  CypressOnRails.configure do |c|
    # ...

    # Refer to https://www.rubydoc.info/gems/rack/Rack/Request for the `request` argument.
    c.before_request = lambda { |request|
      body = JSON.parse(request.body.string)
      if body['cypress_token'] != ENV.fetch('SWEEP_CYPRESS_SECRET_TOKEN')
        # You may also use warden for authentication:
        #   if !request.env['warden'].authenticate(:secret_key)
        return [401, {}, ['unauthorized']]
      end

    }
  end
```

### Send usage metrics

```ruby
  CypressOnRails.configure do |c|
    # ...

    # Refer to https://www.rubydoc.info/gems/rack/Rack/Request for the `request` argument.
    c.before_request = lambda { |request|
      statsd = Datadog::Statsd.new('localhost', 8125)

      statsd.increment('cypress_on_rails.requests')
    }
  end
```

## Usage with other rack applications

Add CypressOnRails to your config.ru

```ruby
# an example config.ru
require File.expand_path('my_app', File.dirname(__FILE__))

require 'cypress_on_rails/middleware'
CypressOnRails.configure do |c|
  c.cypress_folder = File.expand_path("#{__dir__}/test/cypress")
  # There is no Rails.env out here, so the production-safe default cannot decide
  # for you. The middleware runs arbitrary ruby: say when it is allowed.
  c.use_middleware = ENV['RACK_ENV'] != 'production'
end
# Mounting the middleware directly bypasses `use_middleware?`, so check it here.
use CypressOnRails::Middleware if CypressOnRails.configuration.use_middleware?

run MyApp
```

add the following file to Cypress

```js
// test/cypress/support/on-rails.js
// CypressOnRails: don't remove these commands
Cypress.Commands.add('appCommands', (body) => {
  cy.request({
    method: 'POST',
    url: '/__cypress__/command',
    body: JSON.stringify(body),
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
    },
    log: true,
    failOnStatusCode: true
  })
});

Cypress.Commands.add('app', (name, command_options) => {
  cy.appCommands({name: name, options: command_options})
});

Cypress.Commands.add('appScenario', (name) => {
  cy.app('scenarios/' + name)
});

Cypress.Commands.add('appFactories', (options) => {
  cy.app('factory_bot', options)
});
// CypressOnRails: end

// The next is optional
beforeEach(() => {
  cy.app('clean') // have a look at cypress/app_commands/clean.rb
});
```

add the following file to Playwright
```js
// test/playwright/support/on-rails.js
async function appCommands(body) {
    const context = await request.newContext();
    const response = await context.post('/__e2e__/command', {
        data: body,
        headers: {
            'Content-Type': 'application/json'
        }
    });

    if (response.status() !== 201) {
        const responseBody = await response.text();
        throw new Error(`Expected status 201 but got ${response.status()} - ${responseBody}`);
    }

    return response.json();
}

async function app(name, commandOptions = {}) {
    const body = await appCommands({ name, options: commandOptions });
    return body[0];
}

async function appScenario(name, options = {}) {
    const body = { name: `scenarios/${name}`, options };
    const result = await appCommands(body);
    return result[0];
}

async function appFactories(options) {
    return app('factory_bot', options);
}

async function clean() {
    await app('clean');
}
```

## API Prefix

If your Rails server is exposed under a proxy, typically https://my-local.dev/api, you can use the `api_prefix` option.
In `config/initializers/cypress_on_rails.rb`, add this line:
```ruby
  CypressOnRails.configure do |c|
    # ...
    c.api_prefix = '/api'
  end
```

## Troubleshooting

Start by running the diagnostic task in the test environment to check your setup in one command:

```shell
RAILS_ENV=test bin/rails cypress_on_rails:doctor

# Machine-readable JSON output (exits non-zero if any check fails)
RAILS_ENV=test DOCTOR_JSON=1 bin/rails cypress_on_rails:doctor
# or
RAILS_ENV=test bin/rails cypress_on_rails:doctor -- --json
```

It checks the initializer, mounted middleware (including production safety), `install_folder` layout (including pre-1.20.0 migration hints), VCR middleware consistency, server bootability and readiness, Cypress/Playwright binary versions, and `transactional_server` with multi-threaded Puma. Outside production, the task sets `CYPRESS=1` during boot to match the managed test server (manually started servers must pass `RAILS_ENV=test CYPRESS=1 bin/rails server` if your initializer checks `ENV['CYPRESS']`). See the [Troubleshooting Guide](docs/TROUBLESHOOTING.md) for detailed fixes.

## Contributing

1. Fork it ( https://github.com/shakacode/cypress-on-rails/fork )
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Supporters

<a href="https://jb.gg/OpenSource" style="margin-right: 20px;">
  <img src="https://resources.jetbrains.com/storage/products/company/brand/logos/jetbrains.png" alt="JetBrains" height="120px">
</a>
<a href="https://scoutapp.com">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://user-images.githubusercontent.com/4244251/184881147-0d077438-3978-40da-ace9-4f650d2efe2e.png">
    <source media="(prefers-color-scheme: light)" srcset="https://user-images.githubusercontent.com/4244251/184881152-9f2d8fba-88ac-4ba6-873b-22387f8711c5.png">
    <img alt="ScoutAPM" src="https://user-images.githubusercontent.com/4244251/184881152-9f2d8fba-88ac-4ba6-873b-22387f8711c5.png" height="120px">
  </picture>
</a>
<a href="https://shakacode.controlplane.com">
  <picture>
    <img alt="Control Plane" src="https://github.com/shakacode/.github/assets/20628911/90babd87-62c4-4de3-baa4-3d78ef4bec25" height="120px">
  </picture>
</a>
<br />
<a href="https://www.browserstack.com">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://user-images.githubusercontent.com/4244251/184881122-407dcc29-df78-4b20-a9ad-f597b56f6cdb.png">
    <source media="(prefers-color-scheme: light)" srcset="https://user-images.githubusercontent.com/4244251/184881129-e1edf4b7-3ae1-4ea8-9e6d-3595cf01609e.png">
    <img alt="BrowserStack" src="https://user-images.githubusercontent.com/4244251/184881129-e1edf4b7-3ae1-4ea8-9e6d-3595cf01609e.png" height="55px">
  </picture>
</a>
<a href="https://www.honeybadger.io">
  <img src="https://user-images.githubusercontent.com/4244251/184881133-79ee9c3c-8165-4852-958e-31687b9536f4.png" alt="Honeybadger" height="55px">
</a>

<br />
<br />

The following companies support our open source projects, and ShakaCode uses their products!
