// Copied into the generated test/cypress/e2e folder by test.sh.
describe('cy.appEmails', () => {
  beforeEach(() => {
    cy.appEmails({ clear: true })
  })

  it('reads the mail the app sent while handling a request, then clears it', () => {
    cy.visit('/posts/new')
    cy.get('#post_title').type('Hello mail')
    cy.get('input[type=submit]').click()
    cy.contains('Post was successfully created.')
    cy.location('pathname').as('postPath', { type: 'static' }) // the path now, not when read
    cy.visit('/')

    cy.appEmails().then((emails) => {
      expect(emails).to.have.length(1)
      const [email] = emails
      expect(email.to).to.deep.equal(['editor@example.com'])
      expect(email.from).to.deep.equal(['posts@example.com'])
      expect(email.subject).to.equal('New post: Hello mail')
      // The attached post.txt is not the text body.
      expect(email.text).to.contain('A new post was created: Hello mail')
      const link = new DOMParser().parseFromString(email.html, 'text/html').querySelector('a').href
      const { pathname, search } = new URL(link)
      cy.visit(pathname + search)
    })
    cy.get('@postPath').then((postPath) => cy.location('pathname').should('eq', postPath))

    cy.appEmails({ clear: true }).should('be.empty')
    cy.appEmails().should('be.empty')
  })
})
