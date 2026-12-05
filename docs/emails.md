# Checking sent emails

Tests often need to check an email the app sent, such as a confirmation or password reset, and
open the link in it. The generated helpers read that mail straight from Rails, so the test needs no
mail server: `cy.appEmails` for Cypress and `appEmails` for Playwright.

## Set up Rails

The helpers read `ActionMailer::Base.deliveries`, which only fills when mail is delivered with
the `:test` method in the server the tests talk to:

```ruby
# config/environments/test.rb, or wherever the test server's environment is configured
config.action_mailer.delivery_method = :test
# Links in the mail need the test server's port. The gem's managed server picks a free port
# unless CYPRESS_RAILS_PORT sets one, so set it and use it here too.
config.action_mailer.default_url_options = { host: 'localhost', port: ENV.fetch('CYPRESS_RAILS_PORT', 5017) }
```

The mail must also be sent from that server's own process. `deliver_now` is. For `deliver_later`,
either run jobs inline (`config.active_job.queue_adapter = :inline`) or work off the queue from the
test before reading mail, for example with Delayed Job:

```js
cy.appEval('Delayed::Worker.new.work_off')
```

The list lives in one server process, so the test server must run as a single Puma process. The
[dedicated Puma config](./STREAMING_AND_MULTI_PROCESS_APPS.md#an-explicit-rails--renderer-recipe)
for tests does that without touching the one production uses.

## Cypress

```js
beforeEach(() => {
  cy.appEmails({ clear: true }) // start each test with an empty list
})

it('sends a confirmation email', () => {
  cy.get('[data-cy=signUp]').click()
  cy.contains('Check your email') // wait until the request that sends the mail has finished

  cy.appEmails().then((emails) => {
    const email = emails[emails.length - 1]
    expect(email.to).to.deep.equal(['someone@example.com'])
    expect(email.subject).to.equal('Confirm your account')
    const link = new DOMParser().parseFromString(email.html, 'text/html').querySelector('a').href
    const { pathname, search, hash } = new URL(link)
    cy.visit(pathname + search + hash) // keeps a ?token=... in the link
  })
})
```

## Playwright

The same calls, inside a test:

```js
import { appEmails } from '../support/on-rails'

await appEmails({ clear: true }) // in beforeEach
const emails = await appEmails() // once the page shows that the mail was sent
```

## What the helpers return

Each email is `{ to, cc, bcc, from, subject, html, text }`, oldest first. The address fields are
arrays, empty when the email has none. `html` and `text` come from Mail's `html_part` and
`text_part`, or from the email itself when it has one part; either is `null` when there is none.
Email with an unusual layout may not split this way: edit `app_commands/emails.rb` to read its
parts. `{ clear: true }` empties the list instead and returns `[]`.

Like every app command's reply, the mail, bodies included, can end up in the test server's debug
log and in a Playwright trace (the generated config records one on a retried test). Treat both as
holding test data.

The list is shared by every test that talks to the server. When tests run in parallel against one
server, such as Playwright's default workers, several browser projects or CI shards, one test's
`clear` removes another's mail. Run the tests that read mail one at a time per server: set
`workers: 1` in `playwright.config.js`, and give each concurrent CI shard its own Rails server.

If the delivery method is not `:test`, the command fails with a message that says so.

## Apps installed before `appEmails`

To add them to an existing install, upgrade the gem, then copy from its templates, in
`$(bundle info --path cypress-on-rails)/lib/generators/cypress_on_rails/templates/spec`:

1. `e2e/app_commands/emails.rb` into your `app_commands` folder.
2. For Cypress, the `appEmails` command from `cypress/support/on-rails.js`. For Playwright, the
   `appEmails` function from `playwright/support/on-rails.js`, exported the way your helper exports
   the others. If a failed command does not show the reason Rails gives, make your `appCommands`
   report it; the generated `if (!response.ok()) { ... }` block shows how.
