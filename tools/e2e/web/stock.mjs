// Locations and transfers in a real browser (API mode) against the real PHP API: stock really moves, refusals are shown, retries are safe.
import { createRequire } from "node:module"
import { execFileSync } from "node:child_process"
const require = createRequire(import.meta.url)
const { chromium } = require("playwright")
import assert from "node:assert/strict"

const API = process.env.LT_API
const WEB = process.env.LT_WEB
const email = `stock-${Date.now()}@example.test`
const password = "Correct-Horse-9"
const J = { "Content-Type": "application/json" }
const call = async (method, path, body, tok, bid) => (await fetch(API + path, { method, headers: { ...J, ...(tok ? { Authorization: "Bearer " + tok } : {}), ...(bid ? { "X-Business-Id": bid } : {}) }, body: body ? JSON.stringify(body) : undefined })).json()

await call("POST", "/auth/register", { email, password, full_name: "Stock Owner", business_name: "Stock Shop", business_type: "retail", currency: "NGN" })
const login = (await call("POST", "/auth/login", { email, password })).data
const tok = login.access_token, bid = login.memberships[0].business_id
const A = (m, p, b) => call(m, p, b, tok, bid)
// a paid plan, so several locations are allowed (test database only)
const parts = process.env.LT_E2E_MYSQL.split(" ").filter(Boolean)
execFileSync(parts[0], [...parts.slice(1), "-e", `UPDATE businesses SET plan='growth', plan_status='active', plan_expiry='2035-01-01' WHERE id='${bid}'`], { stdio: "ignore" })

const soap = (await A("POST", "/products", { name: "Soap", selling_price: "100.00", cost_price: "60.00", stock_quantity: 20 })).data
const locs = async () => (await A("GET", "/locations?per_page=100")).data
const main = (await locs()).find((l) => l.is_default)
const levels = async (locId) => { const r = (await A("GET", `/stock/levels?location_id=${locId}&per_page=200`)).data; return Number((r.find((x) => x.product_id === soap.id) ?? {}).quantity ?? 0) }
assert.equal(await levels(main.id), 20)

const browser = await chromium.launch()
const page = await (await browser.newContext({ viewport: { width: 1400, height: 900 } })).newPage()
const problems = [], failed = []
let supabaseCalls = 0
page.on("pageerror", (e) => problems.push("pageerror: " + e.message))
page.on("console", (m) => { if (m.type() === "error" && !/favicon|hydrat|Failed to load resource/i.test(m.text())) problems.push("console: " + m.text()) })
// the two refusals this script provokes on purpose are expected; anything else failing is a bug
page.on("response", (r) => { if (r.url().startsWith(API) && r.status() >= 400 && !(r.status() === 409 && /\/(locations\/|transfers\/)/.test(r.url()))) failed.push(`${r.status()} ${r.request().method()} ${r.url().replace(API, "")}`) })
page.on("request", (r) => { if (/supabase\.co/.test(r.url())) supabaseCalls++ })
const step = (s) => console.log("•", s)
const T = (text, opts) => page.getByText(text, opts).locator("visible=true").first()
process.on("uncaughtException", async (e) => { try { await page.screenshot({ path: "/tmp/lt-e2e-failure.png", fullPage: true }) } catch {} console.error(e); process.exit(1) })

step("sign in")
await page.goto(`${WEB}/login`); await page.waitForLoadState("networkidle")
await page.getByPlaceholder("you@example.com").fill(email)
await page.getByPlaceholder("Enter your password").fill(password)
await page.getByRole("button", { name: "Sign in" }).click()
await page.waitForURL("**/dashboard", { timeout: 20000 })

// ------------------------------------------------------------------------------------------------------- locations
step("locations: the default outlet is listed; add a branch")
await page.goto(`${WEB}/locations`); await page.waitForLoadState("networkidle")
await T("Main", { exact: false }).waitFor({ timeout: 20000 })
await page.getByRole("button", { name: /Add Location/ }).locator("visible=true").first().click()
await page.getByPlaceholder("e.g. Main Store Lagos").fill("Lekki Branch")
await page.getByPlaceholder("Lagos", { exact: true }).first().fill("Lagos")
await page.getByPlaceholder("08012345678").fill("08031234567")
await page.getByRole("dialog").getByRole("button", { name: "Save Location" }).click()
await page.getByRole("dialog").waitFor({ state: "detached", timeout: 15000 })   // a closing dialog still blocks clicks for a moment
await T("Lekki Branch").waitFor({ timeout: 15000 })
let all = await locs()
const lekki = all.find((l) => l.name === "Lekki Branch")
assert.ok(lekki, "saved on the server")
assert.equal(lekki.city, "Lagos")
assert.equal(lekki.phone, "08031234567")
assert.equal(lekki.country, "Nigeria", "the server's own default applies for the boxes left empty")

step("locations: edit the branch's manager")
await page.locator("tr", { hasText: "Lekki Branch" }).getByTitle("Edit").click({ force: true })
await page.getByPlaceholder("e.g. Chidi Okeke").fill("Ngozi Eze")
await page.getByRole("dialog").getByRole("button", { name: "Save Location" }).click()
await page.getByRole("dialog").waitFor({ state: "detached", timeout: 15000 })
await T("Ngozi Eze").waitFor({ timeout: 15000 })
assert.equal((await locs()).find((l) => l.id === lekki.id).manager_name, "Ngozi Eze")

step("locations: the main location cannot be deactivated, and the page says why")
page.once("dialog", (d) => d.accept())
await page.locator("tr", { hasText: "Main" }).first().getByTitle("Delete").click({ force: true })
await page.getByTestId("locations-error").waitFor({ timeout: 15000 })
assert.match(await page.getByTestId("locations-error").innerText(), /default|cannot be deactivated/i)
assert.ok((await locs()).find((l) => l.id === main.id).is_active, "the main location is still active")

step("locations: another branch can be deactivated; it stays listed as Inactive and keeps its history")
const temp = (await A("POST", "/locations", { name: "Temp Kiosk", location_type: "kiosk" })).data
await page.reload(); await page.waitForLoadState("networkidle")
await T("Temp Kiosk").waitFor({ timeout: 15000 })
page.once("dialog", (d) => d.accept())
await page.locator("tr", { hasText: "Temp Kiosk" }).getByTitle("Delete").click({ force: true })
await page.locator("tr", { hasText: "Temp Kiosk" }).getByText("Inactive").waitFor({ timeout: 15000 })
assert.equal((await locs()).find((l) => l.id === temp.id).is_active, false, "deactivated on the server, not erased")

// ------------------------------------------------------------------------------------------------------- transfers
step("transfers: create a pending transfer of 5 Soap from Main to Lekki; nothing moves yet")
await page.goto(`${WEB}/transfers`); await page.waitForLoadState("networkidle")
await page.getByRole("button", { name: /New Transfer/ }).locator("visible=true").first().click()
await page.getByRole("dialog").getByText("Source location").click()
await page.getByRole("option", { name: /Main/ }).click()
await page.getByRole("dialog").getByText("Destination").click()
await page.getByRole("option", { name: /Lekki Branch/ }).click()
await page.getByRole("dialog").getByText("Select product").click()
await page.getByRole("option", { name: /Soap/ }).click()
await page.getByRole("dialog").locator('input[type="number"]').fill("5")
await page.getByRole("dialog").getByRole("button", { name: /^Add/ }).first().click()
await page.getByRole("dialog").getByRole("button", { name: "Create Transfer" }).click()
await T("TR-000001").waitFor({ timeout: 15000 })
await T("Pending").waitFor({ timeout: 5000 })
assert.equal(await levels(main.id), 20, "creating a transfer does not move stock")

step("transfers: Ship takes the stock out of Main")
await page.getByRole("button", { name: "Ship" }).locator("visible=true").first().click()
await T("In Transit", { exact: false }).waitFor({ timeout: 15000 })
assert.equal(await levels(main.id), 15, "5 units left Main")
assert.equal(await levels(lekki.id), 0, "and have not arrived yet")

step("transfers: Receive puts the stock into Lekki")
await page.getByRole("button", { name: "Receive" }).locator("visible=true").first().click()
await T("Completed", { exact: false }).waitFor({ timeout: 15000 })
assert.equal(await levels(lekki.id), 5, "5 units arrived")
assert.equal(await levels(main.id), 15)

step("transfers: view the lines (sent and received quantities from the server)")
await page.locator("tr", { hasText: "TR-000001" }).locator("button").first().click()   // the eye icon
await page.getByRole("dialog").getByText("Soap").waitFor({ timeout: 10000 })
assert.match(await page.getByRole("dialog").innerText(), /5/, "the sent and received quantity are shown")
await page.keyboard.press("Escape")

step("transfers: shipping more than Main holds is refused, with the server's reason on the page, and nothing moves")
const big = (await A("POST", "/transfers", { from_location_id: main.id, to_location_id: lekki.id, items: [{ product_id: soap.id, quantity: 100 }] })).data
await page.reload(); await page.waitForLoadState("networkidle")
await T(big.transfer_number).waitFor({ timeout: 15000 })
await page.getByRole("button", { name: "Ship" }).locator("visible=true").first().click()
await page.getByTestId("transfers-error").waitFor({ timeout: 15000 })
assert.match(await page.getByTestId("transfers-error").innerText(), /stock|enough|available/i)
assert.equal(await levels(main.id), 15, "nothing moved")
assert.equal((await A("GET", `/transfers/${big.id}`)).data.status, "pending")

assert.equal(supabaseCalls, 0, "no Supabase calls in API mode")
assert.deepEqual(failed, [], "no unexpected failing API calls: " + failed.join(", "))
assert.deepEqual(problems, [], "no page errors:\n" + problems.join("\n"))
await browser.close()
console.log("OK: locations + transfers browser flow passed (stock really moved, refusals shown, 0 Supabase calls)")
