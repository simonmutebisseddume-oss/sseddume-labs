# Sseddume Labs: setup guide (build 0.7)

The step-by-step GitHub sheet (which file goes where, in what order) is the "Sseddume Labs: GitHub direction sheet" document.

## What is new in 0.7: TUKOLE-level security (read this first)
Full list in `SECURITY.md`. In short: the server now decides who may do what, checks every record a phone uploads, throttles logins, enforces licences and phone limits, and no secret key is needed anywhere.

### Upgrade steps (existing shops keep everything: shop code, usernames, passwords, permissions, records)
1. **Supabase > SQL Editor > New query**: paste all of `server/01_secure_backend.sql` > **Run**. (Safe to run twice. It migrates your v0.6 shops automatically and locks the old open tables.)
2. Set the **installer password** (long and private). Run this with your own password:
   `update sl.config set installer_hash = extensions.crypt('PUT-A-LONG-NEW-PASSWORD-HERE', extensions.gen_salt('bf', 12)) where id = 'MAIN';`
3. Your old shops already have a licence called `MIG-<SHOP CODE>` (PRO_6 plan, 10 workers, 12 phones). New shops need one: `insert into sl.licenses (license_key, plan) values ('SSL-S01', 'STARTER_3');`
4. Supabase dashboard: **delete the Edge Function `team-admin`** and the secret `ACTIVATION_CODE`; under Authentication > Providers > Email switch **off** "Allow new users to sign up".
5. GitHub: check the secret `SUPABASE_ANON_KEY` is the **publishable / anon** key (the build now stops with an error if it is a secret key). Upload this whole project over the old one, wait for the green build, install the new APK **over** the old app (do not uninstall).
6. On each phone, log in once **with internet** (shop code + username + password as before). This creates the secure session. Until then the phone keeps working and keeps its unsent changes.

Do step 1 and 5 close together: an old 0.6 app cannot sync after step 1 (its changes wait safely on the phone until it is updated to 0.7).

### New screens
* **More > Phones and licence** (owner): licence, plan, expiry, worker/phone limits, the phones using seats, remove a lost phone.
* **Owner forgot password** (welcome and login screens): licence key + installer password + new password.
* **Change my password** now really changes the cloud password (in 0.6 it only changed it on that phone).
* **New shop / connect to cloud** now ask for the **licence key** and **installer password** instead of the old activation code.
* A banner and paused selling appear if the licence is suspended or expired.

### Notes
* Passwords: at least 6 characters; easy ones (123456, password, the username) are refused.
* Luganda and Kiswahili screens show the new security messages in English until translated.
* Keep the SQL (`server/`) file for your records; the old `02_team_admin.ts` is gone on purpose.

## Updating from an earlier build (no data loss)
1. Unzip this project and upload **all of its contents** to the same repo on `main` (Add file > Upload files), overwriting the old files. Keep the same repo and the same four secrets.
2. Wait for **Actions > Build Android APK** to turn green, then download `sseddume-labs-apk`.
3. Install the new APK **over** the old app. Do not uninstall. The database upgrades itself (new tables for suppliers); existing products, stock, sales, orders and expenses stay.

## The scanner fix is now built in
The camera failure ("Attempt to invoke virtual method ... on a null object reference") was R8 renaming the camera/barcode library classes in release builds. `tool/patch_android.py` now writes the keep rules (`mobile_scanner`, `mlkit`, `camerax`) and wires them into every build automatically, and it turns code shrinking off. **You no longer need to add any keep rules by hand.** If you added a `proguard-rules.pro` or edited the workflow yourself, uploading this version simply replaces it with the same rules.
The build stops with a clear error if the rules or the camera permission are missing, so a broken scanner cannot be shipped by accident.

## If a build fails
Open the failed run in **Actions**. A step named **"Show the real error"** now appears at the bottom and prints the exact cause in a few lines. Send Claude a screenshot of that step.

## What is new in 0.6: cloud sync
- **Every phone of a shop shares the same data** (products, stock, sales, credit, orders, expenses...) through Supabase. Workers log in with **shop code + username + password** on their own phones. Everything still works offline and catches up when the internet returns.
- Set-up steps are in the "Sseddume Labs: Supabase and go-live guide" document. The server files are in the `server/` folder of this zip (`01_setup.sql`, `02_team_admin.ts`).
- Two GitHub secrets switch cloud mode on: `SUPABASE_URL` and `SUPABASE_ANON_KEY` (put your project's **publishable key** in the second one). Without them the app builds as a phone-only app, exactly as before.
- Owner: Settings > **Connect shop to the cloud** uploads everything already on the phone. More > Team creates worker accounts in the cloud (passwords 6+ characters).
- A cloud icon on the Sell screen shows whether everything is saved; More shows the details.
- Database upgrades itself to version 5 on install (your data stays).

## What was new in 0.5
- **Scan to add stock** (Products > the box icon): scan an item, enter quantity, cost, optional supplier and expiry, save, scan the next one. A code that is not yet in the shop offers **Create new product** (the code is linked, so no label is needed) or **Link to a product**.
- **Label queue** (Products > the QR icon): products wait here to be printed together, with optional price on the label. Stock-in and new products without a code add themselves to the queue. Filter **No label yet** shows what still needs a QR code.
- **Expiry dates** on stock, with an "expired or expiring soon" list, product tags and a warning when selling.
- **Close cash drawer** (More): starting cash + cash in - cash out, count the drawer, and the difference is recorded.
- **Per-worker permissions** (More > Team > tap a worker > Permissions).
- **Sell screen:** today's numbers for owner/managers, low-stock banner with Restock, quick amount buttons (10 g, 50 g, 100 g...), **Sell now (cash)** in one tap, Receipts list with Print (57 mm receipt printer or PDF) and WhatsApp.
- **Credit due dates** and an Overdue list; **owner setting** to block selling more than the stock shows.
- **Report as PDF** to send on WhatsApp; **OLED black** and **High contrast** themes; **Kiswahili** language.
- Database upgrades itself to version 4 on install (your data stays).

## What was new in 0.4 (build fix: the Android build file no longer uses the removed proguard-android.txt)
- **QR labels, printed or sent as a PDF.** Products > tap a product > **Print labels** (or the QR icon at the top for all products). Choose how many labels, **QR code** or **Barcode**, then:
  - **Send PDF (WhatsApp)** opens the phone's share sheet. Pick WhatsApp (or email, Drive...) and send the PDF to any phone, shop or cyber cafe that has a printer.
  - **Print** opens the phone's own print screen (printer, or Save as PDF).
- Print on A4 sticker paper (27 labels per page) and cut along the grey lines. QR is the default because it scans fastest and best from small, scratched or curved stickers. The 13-digit number is printed beside it so a worker can type it if a label is damaged.
- The product screen now shows the QR code on screen too.

## What was new in 0.3
- Themes: Phone setting / Light / Dark, plus six colours (More > Settings > Appearance). Each phone keeps its own choice.
- Suppliers: add suppliers, record stock bought on credit or paid now (cash / MoMo / Airtel / bank), pay suppliers later, see what you owe. Cash paid to suppliers now reduces "Cash in minus cash out" in Reports.
- Tap any sale in Reports to see its receipt and send it again on WhatsApp (also works for cancelled sales).
- Stock History for each product (who added, sold, cancelled or counted it).
- Edit a customer's name, phone and credit limit. "Send reorder list" on WhatsApp from Reports.
- Fixes: a crash when a worker closed Settings, stale search/report results, duplicate units.

## Known limits
- Phone-only (not connected) shops keep data on that phone only; uninstalling erases it. Connect the shop to the cloud for shared data and backup.
- Not built yet: live MTN/Airtel collection, Windows version.
- The Luganda text is a first draft and needs a native speaker's review (`lib/core/strings.dart`).
