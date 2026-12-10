# TeleMux landing site

Static landing page for TeleMux: the tour video, the release APK with its version and checksum, and link previews for messengers and social networks. No framework and no npm dependencies; Node 18+ is enough.

## Layout

- `src/` - page sources. Values like `{{VERSION}}` and `{{SITE_URL}}` are filled in at build time.
- `release.json` - metadata of the published APK (version, build, size, SHA-256, date).
- `scripts/sync-release.mjs` - copies the current release APK into `src/downloads/` and rewrites `release.json`.
- `scripts/build.mjs` - copies `src/` to `dist/` and fills in the tokens. Fails on an unknown token.
- `scripts/serve.mjs` - local preview of `dist/` on http://localhost:4173.

## Local preview

```sh
node site/scripts/build.mjs
node site/scripts/serve.mjs
```

## Publishing a new app version

1. Build the release APK so that `releases/telemux-<version>+<build>-release.apk` exists (version from `pubspec.yaml`).
2. Run `node site/scripts/sync-release.mjs`. It replaces the old APK in `src/downloads/` and updates `release.json`.
3. Commit `site/src/downloads/` and `site/release.json`; Vercel redeploys on push.

## Vercel setup

1. Import the repository in Vercel and set Root Directory to `site`.
2. Build settings come from `vercel.json` (build command, `dist` output, headers); leave Framework Preset as "Other".
3. Optional: set the `SITE_URL` environment variable (for example `https://telemux.example`) when a custom domain is used. Without it the build uses `VERCEL_PROJECT_PRODUCTION_URL`. Link previews need absolute URLs, so this value ends up in `og:image`, the canonical link and the sitemap.

After the first deploy, check the preview cards with the Telegram bot `@WebpageBot`, the Facebook Sharing Debugger and a draft post on X.

## Notes

- The APK (about 57 MB) and the video (about 14 MB) are stored in git directly. GitHub warns about files over 50 MB but accepts them up to 100 MB.
- The page loads nothing from third parties: fonts are self-hosted and the CSP allows only `'self'`.
- Screenshots and the video show made-up servers and data only.
