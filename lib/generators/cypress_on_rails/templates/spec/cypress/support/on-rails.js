// CypressOnRails: don't remove these commands
// Sends the shared secret when one is configured, see the "Security model"
// section of the cypress-on-rails README. Cypress exposes the token under two
// different keys depending on where it was set, so both are read below:
//   cypress.env.json {"CYPRESS_ON_RAILS_TOKEN": "..."} -> Cypress.env('CYPRESS_ON_RAILS_TOKEN')
//   shell CYPRESS_CYPRESS_ON_RAILS_TOKEN=...           -> Cypress.env('CYPRESS_ON_RAILS_TOKEN')
//   shell CYPRESS_ON_RAILS_TOKEN=...                   -> Cypress.env('ON_RAILS_TOKEN')
// The last one is the plain shell export the README recommends for sharing one
// value with the rails server: cypress strips the CYPRESS_ prefix from OS
// environment variables, which leaves ON_RAILS_TOKEN. Do not drop that fallback.
// Cypress coerces environment values, so a token of "0" or "false" arrives here
// as a number or a boolean: only undefined, null and '' count as unset.
const cypressOnRailsTokenGiven = (value) => value !== undefined && value !== null && value !== ''

const cypressOnRailsHeaders = (headers) => {
  let token = Cypress.env('CYPRESS_ON_RAILS_TOKEN')
  if (!cypressOnRailsTokenGiven(token)) token = Cypress.env('ON_RAILS_TOKEN')
  if (!cypressOnRailsTokenGiven(token)) return headers

  return Object.assign({}, headers, { 'X-Cypress-On-Rails-Token': String(token) })
}

Cypress.Commands.add('appCommands', function (body) {
  Object.keys(body).forEach(key => body[key] === undefined ? delete body[key] : {});
  const log = Cypress.log({ name: "APP", message: body, autoEnd: false })
  return cy.request({
    method: 'POST',
    url: "/__e2e__/command",
    body: JSON.stringify(body),
    headers: cypressOnRailsHeaders({
      'Content-Type': 'application/json',
    }),
    log: false,
    failOnStatusCode: false
  }).then((response) => {
    log.end();
    if (response.status !== 201) {
      expect(response.body.message).to.equal('')
      expect(response.status).to.be.equal(201)
    }
    return response.body
  });
});

Cypress.Commands.add('app', function (name, command_options) {
  return cy.appCommands({name: name, options: command_options}).then((body) => {
    return body[0]
  });
});

Cypress.Commands.add('appScenario', function (name, options = {}) {
  return cy.app('scenarios/' + name, options)
});

Cypress.Commands.add('appEval', function (code) {
  return cy.app('eval', code)
});

Cypress.Commands.add('appFactories', function (options) {
  return cy.app('factory_bot', options)
});

Cypress.Commands.add('appFixtures', function (options) {
  cy.app('activerecord_fixtures', options)
});

// Signs a user in through app_commands/log_in.rb (Devise), then visits
// redirect_to (default '/'). Pass email or id, and optionally scope or model:
//   cy.forceLogin({ email: 'someone@example.com', redirect_to: '/profile' })
//   cy.forceLogin({ email: 'someone@example.com', scope: 'spree_user' })
// Yields what the command returned: { id, scope }. It needs baseUrl in the Cypress config:
// without it the command, and its token, would go to whatever origin the test last visited.
Cypress.Commands.add('forceLogin', function (options = {}) {
  if (!Cypress.config('baseUrl')) throw new Error('cy.forceLogin needs baseUrl in the Cypress config')

  const { redirect_to, ...loginOptions } = options
  return cy.app('log_in', loginOptions).then((user) => {
    return cy.visit(redirect_to || '/').then(() => user)
  });
});

// Resets the application state. Prefer this over a raw cy.request so that the
// token header is sent when one is configured. The endpoint is also mounted at
// /cypress_rails_reset_state for cypress-rails compatibility.
Cypress.Commands.add('appResetState', function () {
  const log = Cypress.log({ name: "APP", message: 'reset_state', autoEnd: false })
  return cy.request({
    method: 'POST',
    url: "/__cypress__/reset_state",
    headers: cypressOnRailsHeaders({}),
    log: false,
    failOnStatusCode: false
  }).then((response) => {
    log.end();
    if (response.status !== 200) {
      expect(response.body.message).to.equal('')
      expect(response.status).to.be.equal(200)
    }
    return response.body
  });
});
// CypressOnRails: end

// The next is optional
// beforeEach(() => {
//  cy.app('clean') // have a look at cypress/app_commands/clean.rb
//  cy.mockGraphQL() // for GraphQL usage with use_cassette, see cypress/support/commands.rb
// });

// comment this out if you do not want to attempt to log additional info on test fail
Cypress.on('fail', (err, runnable) => {
  // allow app to generate additional logging data
  Cypress.$.ajax({
    url: '/__e2e__/command',
    data: JSON.stringify({name: 'log_fail', options: {error_message: err.message, runnable_full_title: runnable.fullTitle() }}),
    headers: cypressOnRailsHeaders({
      'Content-Type': 'application/json',
    }),
    async: false,
    method: 'POST'
  });

  throw err;
});
