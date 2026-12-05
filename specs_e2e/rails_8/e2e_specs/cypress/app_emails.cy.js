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
      const link = new DOMParser().parseFromString(email.html, 'text/html').querySelector('a').href
      const { pathname, search } = new URL(link)
      cy.visit(pathname + search)
    })
    cy.contains('Hello mail')
  })

  it('empties the list when clearing', () => {
    cy.appEval("PostMailer.created(Post.create!(title: 'First')).deliver_now; nil")
    cy.appEmails().should('have.length', 1)
    cy.appEmails({ clear: true }).should('be.empty')
    cy.appEmails().should('be.empty')
  })

  it('reads real mail: a single-part HTML mail, and a text mail with an attachment', () => {
    cy.appEval(`
      ActionMailer::Base.deliveries << Mail.new(to: 'a@example.com', subject: 'Page', content_type: 'text/html', body: '<p>Hi</p>')
      report = Mail.new(to: 'a@example.com', subject: 'Report', body: 'See the attached report.')
      report.attachments['report.csv'] = 'col1,col2'
      ActionMailer::Base.deliveries << report
      nil
    `)
    cy.appEmails().then((emails) => {
      expect(emails.map((email) => [email.subject, email.html, email.text])).to.deep.equal([
        ['Page', '<p>Hi</p>', null],
        ['Report', null, 'See the attached report.'],
      ])
    })
  })
})
