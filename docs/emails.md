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
# Any host works: the recipe below visits only the link's path, on the server under test.
config.action_mailer.default_url_options = { host: 'localhost' }
```

The mail must also be sent from that server's own process. `deliver_now` is. For `deliver_later`,
either run jobs inline (`config.active_job.queue_adapter = :inline`, which cannot run
`deliver_later(wait:)`) or, when no separate worker consumes the queue, work off the queue from the
test before reading mail, for example with Delayed Job:

```js
cy.appEval('Delayed::Worker.new.work_off')
```

The list lives in one server process, so the test server must run as a single Puma process; its
log then says `Puma starting in single mode`. If it says cluster mode, start it with
`WEB_CONCURRENCY=0`. If a `workers` line in your Puma config still asks for more, make that line
give 0 only when the test server's environment loads it, so production keeps its workers.

## Cypress

```js
beforeEach(() => {
  cy.appEmails({ clear: true }) // start each test with an empty list
})

it('sends a confirmation email', () => {
  cy.visit('/sign_up')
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

Import `appEmails` from `support/on-rails` and make the same calls:

```js
await appEmails({ clear: true }) // in beforeEach
const emails = await appEmails() // in the test, once the page shows that the mail was sent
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
`clear` removes another's mail, and mail another test sends lands in the same list. Run tests one
at a time per server while any of them reads mail: set `workers: 1` in `playwright.config.js`, and
give each concurrent CI shard its own Rails server, and its own job queue if jobs go through a
shared one.

## Apps installed before `appEmails`

Upgrade the gem, copy `e2e/app_commands/emails.rb` from its templates, in
`$(bundle info --path cypress-on-rails)/lib/generators/cypress_on_rails/templates/spec`, into your
`app_commands` folder (if you already have an `emails.rb`, compare it and its callers first), and
add the helper beside your others:

```js
// Cypress, cypress/support/on-rails.js
Cypress.Commands.add('appEmails', (options) => cy.app('emails', options))

// Playwright, playwright/support/on-rails.js; export it like your other helpers
const appEmails = (options) => app('emails', options)
```

`appEmails()` must yield the list of emails, the command's result. Helpers from older installs may
need a change, which the generated `support/on-rails.js` in the same templates folder shows:

- A Cypress `cy.app` that yields the HTTP response: add `.then((response) => response.body[0])`
  to `appEmails` only, so other callers keep the response.
- A Playwright `app` must resolve to the command's result: a helper that does
  `return response.body` (without calling it) needs `return response.json()`. On failure, it should
  report the `message` Rails returns rather than only asserting `response.ok()`.
- When the server uses `CYPRESS_ON_RAILS_TOKEN`, either runner's requests must send it in the
  `X-Cypress-On-Rails-Token` header.
