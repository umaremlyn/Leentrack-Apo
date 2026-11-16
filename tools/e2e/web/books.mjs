// Sales (with editing), credit repayments and expenses in a real browser (API mode) against the real PHP API.
import { createRequire } from "node:module"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const email = `books-${Date.now()}@example.test`
const password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }
const call = async (method, path, body, tok, bid) => (await fetch(API + path, { method, headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) })).json()

await call("POST", "/auth/register", { email, password, full_name: "Books Owner", business_name: "Books Shop", business_type: "retail", currency: "NGN" })
const login = (await call("POST", "/auth/login", { email, password })).data
const tok = login.access_token, bid = login.memberships[0].business_id
const A = (m, p, b) => call(m, p, b, tok, bid)
const soap = (await A("POST", "/products", { name: "Soap", selling_price: "100.00", cost_price: "60.00", stock_quantity: 20 })).data
const ada = (await A("POST", "/customers", { name: "Ada Obi", phone: "08031234567" })).data
const cash = (await A("POST", "/sales", { client_operation_id: crypto.randomUUID(), items: [{ product_id: soap.id, quantity: 2 }], payment: { mode: "full", method: "cash", amount: "200" } })).data
const credit = (await A("POST", "/sales", { client_operation_id: crypto.randomUUID(), customer_id: ada.id, items: [{ product_id: soap.id, quantity: 3 }], payment: { mode: "credit", method: "cash", amount: "50" } })).data
const stock = async () => (await A("GET", "/products?per_page=200")).data.find((p) => p.id === soap.id).stock_quantity
assert.equal(credit.total_amount, "300.00")
assert.equal(await stock(), 15)

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1400, height: 900 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
let lastCredit = ""
page.on("response", async (r) => { if (r.url() === `${API}/credit?per_page=200&page=1`) { try { lastCredit = (await r.text()).slice(0, 700) } catch {} } })
const step = (s) => console.log("•", s)
const T = (text, opts) => page.getByText(text, opts).locator("visible=true").first()   // the pages render a phone layout too: only look at what a person can see
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }); console.error("last /credit response:", lastCredit); console.error("screenshot: /tmp/lt-e2e-failure.png | url:", page.url(), "| text:", (await page.innerText("body")).slice(0, 300)) } catch {} ; console.error(e); process.exit(1) })

step("sign in")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })

// ------------------------------------------------------------------------------------------------------- sales
step("sales: both sales are listed with the server's receipt numbers")
await page.goto(`${WEB}/sales`); await page.waitForLoadState("networkidle")
await T(cash.receipt_number).waitFor({ timeout: 20000 })
await T(credit.receipt_number).waitFor({ timeout: 5000 })

step("sales: open the cash receipt, edit the quantity from 2 to 3, and read the money outcome")
await page.locator("button:visible", { hasText: "View Receipt" }).first().click()
await page.getByRole("button", { name: /Edit items on this receipt/ }).click()
await page.getByRole("dialog").getByText("Edit items").first().waitFor({ timeout: 10000 })
const qty = page.getByRole("dialog").locator('input[inputmode="numeric"], input[type="number"], input[type="text"]').first()
await page.getByRole("dialog").getByRole("button", { name: /^\+$|Increase|plus/i }).first().click().catch(async () => { await qty.fill("3") })
await page.getByRole("dialog").getByRole("button", { name: /Review|Continue|Next/i }).first().click()
await page.getByRole("dialog").getByRole("button", { name: /Confirm|Save changes|Save/i }).last().click()
await T(/The new total is .*300\.00/).waitFor({ timeout: 20000 })   // the notice stays on screen (the toast fades)
const afterEdit = (await A("GET", `/sales/${cash.id}`)).data
assert.equal(afterEdit.total_amount, "300.00", "the server recomputed the total for 3 units")
assert.equal(await stock(), 14, "the extra unit left the shelf")
await page.keyboard.press("Escape")

// ------------------------------------------------------------------------------------------------------- credit
step("credit: Ada owes the server's balance; a part payment is recorded")
await page.goto(`${WEB}/credit`); await page.waitForLoadState("networkidle")
await T("Ada Obi").waitFor({ timeout: 20000 })
await T("₦250.00").waitFor({ timeout: 5000 })
await T("Ada Obi").click()                                   // expand the customer
await page.getByRole("button", { name: "Record Payment" }).first().click()
await page.getByPlaceholder("0.00").fill("100")
await page.getByRole("button", { name: /Record Payment|Save|Confirm/ }).last().click()
await T("Payment recorded").waitFor({ timeout: 20000 })
let repay = (await A("GET", `/credit`)).data.find((c) => c.id === ada.id)
assert.equal(repay.total_owed, "150.00")
await page.keyboard.press("Escape").catch(() => {})

step("credit: a lost answer while paying the rest: the server records it, the retry does NOT pay twice")
await page.reload(); await page.waitForLoadState("networkidle")
await T("Ada Obi").waitFor({ timeout: 20000 })
let swallowed = false
await page.route(`${API}/sales/*/repayments`, async (route) => {
  if (!swallowed) { swallowed = true; await route.fetch(); await route.abort("failed") } else await route.continue()
})
await T("Ada Obi").click()
await page.getByRole("button", { name: "Record Payment" }).first().click()
await T(/Pay everything/).click()
await page.getByRole("button", { name: /Record Payment|Save|Confirm/ }).last().click()
await T(/Network error|No connection|Failed/i).waitFor({ timeout: 15000 })
const mid = (await A("GET", `/sales/${credit.id}`)).data
assert.equal(mid.balance_due, "0.00", "the server DID record the payment")
await page.getByRole("button", { name: /Record Payment|Save|Confirm/ }).last().click()    // the cashier presses again
await T(/fully paid|Payment recorded/i).waitFor({ timeout: 20000 })
const settled = (await A("GET", `/sales/${credit.id}`)).data
assert.equal(settled.balance_due, "0.00")
assert.equal(settled.status, "completed", "the sale is settled by the server")
await page.unroute(`${API}/sales/*/repayments`)

// ------------------------------------------------------------------------------------------------------- expenses
step("expenses: load the default categories, add an expense, edit it, delete it")
await page.goto(`${WEB}/expenses`); await page.waitForLoadState("networkidle")
await page.getByRole("button", { name: "Categories" }).click()
await T("Rent & Utilities").waitFor({ timeout: 15000 }).catch(() => {})
await page.keyboard.press("Escape")
await page.getByRole("button", { name: /Add Expense/ }).first().click()
await page.getByPlaceholder("e.g. Monthly shop rent").fill("Diesel for the generator")
await page.getByPlaceholder("0.00").fill("1500.50")
await page.getByRole("dialog").getByRole("button", { name: "Add Expense" }).click()
await T("Expense added").waitFor({ timeout: 15000 })
let exps = (await A("GET", "/expenses?per_page=100")).data
const diesel = exps.find((e) => e.description === "Diesel for the generator")
assert.ok(diesel, "recorded on the server")
assert.equal(diesel.amount, "1500.50")
await page.locator("table").getByText("Diesel for the generator").first().waitFor({ timeout: 10000 })
await page.locator("table tbody tr").first().getByRole("button").first().click()
await page.getByPlaceholder("0.00").fill("1700")
await page.getByRole("dialog").getByRole("button", { name: "Save Changes" }).click()
await T("Expense updated").waitFor({ timeout: 15000 })
assert.equal((await A("GET", `/expenses/${diesel.id}`)).data.amount, "1700.00")
await page.locator("table tbody tr").first().getByRole("button").last().click()
await page.getByRole("button", { name: /^Delete$/ }).click()
await T("Expense deleted").waitFor({ timeout: 15000 })
exps = (await A("GET", "/expenses?per_page=100")).data
assert.ok(!exps.find((e) => e.id === diesel.id), "deleted on the server")

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
assert.deepEqual(failed, [], "no failing API calls: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: sales + credit + expenses browser flow passed (0 Supabase calls)")
