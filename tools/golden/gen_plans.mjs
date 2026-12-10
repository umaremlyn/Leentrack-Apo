// Golden vectors for plans: the limits, premium features and grace hours of the LIVE site, EXTRACTED FROM ITS SOURCE TEXT (not retyped) and evaluated.
// Usage: TRACK_DIR=/path/to/Track node tools/golden/gen_plans.mjs > backend/tests/Golden/plans.json
import fs from "node:fs"
import path from "node:path"

const track = process.env.TRACK_DIR
if (!track) { console.error("Set TRACK_DIR"); process.exit(2) }
const src = fs.readFileSync(path.join(track, "lib/plan-limits.ts"), "utf8")
const grab = (re, what) => { const m = src.match(re); if (!m) { console.error("cannot find " + what); process.exit(3) } return m[1] }
const limits = new Function("Infinity", "return " + grab(/export const PLAN_LIMITS\s*=\s*(\{[\s\S]*?\n\})\n/, "PLAN_LIMITS"))(Infinity)
const premium = new Function("return " + grab(/export const PREMIUM_FEATURES\s*=\s*(\{[\s\S]*?\n\})\n/, "PREMIUM_FEATURES").replace(/\/\/[^\n]*/g, ""))()
const grace = new Function("return " + grab(/export const GRACE_HOURS[^=]*=\s*(\{[^}]*\})/, "GRACE_HOURS"))()
const out = { source: "lib/plan-limits.ts", limits: {}, premium, grace_hours: grace }
for (const [res, byPlan] of Object.entries(limits)) out.limits[res] = Object.fromEntries(Object.entries(byPlan).map(([p, v]) => [p, v === Infinity ? "inf" : v]))
console.log(JSON.stringify(out, null, 1))
