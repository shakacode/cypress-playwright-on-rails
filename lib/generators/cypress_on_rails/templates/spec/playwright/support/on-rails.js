import { request, expect } from '@playwright/test'
import config from '../../playwright.config'

// Sends the shared secret when one is configured, see the "Security model"
// section of the cypress-on-rails README. Applied to every request made with
// this context, including the VCR insert/eject helpers below.
const cypressOnRailsToken = process.env.CYPRESS_ON_RAILS_TOKEN

// The command endpoint. Prefix it here if you set api_prefix in the initializer.
const commandPath = '/__e2e__/command'

const contextPromise = request.newContext({
  baseURL: config.use ? config.use.baseURL : 'http://localhost:5017',
  extraHTTPHeaders: cypressOnRailsToken ? { 'X-Cypress-On-Rails-Token': cypressOnRailsToken } : {}
})

const appCommands = async (data) => {
  const context = await contextPromise
  const response = await context.post(commandPath, { data })

  expect(response.ok()).toBeTruthy()
  return response.json();
}

const app = (name, options = {}) => appCommands({ name, options }).then((body) => body[0])
const appScenario = (name, options = {}) => app('scenarios/' + name, options)
const appEval = (code) => app('eval', code)
const appFactories = (options) => app('factory_bot', options)

// Resets the application state. Prefer this over a raw request so that the token
// header is sent when one is configured. The endpoint is also mounted at
// /cypress_rails_reset_state for cypress-rails compatibility.
const appResetState = async () => {
  const context = await contextPromise;

  const response = await context.post('/__cypress__/reset_state');
  expect(response.ok()).toBeTruthy();
  return response.text();
}

// Signs a user in through app_commands/log_in.rb (Devise), then opens
// redirect_to (default '/'). Pass email or id, and optionally scope or model:
//   await forceLogin(page, { email: 'someone@example.com', redirect_to: '/profile' })
//   await forceLogin(page, { email: 'someone@example.com', scope: 'spree_user' })
// It posts through page.request, not the shared context above, so the session
// cookie lands in the page's browser context. It posts only to the Rails server in
// use.baseURL and follows no redirects, so the token goes nowhere else, and resolves a
// relative redirect_to against that server. Returns { id, scope }.
// When copying it into an existing support file, also copy commandPath and cypressOnRailsToken.
const forceLogin = async (page, options = {}) => {
  // Only the configured URL, not the localhost fallback above: the request carries the token.
  const railsURL = config.use && config.use.baseURL
  if (!railsURL) throw new Error('forceLogin needs use.baseURL in playwright.config.js')

  const { redirect_to = '/', ...loginOptions } = options
  const response = await page.request.post(new URL(commandPath, railsURL).toString(), {
    data: { name: 'log_in', options: loginOptions },
    headers: cypressOnRailsToken ? { 'X-Cypress-On-Rails-Token': cypressOnRailsToken } : {},
    maxRedirects: 0
  })
  const text = await response.text()
  // The middleware answers a command with 201; anything else, such as a before_request hook's
  // own response, means log_in did not run.
  if (response.status() !== 201) {
    let message = text
    try { message = JSON.parse(text).message || text } catch (e) {}
    throw new Error(`forceLogin failed with status ${response.status()}: ${message}`)
  }

  await page.goto(new URL(redirect_to, railsURL).toString())
  return JSON.parse(text)[0]
}

const appVcrInsertCassette = async (cassette_name, options) => {
  const context = await contextPromise;
  if (!options) options = {};

  Object.keys(options).forEach(key => options[key] === undefined ? delete options[key] : {});
  const response = await context.post("/__e2e__/vcr/insert", {data: [cassette_name,options]});
  expect(response.ok()).toBeTruthy();
  return response.json();
}

const appVcrEjectCassette = async () => {
  const context = await contextPromise;

  const response = await context.post("/__e2e__/vcr/eject");
  expect(response.ok()).toBeTruthy();
  return response.json();
}

export { appCommands, app, appScenario, appEval, appFactories, appResetState, forceLogin, appVcrInsertCassette, appVcrEjectCassette }
