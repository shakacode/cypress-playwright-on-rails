// Copied into the generated test/cypress/e2e folder by test.sh.
describe('cy.forceLogin', () => {
  beforeEach(() => {
    cy.app('clean')
    cy.appEval("User.create!(email: 'person@example.com', password: 'password123')")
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
    cy.request({
      method: 'POST',
      url: '/__e2e__/command',
      body: { name: 'log_in', options: { email: 'person@example.com', scope: 'customer' } },
      failOnStatusCode: false
    }).then((response) => {
      expect(response.status).to.equal(500)
      expect(response.body.message).to.contain('unknown Devise scope :customer')
    })
    cy.visit('/signed_in')
    cy.contains('user: none, admin: none')
  })
})
