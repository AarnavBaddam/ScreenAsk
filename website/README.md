# ScreenAsk website

The download site, hosted on Vercel. Visitors download `ScreenAsk.dmg` from the site itself; they never
need access to this GitHub repository.

## How releases reach the site

Publishing (or editing) a GitHub release runs `.github/workflows/deploy-website.yml`. It:

1. Reads this repo's releases with the workflow's own token (works while the repo is private).
2. Takes the newest published, non-prerelease release that has a `ScreenAsk.dmg` asset.
3. Copies that DMG into the site at `/download/ScreenAsk.dmg` (and `/download/<tag>/ScreenAsk.dmg`).
4. Fills in the version, date, size, SHA-256 and release notes, writes `/latest.json`, and deploys to Vercel.

Changes under `website/` pushed to `main` also redeploy. You can run it by hand from the Actions tab
(**Deploy website › Run workflow**).

`/download` on the site starts the download.

## One-time setup for automatic deploys

1. Deploy once from your computer (below). That creates the Vercel project and `website/.vercel/project.json`,
   which holds `orgId` and `projectId`.
2. Create a token at <https://vercel.com/account/tokens>.
3. In GitHub: **Settings › Secrets and variables › Actions › Secrets**, add `VERCEL_TOKEN`, `VERCEL_ORG_ID` and
   `VERCEL_PROJECT_ID`.

Don't connect this repository in Vercel's Git integration: Vercel's own builders can't read the releases.
The GitHub workflow builds the site and uploads the result.

## Working on the site

```sh
cd website
npm run build      # needs the GitHub CLI signed in (gh auth login)
npm run preview    # build, then serve dist/ locally
npm run deploy     # build and deploy to production (vercel login first)
```

Source is in `src/` (`index.html`, `styles.css`, `main.js`). `{{PLACEHOLDERS}}` in `index.html` are filled by
`scripts/build.mjs`. `dist/` is generated; don't edit it.
