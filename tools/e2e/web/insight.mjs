// Dashboard, My Profit and Reports in a real browser (API mode) against the real PHP API: every figure is the SERVER's.
import { createRequire } from "node:module"
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const email = `insight-${Date.now()}@example.test`
const password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }
const call = async (method, path, body, tok, bid) => (await fetch(API + path, { method, headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) })).json()

await call("POST", "/auth/register", { email, password, full_name: "Insight Owner", business_name: "Insight Shop", business_type: "retail", currency: "NGN" })
const login = (await call("POST", "/auth/login", { email, password })).data
const tok = login.access_token, bid = login.memberships[0].business_id
const A = (m, p, b) => call(m, p, b, tok, bid)

// a paid plan, so the CSV exports are allowed (test database only)
const parts = process.env.LT_E2E_MYSQL.split(" ").filter(Boolean)
execFileSync(parts[0], [...parts.slice(1), "-e", `UPDATE businesses SET plan='growth', plan_status='active', plan_expiry='2035-01-01' WHERE id='${bid}'`], { stdio: "ignore" })

const soap = (await A("POST", "/products", { name: "Soap", selling_price: "100.00", cost_price: "60.00", stock_quantity: 50 })).data
const rice = (await A("POST", "/products", { name: "Rice", selling_price: "250.00", cost_price: "0", stock_quantity: 50 })).data
const ada = (await A("POST", "/customers", { name: "Ada Obi" })).data
const today = new Date().toISOString().slice(0, 10)
// sale 1: 2 soap + 1 rice, 10 off, paid in full -> total 440, cost 120 (rice has no cost price)
const s1 = (await A("POST", "/sales", { client_operation_id: crypto.randomUUID(), customer_id: ada.id, items: [{ product_id: soap.id, quantity: 2 }, { product_id: rice.id, quantity: 1 }], discount: { manual: "10" }, payment: { mode: "full", method: "cash", amount: "1000" } })).data
// sale 2: 2 soap on credit, nothing paid -> total 200, cost 120, owed 200
const s2 = (await A("POST", "/sales", { client_operation_id: crypto.randomUUID(), customer_id: ada.id, items: [{ product_id: soap.id, quantity: 2 }], payment: { mode: "credit", method: "cash", amount: "0" } })).data
await A("POST", "/expenses", { description: "Rent", amount: "50", expense_date: today })
assert.equal(s1.total_amount, "440.00")
assert.equal(s2.total_amount, "200.00")

const browser = await chromium.launch()
const ctx = await browser.newContext({ viewport: { width: 1400, height: 1000 }, acceptDownloads: true })
const page = await ctx.newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
const body = async () => (await page.locator("body").innerText()).replace(/\s+/g, " ")
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }); console.error("failed API calls:", failed.join(", "), "| toast:", (await body()).match(/Export failed[^.]*\.?[^.]*/)?.[0]); console.error("screenshot: /tmp/lt-e2e-failure.png | url:", page.url(), "| text:", (await body()).slice(0, 500)) } catch {} ; console.error(e); process.exit(1) })
const has = async (...texts) => { for (let i = 0; i < 40; i++) { const t = await body(); if (texts.every((x) => t.includes(x))) return; await page.waitForTimeout(250) } const t = await body(); throw new Error("missing on page: " + texts.filter((x) => !t.includes(x)).join(" | ") + "\nPAGE: " + t.slice(0, 700)) }

step("sign in")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })

step("dashboard: the numbers are the server's (revenue ₦640, expenses ₦50, credit owed ₦200, profit ₦400 / net ₦350)")
await has("₦640.00", "₦50.00", "₦200.00")
await has("₦400.00", "₦350.00")
const dash = (await A("GET", "/dashboard")).data
assert.equal(dash.metrics.revenue_billed, "640.00")
assert.equal(dash.metrics.gross_profit, "400.00")
assert.equal(dash.metrics.net_profit, "350.00")
assert.equal(dash.credit.outstanding, "200.00")

step("profit: today shows sold, cost and profit; Rice is flagged for having no cost price")
await page.goto(`${WEB}/profit`); await page.waitForLoadState("networkidle")
await has("₦400.00", "₦350.00")
await has("Rice")
await page.getByRole("tab", { name: "This month" }).click()
await has("₦640.00")
await page.getByRole("tab", { name: "Last month" }).click()
await has("₦0.00")

step("reports: headline numbers and CSV exports built by the server")
await page.goto(`${WEB}/reports`); await page.waitForLoadState("networkidle")
await has("₦640.00")
for (const [button, name, expectInside] of [["Export Sales", /sales/, [s1.receipt_number, s2.receipt_number]], ["Export Inventory", /inventory/, ["Soap", "Rice"]], ["Export Customers", /customers/, ["Ada Obi"]]]) {
  const [dl] = await Promise.all([page.waitForEvent("download", { timeout: 20000 }), page.getByRole("button", { name: button }).click()])
  assert.match(dl.suggestedFilename(), name)
  const text = readFileSync(await dl.path(), "utf8")
  for (const x of expectInside) assert.ok(text.includes(x), `${button}: the file contains ${x}`)
}

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
assert.deepEqual(failed, [], "no failing API calls: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: dashboard + profit + reports browser flow passed (0 Supabase calls)")
