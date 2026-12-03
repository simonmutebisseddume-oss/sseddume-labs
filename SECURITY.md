# Sseddume Labs 0.7: security (TUKOLE level)

Sseddume Labs now uses the same security design as TUKOLE v10. Everything below is enforced **on the server**,
not in the phone, so a worker with a modified phone or app still cannot do it.

| TUKOLE v10 feature | In Sseddume Labs 0.7 |
|---|---|
| Private database schema, public key can read nothing | Schema `sl`. The app calls only the `sl_*` functions. Old open tables are locked. |
| Roles/permissions decided only by the server | Role and permissions come from the database on every call (`sl.auth`). A phone cannot grant itself anything. |
| One owner per shop, role cannot be changed | Database index + trigger: exactly one owner; the owner can never be demoted; nobody can be promoted to owner. |
| Passwords hashed on the server (bcrypt), never sent down | `sl.accounts.password_hash`. People lists never contain passwords. |
| Password policy | 6 to 72 characters; common passwords (123456, password...) and the username itself are refused. |
| Opaque session token, stored hashed, 30-day sliding expiry | Token is random 256-bit; only its SHA-256 is stored. Password change / reset / switch-off ends the sessions. |
| Login throttling + timing equalisation | 6 wrong tries per person and 40 per shop per 15 minutes; unknown shop/user looks identical to a wrong password. |
| Installer master password (throttled) | Needed to activate a shop or recover an owner. 8 wrong tries per licence, 30 overall, per 15 minutes. |
| Licences: status, expiry, worker limit, phone limit | `sl.licenses`. Suspended/expired = upload blocked, selling paused in the app. STARTER_3 (2 workers, 3 phones), PRO_6 (5 workers, 6 phones). |
| Device seats, owner can remove a phone | More > Phones and licence (owner). Removing a phone signs it out. |
| Owner recovery | "Owner forgot password" (licence key + installer password). Signs out the old owner sessions. |
| Per-event authorisation and validation | `sl.check_record`: every uploaded record is checked for table, permission, shape, size, number ranges, and history rules (below). |
| Actor must match the session | Records carry a person; a worker can only write in their own name (or a colleague's offline work they were entitled to make; never the owner's name). The server also stores who really uploaded each record. |
| Forged events rejected, phone rebuilds from server | Refused records are reported ("server refused N changes") and the phone re-downloads the true data. |
| Money data hidden from workers without permission | Expenses, cash shifts and supplier tables are never sent to people without the matching permission. |
| One writer per shop (ordering) | Advisory lock per shop, so sync cursors never skip rows. |
| Service key never in the app | The Edge Function `team-admin` and `ACTIVATION_CODE` are retired. The GitHub build **fails** if `SUPABASE_ANON_KEY` holds a secret key. |
| Strict front end (CSP, escaping) | Not applicable to a native app. Instead (Android): backup disabled, plain-http disabled, release signing. |

## History rules the server enforces
* Sales can only change from `done` to `void`, only with the *void sale* permission, and never back.
* Sale items, stock moves, payments, credit ledgers, supplier ledgers, order payments, cash shifts and the audit log are **append-only**: once saved they can never be edited or deleted (an identical re-send is fine).
* Stock moves must match their kind (a sale takes stock out, a stock-in puts it in) and the person's permission (sell / void / stock in / adjust).
* Deleting is allowed only for: expenses (*delete data*), product units and codes (*edit products*), settings (owner).
* A phone with a wrong clock cannot make a change that wins forever (times are capped at "now + 1 minute").
* Shop settings (name, rounding, oversell block, opening float) are owner-only.

## Honest limits
* Like TUKOLE: cost prices exist in the local data of any phone that can sell. The screens hide them from workers, but a determined worker with a rooted phone could read them. Money-moving actions are what the server protects.
* Offline logins: a phone without internet lets people in with their remembered password for **14 days** after the server last confirmed the account; after that one online login is needed. A worker you switch off can still open the app on a phone that stays offline until the next sync (up to that limit), but nothing they do can be uploaded.
* Live updates now arrive within about 20 seconds (polling) instead of instantly.
* Two phones selling the last unit offline can oversell (same as before).
* Records refused by the server stay visible on the phone that made them until the phone re-downloads (it does this automatically right after the refusal).
* Turn on Supabase daily backups (Project > Database > Backups).
