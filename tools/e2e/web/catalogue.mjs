// Categories and customers pages in a real browser (API mode) against the real PHP API.
import { createRequire } from "node:module"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const email = `cat-${Date.now()}@example.test`
const password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }

const post = async (path, body, tok, bid) => {
  const r = await fetch(API + path, { method: "POST", headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: JSON.stringify(body) })
  return r.json()
}
const get = async (path, tok, bid) => (await fetch(API + path, { headers: { Authorization: "Bearer " + tok, "X-Business-Id": bid } })).json()

await post("/auth/register", { email, password, full_name: "Cat Owner", business_name: "Cat Shop", business_type: "retail", currency: "NGN" })
const login = (await post("/auth/login", { email, password })).data
const tok = login.access_token, bid = login.memberships[0].business_id

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }); console.error("screenshot: /tmp/lt-e2e-failure.png | url:", page.url(), "| text:", (await page.innerText("body")).slice(0, 300)) } catch {} ; console.error(e); process.exit(1) })

step("sign in")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })

// ----------------------------------------------------------------------------------------------- categories
step("categories: add one through the dialog")
await page.goto(`${WEB}/categories`); await page.waitForLoadState("networkidle")
await page.getByRole("button", { name: /Add Category/ }).first().click()
await page.getByPlaceholder("e.g. Electronics, Clothing, Food").fill("Drinks")
await page.getByPlaceholder("Optional description for this category").fill("Cold things")
await page.getByRole("button", { name: "Save Category" }).click()
await page.getByText("Drinks").first().waitFor({ timeout: 15000 })

step("categories: a product in it is counted after a reload")
const cats = (await get("/categories", tok, bid)).data
const drinks = cats.find((c) => c.name === "Drinks")
assert.ok(drinks, "category exists on the server")
const prod = (await post("/products", { name: "Cola", selling_price: "50.00", cost_price: "30.00", stock_quantity: 10, category_id: drinks.id }, tok, bid)).data
await page.reload(); await page.waitForLoadState("networkidle")
await page.getByText("Drinks").first().waitFor({ timeout: 15000 })
assert.match(await page.locator("body").innerText(), /1\s*product/i, "the page shows one product in the category")

step("categories: delete keeps the product, now uncategorised")
page.once("dialog", (d) => d.accept())
await page.locator('button[title="Delete"]:visible').first().click()
await page.waitForFunction(() => !document.body.innerText.includes("Cold things"), null, { timeout: 15000 })
const left = (await get("/products", tok, bid)).data.find((p) => p.id === prod.id)
assert.ok(left, "the product still exists")
assert.equal(left.category_id, null, "and is uncategorised")

// ----------------------------------------------------------------------------------------------- customers
step("customers: create a group, then a customer in it")
await page.goto(`${WEB}/customers`); await page.waitForLoadState("networkidle")
await page.getByRole("button", { name: /New Group/ }).click()
await page.getByPlaceholder("e.g. VIP Customers").fill("VIP")
await page.getByPlaceholder("0").first().fill("10")
await page.getByRole("button", { name: "Create Group" }).click()
await page.waitForTimeout(800)
await page.getByRole("button", { name: /Add Customer/ }).first().click()
await page.getByPlaceholder("e.g. Amara Okafor").fill("Ada Obi")
await page.getByPlaceholder("e.g. 08012345678").fill("08031234567")
await page.getByPlaceholder("customer@email.com").fill("ada@example.test")
await page.getByRole("combobox").filter({ hasText: /Select a group/ }).click()
await page.getByRole("option", { name: /VIP/ }).click()
await page.getByRole("button", { name: "Save Customer" }).click()
await page.locator("table").getByText("Ada Obi").first().waitFor({ timeout: 15000 })
const server = (await get("/customers", tok, bid)).data.find((c) => c.name === "Ada Obi")
assert.ok(server, "customer exists on the server")
assert.equal(server.group?.name, "VIP", "in the group")

step("customers: a sale made online shows in the details dialog with the group discount applied by the server")
const sale = await post("/sales", { client_operation_id: crypto.randomUUID(), customer_id: server.id, items: [{ product_id: prod.id, quantity: 2 }], payment: { mode: "full", method: "cash", amount: "100" } }, tok, bid)
assert.equal(sale.data.total_amount ?? sale.data.sale?.total_amount, "90.00", "10% group discount applied by the server")
await page.reload(); await page.waitForLoadState("networkidle")
await page.locator('[title="View details"]:visible').first().click()
await page.getByText("₦90.00").first().waitFor({ timeout: 15000 })   // total spent, server figure
await page.getByText("Purchase History").click()
await page.getByText(/SALE-\d{8}-\d+/).first().waitFor({ timeout: 15000 })
await page.getByText("Loyalty", { exact: true }).click()
await page.keyboard.press("Escape")

step("customers: edit")
await page.locator('[title="Edit"]:visible').first().click()
await page.getByPlaceholder("e.g. Amara Okafor").fill("Ada Obi-Eze")
await page.getByRole("button", { name: "Save Customer" }).click()
await page.locator("table").getByText("Ada Obi-Eze").first().waitFor({ timeout: 15000 })

step("customers: delete (archive) keeps the sale history on the server")
page.once("dialog", (d) => d.accept())
await page.locator('[title="Delete"]:visible').first().click()
await page.waitForFunction(() => !document.body.innerText.includes("Ada Obi-Eze"), null, { timeout: 15000 })
const sales = (await get("/sales", tok, bid)).data
assert.ok(sales.some((s) => s.customer_name?.startsWith("Ada")), "the sale still names the customer")

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
assert.deepEqual(failed, [], "no failing API calls: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: categories + customers browser flow passed (0 Supabase calls)")
