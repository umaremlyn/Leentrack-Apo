# 17 — LeenTrack staging on the Leenco server (Oracle Cloud)

Set up 2026-11-27. **Staging only** — no customer data, no production DNS or Vercel/Supabase changes.

| Item | Value |
|---|---|
| API | https://track-api.leenc0.com/api/v1 (DNS A record -> the Leenco server, set in Vercel DNS) |
| Reserved for the web app | leentrack.leenc0.com (A record exists; nothing served yet) |
| Site slot | `/srv/sites/leentrack` created with `add-site leentrack track-api.leenc0.com --template php --webroot backend/public --db` |
| Isolation | own Linux user `app_leentrack`, own PHP-FPM pool/socket (open_basedir = site folder), own MySQL DB+user. leenflow untouched. |
| Layout | `releases/<utc>-<sha>/backend` (+ `leentrack.env` symlink), `current` -> live release, `shared/` = `leentrack.env` (600), `storage/`, `logs/`, `.db-credentials` |
| Config | `shared/leentrack.env`: APP_ENV=staging, MAIL_DRIVER=file (no SMTP yet), no Paystack key, CORS = https://leentrack.leenc0.com |
| Cron | `/etc/cron.d/leentrack`: housekeeping (:07/:37), low-stock-alert (hourly), expire-plans (every 10 min), plan-reminders and auto-renew (every 30 min), purge-accounts 02:15, reconcile 03:30; log `shared/logs/cron.log` |
| TLS | Let's Encrypt via certbot (auto-renew) |

## Deploy a new version
```
cd /srv/sites/leentrack/src && sudo -u app_leentrack git pull --ff-only
REL=releases/$(date -u +%Y%m%d%H%M%S)-$(sudo -u app_leentrack git -C src rev-parse --short HEAD)
sudo -u app_leentrack mkdir -p $REL && sudo -u app_leentrack bash -c "cd src && git archive HEAD backend | tar -x -C ../$REL"
sudo -u app_leentrack bash -c "rm -rf $REL/backend/storage && ln -s ../../../shared/storage $REL/backend/storage && ln -s ../../shared/leentrack.env $REL/leentrack.env"
sudo -u app_leentrack php $REL/backend/bin/migrate.php up      # then bin/doctor.php
ln -sfn /srv/sites/leentrack/$REL /srv/sites/leentrack/current   # rollback = point it at the previous release
```
Verified after setup: doctor "No problems found", 16/16 migrations, `/api/v1/health` -> db ok, CORS preflight OK, `/.env`, `/leentrack.env`, `/backend/.env.example` -> 403, `composer.json`/`app/` -> 404.
