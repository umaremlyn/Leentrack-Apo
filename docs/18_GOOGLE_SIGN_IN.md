# 18 — Sign in / sign up with Google

**Status:** built and tested on staging with real signature checking, but **not yet tried with a real Google account**: that needs the Google client ids below, which only the owner can create. Until `GOOGLE_CLIENT_IDS` is set, the server answers `503 google_not_configured` and both apps hide the button (`GET /auth/providers` tells them).

## How it works
1. The app (Google's own sign-in on the phone) or the website (Google's button) gets a signed **ID token** from Google.
2. The app/website sends only that token to `POST /auth/google`. No e-mail or name is trusted from the client.
3. The server verifies it itself: RS256 signature against Google's published keys (cached, refreshed at most once a minute), issuer, **audience = our client ids**, expiry, and that Google has **verified** the e-mail.
4. Then:
   - a known Google account (`sub`) signs in to its user;
   - an existing LeenTrack account with the same e-mail is **linked** (Google just proved the e-mail is theirs). If that account's e-mail was never verified, its password is replaced and its sessions ended first, so nobody can pre-register someone else's address and keep access;
   - a new person gets a verified account and a business named after them (changeable); the first-run screen then asks what kind of business it is.
5. Google-only accounts have no password; "Forgot password" still lets them set one.

## What the owner has to do (about 10 minutes)
1. Go to <https://console.cloud.google.com/>, create or pick a project (e.g. "LeenTrack").
2. **APIs & Services → OAuth consent screen**: user type *External*, app name *LeenTrack*, your support e-mail, authorised domain `leenc0.com`. Keep the default scopes (`openid`, `email`, `profile`). Press **Publish app** (while it is in "Testing" only the test users you list can sign in).
3. **Credentials → Create credentials → OAuth client ID → Web application**
   - Authorised JavaScript origins: `https://leentrack.leenc0.com` and the address of the live website (and `http://localhost:3000` if developers test locally). No redirect URI is needed.
   - Copy the **Client ID** (ends in `.apps.googleusercontent.com`).
4. **Credentials → Create credentials → OAuth client ID → Android**
   - Package name: `com.leentrack.leentrack`
   - SHA-1 certificate fingerprint of the key the APK is signed with. The test APKs built so far are signed with the build machine's debug key: `19:A1:2C:2A:81:DA:F4:8B:8C:06:7F:D1:BF:13:F3:F4:A9:A3:13:ED`.
   - **Before publishing to the Play Store use a proper release key** and register its SHA-1 too; if the debug key changes (a new build machine), Google sign-in on the phone stops working until the new SHA-1 is added.
   - Nothing from this client needs to be copied anywhere.
5. On the server, add the **web** client id to `leentrack.env` (the Android app uses it as its "server client id", so it is the audience of every token):
   ```
   GOOGLE_CLIENT_IDS=1234567890-abc.apps.googleusercontent.com
   ```
   More than one id may be listed, comma separated. No restart is needed (the file is read on every request).
6. Check: `https://<api>/api/v1/auth/providers` should now say `"google":{"enabled":true,"client_id":"…"}`; the login screens then show **Continue with Google**.

## If it does not work
| Symptom | Cause |
|---|---|
| Button not shown | `GOOGLE_CLIENT_IDS` empty/misspelt (`/auth/providers` says `enabled:false`), or the app is offline |
| 401 `invalid_google_token`, `reason: audience` | the client id in `GOOGLE_CLIENT_IDS` is not the web client id the app/site used |
| 401 …`reason: signature` / `unknown_key` | token not from Google, or the key list could not be refreshed |
| 401 …`reason: expired` | phone clock far wrong |
| 403 `google_email_unverified` | that Google account has not verified its e-mail |
| Phone: "Google sign-in did not work on this phone (DEVELOPER_ERROR / 10)" | Android client's package name or SHA-1 does not match the installed APK |
| Website: Google popup says "origin not allowed" | add the site's address under Authorised JavaScript origins |

## Tests
`backend/tests/Integration/GoogleAuthTest.php` (11 tests: signing, audience, issuer, expiry, alg none/HS256, unverified e-mail, linking, pre-registration takeover, pending deletion, switched-off server, purge) with every guard proven by deliberately breaking it; `apps/flutter/test/features/app_flow_test.dart` (hidden when off, signs in, cancel, refusals); `tools/e2e/web/google.mjs` (real browser, real server, real RS256 signing, Google's script stubbed).
