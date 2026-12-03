// Copied into the generated test/playwright/e2e folder by test.sh.
import { test, expect } from '@playwright/test'
import { app, appEval, forceLogin } from '../support/on-rails'

test.describe('forceLogin', () => {
  test.beforeEach(async () => {
    await app('clean')
    await appEval("User.create!(email: 'person@example.com', password: 'password123')")
    await appEval("User.create!(email: 'refused@example.com', password: 'password123')")
    await appEval("User.create!(email: 'raising@example.com', password: 'password123')")
  })

  test('signs the user in to the scope of their model and opens redirect_to', async ({ page }) => {
    const user = await forceLogin(page, { email: 'person@example.com', redirect_to: '/signed_in' })

    expect(user.scope).toBe('user')
    await expect(page).toHaveURL(/\/signed_in$/)
    await expect(page.locator('body')).toHaveText('user: person@example.com, admin: none')
  })

  test('signs the user in to the scope given', async ({ page }) => {
    await forceLogin(page, { email: 'person@example.com', scope: 'admin', redirect_to: '/signed_in' })

    await expect(page.locator('body')).toHaveText('user: none, admin: person@example.com')
  })

  test('reports why the sign-in failed', async ({ page }) => {
    await expect(forceLogin(page, { email: 'nobody@example.com' }))
      .rejects.toThrow(/forceLogin failed with status 500: log_in: no User with/)

    await page.goto('/signed_in')
    await expect(page.locator('body')).toHaveText('user: none, admin: none')
  })

  test('leaves the browser signed out when a Warden hook refuses the sign-in', async ({ page }) => {
    await expect(forceLogin(page, { email: 'refused@example.com' }))
      .rejects.toThrow(/forceLogin failed with status 500: log_in: a Warden after_set_user hook refused/)

    await page.goto('/signed_in')
    await expect(page.locator('body')).toHaveText('user: none, admin: none')
  })

  test('leaves the browser signed out when a Warden hook raises', async ({ page }) => {
    await expect(forceLogin(page, { email: 'raising@example.com' }))
      .rejects.toThrow(/forceLogin failed with status 500: hook failed for test/)

    await page.goto('/signed_in')
    await expect(page.locator('body')).toHaveText('user: none, admin: none')
  })
})
