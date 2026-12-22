// Billing screen in a real browser (API mode) against the real PHP API: grace notice, automatic renewal on/off, and a checkout that the server refuses
// (no payment key on the throw-away server) is shown in place. No payment provider is contacted.
import { createRequire } from "node:module"
import { execFileSync } from "node:child_process"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API, WEB = process.env.LT_WEB
const email = `bill-${Date.now()}@example.test`, password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }
const call = async (method, path, body, tok, bid) => (await fetch(API + path, { method, headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: body ? JSON.stringify(body) : undefined })).json()
const sql = (q) => { const p = process.env.LT_E2E_MYSQL.split(" ").filter(Boolean); return execFileSync(p[0], [...p.slice(1), "-N", "-e", q]).toString().trim() }

await call("POST", "/auth/register", { email, password, full_name: "Bill Owner", business_name: "Bill Shop", business_type: "retail", currency: "NGN" })
const login = (await call("POST", "/auth/login", { email, password })).data
const bid = login.memberships[0].business_id
// a Plus plan that ended 3 hours ago: inside the 48-hour grace period; and a saved card for automatic renewal (dummy token, never used)
sql(`UPDATE businesses SET plan='plus', plan_status='active', plan_expiry=DATE_SUB(UTC_TIMESTAMP(3), INTERVAL 3 HOUR) WHERE id='${bid}'`)
sql(`INSERT INTO auto_renewals (business_id, user_id, email, authorization_enc, card_brand, card_last4, plan, cycle, currency, status) VALUES ('${bid}', '${login.user?.id ?? login.memberships[0].user_id ?? ""}', '${email}', 'dummy', 'visa', '4242', 'plus', 'monthly', 'NGN', 'active')`.replace("'', '", "NULL, '"))

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1400, height: 1000 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400 && !(r.url().includes("/billing/checkout") && r.status() === 503)) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co|paystack\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }) } catch {} console.error(e); process.exit(1) })

step("sign in")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })

step("billing: grace notice and automatic renewal are shown")
await page.goto(`${WEB}/billing`); await page.waitForLoadState("networkidle")
await page.getByTestId("billing-grace").waitFor({ timeout: 20000 })
assert.match(await page.getByTestId("billing-grace").innerText(), /features stay on until/)
await page.getByText("Automatic renewal is ON").waitFor({ timeout: 15000 })
assert.ok(await page.getByText(/4242/).first().isVisible())

step("billing: turning automatic renewal off deletes the saved card on the server")
page.once("dialog", (d) => d.accept())
await page.getByRole("button", { name: /Turn off automatic renewal/ }).click()
await page.getByText("Automatic renewal is ON").waitFor({ state: "detached", timeout: 15000 })
assert.equal(sql(`SELECT COUNT(*) FROM auto_renewals WHERE business_id='${bid}'`), "0")

step("billing: a checkout the server refuses is explained in place, not as a crash")
await page.getByRole("button", { name: /^Get Business$/ }).first().click()
await page.getByTestId("billing-error").waitFor({ timeout: 15000 })
assert.ok((await page.getByTestId("billing-error").innerText()).length > 5)

await browser.close()
assert.deepEqual(problems, [], "browser problems: " + problems.join("\n"))
assert.deepEqual(failed, [], "unexpected API failures: " + failed.join(", "))
assert.equal(supabaseCalls, 0, "no Supabase/Paystack calls expected")
console.log("OK billing")
