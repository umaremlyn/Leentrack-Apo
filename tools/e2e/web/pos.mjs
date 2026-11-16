// The web point of sale (API mode) in a real browser against the real PHP API: the SERVER prices every sale.
import { createRequire } from "node:module"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const email = `pos-${Date.now()}@example.test`
const password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }
const call = async (method, path, body, tok, bid) => (await fetch(API + path, { method, headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) })).json()

await call("POST", "/auth/register", { email, password, full_name: "Pos Owner", business_name: "Pos Shop", business_type: "retail", currency: "NGN" })
const login = (await call("POST", "/auth/login", { email, password })).data
const tok = login.access_token, bid = login.memberships[0].business_id
const A = (m, p, b) => call(m, p, b, tok, bid)
const soap = (await A("POST", "/products", { name: "Soap", selling_price: "100.00", cost_price: "60.00", stock_quantity: 5 })).data
const rice = (await A("POST", "/products", { name: "Rice", selling_price: "250.50", cost_price: "200.00", stock_quantity: 3 })).data
const vip = (await A("POST", "/customer-groups", { name: "VIP", discount_percentage: "10" })).data
const ada = (await A("POST", "/customers", { name: "Ada Obi", phone: "08031234567", group_id: vip.id })).data
const sales = async () => (await A("GET", "/sales?per_page=100")).data
const stock = async (id) => (await A("GET", "/products?per_page=200")).data.find((p) => p.id === id).stock_quantity

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1400, height: 900 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource|WebSocket/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }); console.error("screenshot: /tmp/lt-e2e-failure.png | url:", page.url(), "| text:", (await page.innerText("body")).slice(0, 300)) } catch {} ; console.error(e); process.exit(1) })

const tile = (name) => page.locator("button", { hasText: name }).filter({ has: page.locator("div.font-semibold", { hasText: name }) }).first()
const checkout = () => page.locator("button:visible", { hasText: /^Checkout/ }).first()
const finish = async () => { await page.getByRole("button", { name: "Done" }).click(); await page.waitForTimeout(500) }

step("sign in and open the till")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })
await page.goto(`${WEB}/pos`); await page.waitForLoadState("networkidle")
await tile("Soap").waitFor({ timeout: 20000 })

step("a cash sale: the receipt carries the SERVER's receipt number, stock drops on the server")
await tile("Soap").click(); await tile("Soap").click()
await checkout().click()
await page.getByRole("button", { name: "Complete Sale" }).click()
await page.getByText(/Sale saved/).waitFor({ timeout: 20000 })
// (the receipt preview is drawn as an image, so its text cannot be read: the server record is checked instead)
let s = await sales()
assert.equal(s.length, 1)
assert.equal(s[0].total_amount, "200.00")
assert.match(s[0].receipt_number, /^SALE-\d{8}-\d{6}$/, "the number was issued by the server")
assert.equal(await stock(soap.id), 3)
await finish()

step("a customer in a 10% group: the server applies the discount and the quoted total matches (no price_changed)")
await tile("Soap").click()
await page.locator("button:visible", { hasText: /Walk-in Customer|Select customer/i }).first().click()
await page.getByPlaceholder("Search customers...").fill("Ada")
await page.getByRole("option", { name: /Ada Obi/ }).click()
await checkout().click()
await page.getByRole("button", { name: "Complete Sale" }).click()
await page.getByText(/Sale saved/).waitFor({ timeout: 20000 })
s = await sales()
assert.equal(s.length, 2)
const second = s.find((x) => x.customer_name === "Ada Obi")
assert.equal(second.total_amount, "90.00", "100 less the 10% group discount, computed by the server")
assert.equal(await stock(soap.id), 2)
await finish()

step("a credit sale: nothing paid now, the customer owes the full amount")
await tile("Rice").click()
await page.locator("button:visible", { hasText: /Walk-in Customer|Select customer/i }).first().click().catch(() => {})
await page.getByPlaceholder("Search customers...").fill("Ada")
await page.getByRole("option", { name: /Ada Obi/ }).click()
await checkout().click()
await page.getByRole("dialog").getByText("Credit Sale", { exact: true }).click()
await page.getByRole("button", { name: "Record Credit Sale" }).click()
await page.getByText(/Credit sale recorded/).waitFor({ timeout: 20000 })
s = await sales()
const credit = s.find((x) => x.is_credit)
assert.ok(credit, "recorded as a credit sale")
assert.equal(credit.payment_status, "pending")
assert.equal(credit.total_amount, "225.45", "10% group discount on 250.50, computed by the server")
await finish()

step("a lost answer: the server records the sale but the browser never hears; pressing again does NOT sell twice")
const before = (await sales()).length
let swallowed = false
await page.route(`${API}/sales`, async (route) => {
  if (route.request().method() === "POST" && !swallowed) {
    swallowed = true
    await route.fetch()          // the server really processes it ...
    await route.abort("failed")  // ... but the answer is lost
  } else await route.continue()
})
await tile("Soap").click()
await checkout().click()
await page.getByRole("button", { name: "Complete Sale" }).click()
await page.getByText(/NOT recorded|No connection/).waitFor({ timeout: 15000 })
assert.equal((await sales()).length, before + 1, "the server DID record it")
await page.getByRole("button", { name: "Complete Sale" }).click()      // the cashier tries again
await page.getByText(/Sale saved/).waitFor({ timeout: 20000 })
assert.equal((await sales()).length, before + 1, "still exactly one sale: the retry was recognised")
await page.unroute(`${API}/sales`)
await finish()

step("a price change after the quote: the sale is refused, nothing is recorded, the cashier is told")
await page.reload(); await page.waitForLoadState("networkidle")
await tile("Rice").waitFor({ timeout: 20000 })
await tile("Rice").click()
await A("PATCH", `/products/${rice.id}`, { selling_price: "300.00" })      // someone changes the price while the cart is open
const n = (await sales()).length
await checkout().click()
await page.getByRole("button", { name: "Complete Sale" }).click()
await page.getByText(/Prices changed/).waitFor({ timeout: 15000 })
assert.equal((await sales()).length, n, "nothing was recorded")
await page.keyboard.press("Escape")

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
const expectedFailures = ["409 POST /sales"]
assert.deepEqual(failed, expectedFailures, "only the deliberate price-change refusal failed: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: POS browser flow passed (server-priced sales, 0 Supabase calls)")
