# ScreenAsk license server

A Cloudflare Worker that records each copy's name and checks whether its license is active.
The app checks at launch and about once a day. Users see the check in setup and can turn it off in the menu
(**License Check**). Turning it off also turns off enforcement.

## What users are told

Setup says: ScreenAsk is licensed; it sends their name, a random ID for the Mac, and the app version
once a day; if the license ends, or the server can't be reached for 7 days, it stops answering;
they can turn the check off under License Check. Keep that text true if you change the behavior.

## Deploy (once)

Needs a Cloudflare account (free tier is enough) and Node.js.

```bash
cd server
npx wrangler login
npx wrangler kv namespace create LICENSES
```

Paste the printed `id` into `wrangler.toml` (replace the `id` that is there), then:

```bash
npx wrangler secret put ADMIN_TOKEN     # type a long random password; this is your dashboard login
npx wrangler deploy
```

Wrangler prints a URL like `https://screenask-license.<your-subdomain>.workers.dev`.

Put that URL into `Sources/License.swift` (`License.server`), rebuild with `./build.sh`, and only then
publish the DMG. Copies built with another URL check in with that server, not yours.

## Dashboard

Open `https://<your-worker-url>/admin`, paste the `ADMIN_TOKEN`, click **Load**.

- **Save date**: sets the expiry (end of that day, UTC). Set it to the date the customer has paid through.
- **Turn off / Turn on**: `Turn off` stops the copy at its next check (launch, or within a day).
- New copies get a 7-day trial automatically. Set a real expiry when they pay.

## Distributing

1. Customer downloads the DMG from the release and installs it.
2. On first launch they type their name at Welcome. The app registers with your server and gets the trial.
3. When they pay, open the dashboard and set **Save date** to the paid-through date.
4. For a non-payer, click **Turn off** (or let the expiry pass). Their copy stops answering within a day,
   or immediately after a launch.

The customer's own OpenAI key or Codex sign-in still bills them directly. Turning off ScreenAsk does not
touch their OpenAI account.

## Limits to know

- The check runs in the app, so someone who edits or rebuilds the app can remove it. This stops
  ordinary customers, not a determined one.
- Trials are free per new Mac ID. Someone can get a new trial by using a new ID (reinstall
  does not reset it, since the ID is stored in the app's preferences, but deleting those does).
- The dashboard lists all names. Protect the `ADMIN_TOKEN`; anyone with it can turn off every copy.
- Names are personal data. Tell customers how long you keep them and delete a record on request
  (the dashboard has no delete button yet). Remove both keys:
  `npx wrangler kv key delete --remote --binding LICENSES lic:<id>` and the same for `adm:<id>`.
