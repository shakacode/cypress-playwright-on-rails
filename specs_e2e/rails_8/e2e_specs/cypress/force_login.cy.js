// Copied into the generated test/cypress/e2e folder by test.sh.
// Sends log_in directly, to check a failure, with the token header when one is configured.
// Like support/on-rails.js, it treats only undefined, null and '' as no token: Cypress
// turns a token of "0" or "false" into a number or a boolean.
const tokenGiven = (value) => value !== undefined && value !== null && value !== ''
const logInRequest = (options) => {
  let token = Cypress.env('CYPRESS_ON_RAILS_TOKEN')
  if (!tokenGiven(token)) token = Cypress.env('ON_RAILS_TOKEN')
  return cy.request({
    method: 'POST',
    url: '/__e2e__/command',
    body: { name: 'log_in', options },
    headers: tokenGiven(token) ? { 'X-Cypress-On-Rails-Token': String(token) } : {},
    failOnStatusCode: false
  })
}

describe('cy.forceLogin', () => {
  beforeEach(() => {
    cy.app('clean')
    cy.appEval("User.create!(email: 'person@example.com', password: 'password123')")
    cy.appEval("User.create!(email: 'refused@example.com', password: 'password123')")
    cy.appEval("User.create!(email: 'raising@example.com', password: 'password123')")
  })

  it('signs the user in to the scope of their model and opens redirect_to', () => {
    cy.forceLogin({ email: 'person@example.com', redirect_to: '/signed_in' }).then((user) => {
      expect(user.scope).to.equal('user')
    })
    cy.location('pathname').should('equal', '/signed_in')
    cy.contains('user: person@example.com, admin: none')
  })

  it('signs the user in to the scope given', () => {
    cy.forceLogin({ email: 'person@example.com', scope: 'admin', redirect_to: '/signed_in' })
    cy.contains('user: none, admin: person@example.com')
  })

  it('reports why the sign-in failed', () => {
    logInRequest({ email: 'person@example.com', scope: 'customer' }).then((response) => {
      expect(response.status).to.equal(500)
      expect(response.body.message).to.contain('unknown Devise scope :customer')
    })
    cy.visit('/signed_in')
    cy.contains('user: none, admin: none')
  })

  it('leaves the browser signed out when a Warden hook refuses the sign-in', () => {
    logInRequest({ email: 'refused@example.com' }).then((response) => {
      expect(response.status).to.equal(500)
      expect(response.body.message).to.contain('hook refused to sign in User')
    })
    cy.visit('/signed_in')
    cy.contains('user: none, admin: none')
  })

  it('leaves the browser signed out when a Warden hook raises', () => {
    logInRequest({ email: 'raising@example.com' }).then((response) => {
      expect(response.status).to.equal(500)
      expect(response.body.message).to.equal('hook failed for test')
    })
    cy.visit('/signed_in')
    cy.contains('user: none, admin: none')
  })
})
