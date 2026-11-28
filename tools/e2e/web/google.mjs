// Sign in / sign up with Google in a real browser (API mode) against the real PHP API.
// Google itself is not contacted: the page's Google script is replaced by a stub, and the ID tokens are REALLY signed (RS256) with a
// throw-away key whose public half is pre-loaded into the server's key cache. The server therefore does its full verification.
import { createRequire } from "node:module"
import { generateKeyPairSync, sign } from "node:crypto"
import { writeFileSync } from "node:fs"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const AUD = "web-test-client.apps.googleusercontent.com"
const b64u = (b) => Buffer.from(b).toString("base64url")
const mkKey = () => generateKeyPairSync("rsa", { modulusLength: 2048 })
const good = mkKey(), evil = mkKey()
const jwk = good.publicKey.export({ format: "jwk" })
writeFileSync(`${process.env.E2E_LOCK_DIR}/google-jwks.json`, JSON.stringify({ fetched: Math.floor(Date.now() / 1000), expires: Math.floor(Date.now() / 1000) + 3600, keys: [{ kid: "k1", kty: "RSA", alg: "RS256", use: "sig", n: jwk.n, e: jwk.e }] }))
const token = (claims, key = good.privateKey) => {
  const h = b64u(JSON.stringify({ alg: "RS256", kid: "k1", typ: "JWT" }))
  const p = b64u(JSON.stringify({ iss: "https://accounts.google.com", aud: AUD, sub: "7700" + Date.now(), email: `g-${Date.now()}@example.test`, email_verified: true, name: "Chidi Okeke", iat: Math.floor(Date.now() / 1000) - 5, exp: Math.floor(Date.now() / 1000) + 3600, ...claims }))
  return `${h}.${p}.${sign("RSA-SHA256", Buffer.from(`${h}.${p}`), key).toString("base64url")}`
}
const providers = await (await fetch(API + "/auth/providers")).json()
assert.equal(providers.data.google.enabled, true)
assert.equal(providers.data.google.client_id, AUD)

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1200, height: 900 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400 && !(r.status() === 401 && r.url().endsWith("/auth/google"))) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }) } catch {} console.error(e); process.exit(1) })

// Google's own script, replaced by a stub that renders a button and calls back with whatever ID token the test put on the window
await page.route("https://accounts.google.com/gsi/client", (route) => route.fulfill({
  contentType: "text/javascript",
  body: `window.google = { accounts: { id: {
    initialize(cfg) { window.__gsi = cfg },
    renderButton(el) { const b = document.createElement("button"); b.id = "fake-google"; b.textContent = "Continue with Google"; b.onclick = () => window.__gsi.callback({ credential: window.__TOKEN }); el.appendChild(b) }
  } } }`,
}))

step("the login page shows the Google button because the server says Google is on")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.locator("#fake-google").waitFor({ timeout: 20000 })
assert.ok(await page.getByTestId("google-sign-in").getByText(/creates your account/).isVisible())

step("a brand-new person signs up with Google and lands in the app with an account and business of their own")
const sub = "7700" + Date.now(), email = `g-${Date.now()}@example.test`
await page.evaluate((t) => { window.__TOKEN = t }, token({ sub, email, name: "Chidi Okeke" }))
await page.locator("#fake-google").click()
await page.waitForURL("**/dashboard", { timeout: 20000 })
const me = await page.evaluate(() => Object.keys(localStorage).map((k) => [k, localStorage.getItem(k)]))
assert.ok(me.length > 0, "a session was stored")

step("signing out and in again with the same Google account returns the same user (no second account)")
await page.evaluate(() => { localStorage.clear() })
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.locator("#fake-google").waitFor({ timeout: 20000 })
await page.evaluate((t) => { window.__TOKEN = t }, token({ sub, email, name: "Chidi Okeke" }))
await page.locator("#fake-google").click()
await page.waitForURL("**/dashboard", { timeout: 20000 })
const again = await (await fetch(API + "/auth/google", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ id_token: token({ sub, email }) }) })).json()
assert.equal(again.data.new_account, false, "the same Google account is recognised")
assert.equal(again.data.user.email, email)
assert.equal(again.data.memberships.length, 1, "one business, not two")
assert.equal(again.data.memberships[0].name, "Chidi's business")

step("a token that was not signed by Google is refused, with a message, and nobody is signed in")
await page.evaluate(() => { localStorage.clear() })
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.locator("#fake-google").waitFor({ timeout: 20000 })
await page.evaluate((t) => { window.__TOKEN = t }, token({ sub: "9" + Date.now(), email: `evil-${Date.now()}@example.test` }, evil.privateKey))
await page.locator("#fake-google").click()
await page.getByTestId("google-error").waitFor({ timeout: 15000 })
assert.match(await page.getByTestId("google-error").innerText(), /could not be verified/i)
assert.ok(page.url().includes("/login"), "still on the login page")

step("the register page offers it too")
await page.goto(`${WEB}/register`); await page.waitForLoadState("networkidle")
await page.locator("#fake-google").waitFor({ timeout: 20000 })

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
assert.deepEqual(failed, [], "no unexpected failing API calls: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: Google sign-in/sign-up browser flow passed (real RS256 verification on the server, Google itself stubbed)")
