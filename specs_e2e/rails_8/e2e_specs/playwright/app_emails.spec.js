// Copied into the generated test/playwright/e2e folder by test.sh.
import { test, expect } from '@playwright/test'
import { app, appEmails, appEval } from '../support/on-rails'

test.describe('appEmails', () => {
  test.beforeEach(async () => {
    await app('clean')
    await appEmails({ clear: true })
  })

  test('reads the mail the app sent while handling a request', async ({ page }) => {
    await page.goto('/posts/new')
    await page.fill('#post_title', 'Hello mail')
    await page.click('input[type=submit]')
    await expect(page.getByText('Post was successfully created.')).toBeVisible()

    const emails = await appEmails()
    expect(emails).toHaveLength(1)
    expect(emails[0]).toMatchObject({
      to: ['editor@example.com'], from: ['posts@example.com'], subject: 'New post: Hello mail'
    })
    expect(emails[0].text).toContain('A new post was created: Hello mail')
    const { pathname, search } = new URL(emails[0].html.match(/href="([^"]+)"/)[1])
    await page.goto(pathname + search)
    await expect(page.getByText('Hello mail')).toBeVisible()
  })

  test('fails with the reason when mail is not kept in memory', async () => {
    try {
      await appEval('ActionMailer::Base.delivery_method = :smtp; nil')
      await expect(appEmails()).rejects.toThrow('delivery_method is :smtp')
    } finally {
      await appEval('ActionMailer::Base.delivery_method = :test; nil')
    }
  })
})
