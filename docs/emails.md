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
config.action_mailer.default_url_options = { host: 'localhost', port: 5017 }
```

The mail must also be sent from that server's own process. `deliver_now` is. For `deliver_later`,
either run jobs inline (`config.active_job.queue_adapter = :inline`) or work off the queue from the
test before reading mail, for example with Delayed Job:

```js
cy.appEval('Delayed::Worker.new.work_off')
```

The list lives in one server process, so Puma must run in single mode, without `workers`.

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

```js
import { appEmails } from '../support/on-rails'

test.beforeEach(async () => {
  await appEmails({ clear: true })
})

test('sends a confirmation email', async ({ page }) => {
  await page.click('[data-cy=signUp]')
  await expect(page.getByText('Check your email')).toBeVisible() // the mail has been sent

  const emails = await appEmails()
  expect(emails.at(-1).subject).toBe('Confirm your account')
})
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

The list is shared by every test that talks to the server. When tests run in parallel, such as
Playwright's default workers or several browser projects, one test's `clear` removes another's
mail. Run the tests that read mail with one worker (`npx playwright test --workers=1`).

If the delivery method is not `:test`, the command fails with a message that says so.

## Apps installed before `appEmails`

Upgrade the gem, then either re-run the install generator, which adds `emails.rb` and asks before
replacing your support files, or copy the pieces yourself:

1. [`emails.rb`](https://github.com/shakacode/cypress-playwright-on-rails/blob/master/lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/emails.rb) into
   your `app_commands` folder.
2. The `appEmails` command from the generated Cypress
   [`support/on-rails.js`](https://github.com/shakacode/cypress-playwright-on-rails/blob/master/lib/generators/cypress_on_rails/templates/spec/cypress/support/on-rails.js),
   or the `appEmails` function from the Playwright
   [`support/on-rails.js`](https://github.com/shakacode/cypress-playwright-on-rails/blob/master/lib/generators/cypress_on_rails/templates/spec/playwright/support/on-rails.js)
   along with its entry in the `export { ... }` list. For Playwright, also update your
   `appCommands` so a failed command reports the reason Rails gives: replace its
   `expect(response.ok()).toBeTruthy()` with the `if (!response.ok()) { ... }` block from the
   generated file. Keep your own request URL, such as an `api_prefix` path.
