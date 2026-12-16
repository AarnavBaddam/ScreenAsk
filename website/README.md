# ScreenAsk website

The download site, hosted on Firebase Hosting. Visitors download `ScreenAsk.dmg` from the site itself; they never
need access to this GitHub repository.

## How releases reach the site

Publishing (or editing) a GitHub release runs `.github/workflows/deploy-website.yml`. It:

1. Reads this repo's releases with the workflow's own token (works while the repo is private).
2. Takes the newest published, non-prerelease release that has a `ScreenAsk.dmg` asset.
3. Copies that DMG into the site at `/download/ScreenAsk.dmg` (and `/download/<tag>/ScreenAsk.dmg`).
4. Fills in the version, date, size, SHA-256 and release notes, writes `/latest.json`, and deploys.

Changes under `website/` pushed to `main` also redeploy. You can run it by hand from the Actions tab
(**Deploy website › Run workflow**).

Links to share: `https://<project-id>.web.app/` and `https://<project-id>.web.app/download` (starts the download).

## One-time setup

1. Create a Firebase project at <https://console.firebase.google.com> (the free Spark plan is enough).
   Note its **project ID**.
2. In the Firebase console: **Project settings › Service accounts › Generate new private key**. A JSON file downloads.
3. In GitHub: **Settings › Secrets and variables › Actions**
   - **Secrets** tab: new secret `FIREBASE_SERVICE_ACCOUNT`, paste the whole JSON file.
   - **Variables** tab: new variable `FIREBASE_PROJECT_ID`, the project ID.
4. Run **Deploy website** from the Actions tab, or publish a release.

Then delete the downloaded JSON key from your computer.

## Working on the site

```sh
cd website
npm run build      # needs the GitHub CLI signed in (gh auth login)
npm run preview    # build, then serve dist/ locally
npm run deploy     # build and deploy from your machine (firebase login first; set the project ID in .firebaserc)
```

Source is in `src/` (`index.html`, `styles.css`, `main.js`). `{{PLACEHOLDERS}}` in `index.html` are filled by
`scripts/build.mjs`. `dist/` is generated; don't edit it.
