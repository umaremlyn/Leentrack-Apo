# Runbook — importing the old system's data (cutover & rollback)

**Status: tooling built and tested on SYNTHETIC fixtures only (Session 39). It has never seen a real export. Nothing here may be run against production without the owner's explicit written go-ahead, and nothing in this repo connects to Supabase or Vercel.**

## What the owner must supply (read-only, produced by the owner)
One folder with a `manifest.json` and one `<table>.ndjson` per table (one JSON object per line):
`auth_users, profiles, businesses, staff, locations, categories, customer_groups, customers, suppliers, expense_categories, products, sales, sale_items, debt_repayments, expenses, loyalty_settings, business_branding, loyalty_ledger (needs its `seq`), sale_edits, purchase_orders, purchase_order_items, location_transfers, transfer_items, billing_history`.
`manifest.json`: `{"exported_at":"…","tables":{"sales":{"file":"sales.ndjson","rows":123,"sha256":"…"}, …}}` (row counts and SHA-256 come from the export itself; the tool refuses to run if a file does not match).
Tables *not imported by this tool* (listed by `plan`, and they block a PASS if present in the export): work orders/measurements, supplier payments, stock alert settings, audit logs, user sessions, avatars.

## Steps (rehearse on a staging MySQL first — never directly on production)
```bash
cd backend
php bin/data-migrate.php plan      /path/to/export          # what will / will not be imported; verifies files against the manifest
php bin/data-migrate.php dry-run   /path/to/export          # runs everything, reports, then rolls all of it back
php bin/data-migrate.php import    /path/to/export --confirm-db=<target db name>
php bin/data-migrate.php reconcile /path/to/export --run=<run id printed by import>
```
1. Read the `dry-run` report: every reject has a reason and its source row is kept in `migration_rejects`; warnings are counted by code.
2. Fix the cause in the source or have the owner **waive** a table's rejects explicitly: `php bin/data-migrate.php waive --run=<id> --table=<t> --reason="…"`.
3. `reconcile` re-reads the source files itself and compares: row counts (`source = imported + rejected + skipped`), money totals in minor units, stock, open customer credit, account counts, referential checks. **Verdict is PASS only when every check matches, no reject is unwaived and no table is missing/unsupported.** On fixture data the report says so and proves nothing about real accounts.
4. Re-running `import` is safe (idempotent upsert on preserved ids).

## Rollback
`php bin/data-migrate.php rollback --run=<id> --confirm-db=<name>` deletes exactly the rows that run wrote (tracked in `migration_imported`). A row that something created *after* the import depends on is **kept and listed**, never force-deleted. Accounts/sales made by users after cutover are never touched.

## Not built / not promised
Delta (second-pass) import with deletion detection; tailoring/work orders, supplier payments, audit logs, avatar files; billing cycle (the old table has none — stored as `monthly` and reported as `cycle_unknown_defaulted_to_monthly`); invoice URLs; verification that real GoTrue password hashes verify in PHP (only a locally generated `$2y$` hash is tested). Profit parity against the original `computeProfit` (06 §5.5) is not part of this tool yet.
