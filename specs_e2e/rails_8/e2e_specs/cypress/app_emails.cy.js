// Copied into the generated test/cypress/e2e folder by test.sh.
describe('cy.appEmails', () => {
  beforeEach(() => {
    cy.app('clean')
    cy.appEmails({ clear: true })
  })

  it('reads the mail the app sent while handling a request', () => {
    cy.visit('/posts/new')
    cy.get('#post_title').type('Hello mail')
    cy.get('input[type=submit]').click()
    cy.contains('Post was successfully created.')

    cy.appEmails().then((emails) => {
      expect(emails).to.have.length(1)
      const [email] = emails
      expect(email.to).to.deep.equal(['editor@example.com'])
      expect(email.from).to.deep.equal(['posts@example.com'])
      expect(email.subject).to.equal('New post: Hello mail')
      expect(email.text).to.contain('A new post was created: Hello mail')
      const { pathname, search } = new URL(Cypress.$(email.html).find('a').attr('href'))
      cy.visit(pathname + search)
    })
    cy.contains('Hello mail')
  })

  it('returns only newer mail after clearing', () => {
    cy.appEval("PostMailer.created(Post.create!(title: 'First')).deliver_now; nil")
    cy.appEmails({ clear: true }).should('have.length', 1)
    cy.appEmails().should('be.empty')
  })
})
