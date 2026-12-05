// Copied into the generated test/playwright/e2e folder by test.sh.
import { test, expect } from '@playwright/test'
import { appEmails, appEval } from '../support/on-rails'

test.describe('appEmails', () => {
  test('reads the mail the app sent while handling a request', async ({ page }) => {
    await appEmails({ clear: true })
    await page.goto('/posts/new')
    await page.fill('#post_title', 'Hello mail')
    await page.click('input[type=submit]')
    await expect(page.getByText('Post was successfully created.')).toBeVisible()

    expect((await appEmails()).map((email) => email.subject)).toEqual(['New post: Hello mail'])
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
