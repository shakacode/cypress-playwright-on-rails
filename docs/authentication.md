# Signing in a user

Tests usually need a signed-in user, and filling in the sign-in form in every test is slow.
For apps that use [Devise](https://github.com/heartcombo/devise), the generated helpers sign a
user in directly: `cy.forceLogin` for Cypress and `forceLogin` for Playwright.

## Cypress

```js
cy.forceLogin({ email: 'someuser@mail.com' })
cy.forceLogin({ email: 'someuser@mail.com', redirect_to: '/profile' })
cy.forceLogin({ id: 1 })

// A Devise scope other than the default one
cy.forceLogin({ email: 'someuser@mail.com', scope: 'admin' })

// A model other than User
cy.forceLogin({ email: 'someuser@mail.com', model: 'Account' })
```

## Playwright

```js
import { forceLogin } from '../support/on-rails'

await forceLogin(page, { email: 'someuser@mail.com', redirect_to: '/profile' })
await forceLogin(page, { email: 'someuser@mail.com', scope: 'admin' })
```

## Options

| Option        | Meaning |
|---------------|---------|
| `email`, `id` | Which user to sign in. Send one of them. `email` is looked up with the finder Devise's sign-in form uses. |
| `scope`       | The Devise scope, as in `devise_for :admins` → `admin`. Defaults to Devise's default scope: `config.default_scope` if you set it, otherwise the first `devise_for` in your routes. |
| `model`       | A model class name, instead of `scope`. Signs in to that model's scope. |
| `redirect_to` | The page to open after signing in. Defaults to `/`. |

The helper yields (Cypress) or returns (Playwright) `{ id, scope }`.

The test fails with a readable message when the user does not exist, the scope is unknown, Devise or
another Warden hook refuses the sign-in (for example an unconfirmed or locked account, or a two-factor
check), the user is not kept in the session, or Devise is not loaded.

Once the user is found, the command signs the scope out before signing them in, and if Warden then
refuses or drops the sign-in, the browser is left signed out of that scope. Wrong options or a missing
user fail before that, leaving the session as it was.

## How it works

The helpers send the `log_in` app command, `e2e/app_commands/log_in.rb`, which the install generator
creates. Like every app command, it runs inside the cypress-on-rails middleware, and the built-in
command executor gives it the `request` that sent it. It finds the user and signs them in through Warden, so the session cookie is
set on the response to that command. Then the helper opens `redirect_to` in the signed-in browser.

The command needs Rails' session middleware and Warden's middleware (added by Devise) to run before the
cypress-on-rails middleware, which is the default order in a Rails app. Only the built-in command
executor passes the command its `request`, so a custom executor given to the middleware cannot run it. Without session middleware, or
for a Warden scope set to `store: false`, the command cannot keep the user signed in, so it fails.

Anyone who can send app commands can sign in as any user, as they can already run any command.
Keep the middleware out of production and set `middleware_token` on any shared server; see the
[security model](../README.md#security-model).

The helpers send the command only to your Rails server: `cy.forceLogin` needs `baseUrl` in the Cypress
config, and Playwright's `forceLogin` needs `use.baseURL` in `playwright.config.js` and follows no
redirects. If you set `api_prefix`, prefix the command path in your `support/on-rails.js`: the
`/__e2e__/command` URL in Cypress's `appCommands`, or `commandPath` for Playwright.

## Known limitations

- **Multi-tenant apps:** `email` lookup ignores Devise `request_keys` such as `subdomain`, so with the
  same email in two tenants it can pick the wrong user. Pass `id` instead.
- **Switching users in one test:** a remember-me cookie from the earlier user can survive a refused
  sign-in. Cypress and Playwright clear cookies between tests, so this only matters within a test.
- **Cookies the browser rejects:** the command reports success once the session holds the user, so a
  session cookie the browser then drops, such as a `secure` cookie over plain HTTP, leaves the test
  signed out without an error.

## Apps installed before `forceLogin`

The install generator only adds these files to new installs. To add them to an existing install:

1. Upgrade the `cypress-on-rails` gem to the release that adds `forceLogin`. Earlier releases do not
   pass the `request` to app commands, so the copied command cannot sign anyone in.
2. Copy [`log_in.rb`](../lib/generators/cypress_on_rails/templates/spec/e2e/app_commands/log_in.rb) into
   your `app_commands` folder.
3. For Cypress, copy the `forceLogin` command from the generated
   [`support/on-rails.js`](../lib/generators/cypress_on_rails/templates/spec/cypress/support/on-rails.js)
   into yours. If you use the middleware token and your file is from before 1.21.0, also copy the
   token-aware `appCommands` and its header helpers from the same file.
4. For Playwright, copy the `forceLogin` function from the generated
   [`support/on-rails.js`](../lib/generators/cypress_on_rails/templates/spec/playwright/support/on-rails.js)
   into yours and add it to the file's `export { ... }` list. It reads two constants defined at the
   top of that file, `commandPath` and `cypressOnRailsToken`; copy any your file lacks. If that file
   already has a `forceLogin` written from the earlier version of this page, remove it first.

### Replacing a hand-written `forceLogin`

Earlier versions of this page showed how to write your own `forceLogin` command and controller. If you
did that, regenerating the support files, or importing the generated `on-rails.js` after your own
command, replaces your command with the generated one. The generated helper does not use your
controller, and it needs an `email` or `id`, so a bare `cy.forceLogin()` that signed in the first user
now fails. Pass the user explicitly, or keep your own command under another name.

## Other authentication libraries

`log_in.rb` is an ordinary app command in your project. If your app does not use Devise, edit it to
sign the user in your own way through `request.session` or `request.env`. `cy.forceLogin` and
`forceLogin` keep working as long as the command signs the user in on that request.
