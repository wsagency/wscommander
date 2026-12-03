# WS Commander Repository Guide

Read [`CONTEXT.md`](CONTEXT.md) for the domain glossary and architecture terminology, and [`README.md`](README.md) for product features, build/test commands, automation API details, and CLI usage.

## Key Commands

- Build & test macOS app:
  ```bash
  xcodebuild -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' test
  ```
- Build static marketing site:
  ```bash
  cd marketing-web && npm ci && npm run build
  ```
- Build static design system site:
  ```bash
  cd design-web && npm ci && npm run build
  ```

## Where your changes appear

- `Sources/`, `Tests/`, `Wscommander.xcodeproj/`, `Scripts/` → Native macOS application (`WS Commander.app`), shipped as Universal Binary Apple-notarized archives via GitHub Releases on `https://github.com/wsagency/wscommander/releases`.
- `marketing-web/` → Marketing website at `https://wscommander.com` (Cloudflare Worker `wscommander-marketing`; `www.wscommander.com` 301-redirects to the apex domain preserving path and query string). Deployed automatically on push to `main` via [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml).
- `design-web/` → Design System website at `https://design.wscommander.com` (Cloudflare Worker `wscommander-design`, serving `/tokens.css`, contrast matrix, and accessible component specimens). Deployed automatically on push to `main` via [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml).
- `CHANGELOG.md` → Versioned release history for the macOS app and platform milestones.
