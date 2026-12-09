# Homebrew Cask for WS Commander

This folder is the source of the `ws-commander` Homebrew cask. It mirrors the layout of a Homebrew tap, so publishing is a copy:

| File | Purpose |
|---|---|
| [`Casks/ws-commander.rb`](Casks/ws-commander.rb) | The cask: installs the notarized universal ZIP from GitHub Releases, links `wsc` into Homebrew's `bin`, and declares `livecheck` and `zap`. |
| [`audit_exceptions/github_prerelease_allowlist.json`](audit_exceptions/github_prerelease_allowlist.json) | Tells `brew audit --online` that this cask tracks GitHub pre-releases, which is how every `1.0.x` Beta is published. |

## Status

- **Tap ([`wsagency/homebrew-tap`](https://github.com/wsagency/homebrew-tap)):** the tap exists, but the cask has **not been published to it yet**. Until the steps under [Publish to the tap](#publish-to-the-tap) are done, `brew install --cask wsagency/tap/ws-commander` reports that the cask is unavailable.
- **Official cask (`brew install --cask ws-commander` from `homebrew/homebrew-cask`):** planned, not submitted. See [Submit to homebrew/homebrew-cask](#submit-to-homebrewhomebrew-cask) for what has to be true first.

## Install from the tap

```sh
brew install --cask wsagency/tap/ws-commander
```

This installs `WS Commander.app` into `/Applications` and links `wsc` to `$(brew --prefix)/bin/wsc`, so `wsc` and `wsc mcp` work without a manual `ln -s`. It requires macOS 13 Ventura or later.

- **Already installed by hand?** Homebrew refuses to overwrite an existing `/Applications/WS Commander.app`. Add `--adopt` to take over an existing copy that is identical to the one being installed, or move it to the Trash first.
- **Updates:** WS Commander updates itself (**Check for Updates…**), so the cask declares `auto_updates true` and a plain `brew upgrade` leaves it alone. Use `brew upgrade --cask --greedy ws-commander` to upgrade through Homebrew.
- **Uninstall:** `brew uninstall --cask ws-commander` quits the app and removes it and the `wsc` link. Add `--zap` to also move its settings to the Trash:
  - `~/Library/Application Support/Wscommander` (settings, workspace, hotlist, recent servers, archiver definitions, the automation socket)
  - `~/Library/Preferences/io.wsagency.Wscommander.plist`
  - `~/Library/Caches/io.wsagency.Wscommander`, `~/Library/HTTPStorages/io.wsagency.Wscommander`, `~/Library/WebKit/io.wsagency.Wscommander`
  - `~/Library/Saved Application State/io.wsagency.Wscommander.savedState`

  `--zap` does not touch anything shared with other software: Keychain passwords for remote profiles, `~/.ssh/known_hosts`, or agent guards installed with `wsc guard install` (`~/.claude/settings.json`, Codex rules).

## Update the cask for a release

After the release ZIP and `SHA256SUMS.txt` are uploaded (see the runbook in [`AGENTS.md`](../../AGENTS.md)):

```sh
Scripts/update-homebrew-cask.sh --version 1.0.16 --sha256 <sha256 of the ZIP> --dry-run   # preview
Scripts/update-homebrew-cask.sh --version 1.0.16 --sha256 <sha256 of the ZIP>
sh Tests/packaging/test-update-homebrew-cask.sh
```

The script rewrites only the `version` and `sha256` lines; the download URL is derived from the version. The test also fails when the cask and `marketing-web/src/data/site.ts` disagree on version, SHA-256, or download URL, so the cask cannot be forgotten in a version bump. Then [publish to the tap](#publish-to-the-tap).

## Publish to the tap

```sh
git clone git@github.com:wsagency/homebrew-tap.git
cp -R packaging/homebrew/Casks packaging/homebrew/audit_exceptions homebrew-tap/
git -C homebrew-tap add Casks audit_exceptions
git -C homebrew-tap commit -m "ws-commander 1.0.15"
git -C homebrew-tap push
```

Then check the published cask on a Mac. Current Homebrew loads casks only from a tap, not from a file path, so `audit`, `livecheck`, and `install` need the tap; `brew style` also accepts a file.

```sh
brew update
brew style wsagency/tap
brew audit --cask --strict --online wsagency/tap/ws-commander
brew livecheck --cask wsagency/tap/ws-commander
brew install --cask wsagency/tap/ws-commander   # add --adopt if the app is already in /Applications
wsc --version
brew uninstall --cask ws-commander
```

`brew style packaging/homebrew/Casks/ws-commander.rb` checks the file before publishing. Run it from a checkout whose path has no dot-folder (not from a `.wt/` worktree): RuboCop does not apply the cask rules below hidden folders and reports a spurious `Style/FrozenStringLiteralComment` instead.

## Submit to homebrew/homebrew-cask

The official repository would make `brew install --cask ws-commander` work without a tap. `brew audit --new --cask` currently rejects the cask for reasons outside this file (checked on 2026-12-09 against Homebrew 7.0.19):

- **Notability:** the GitHub repository needs at least 30 forks, 30 watchers, or 75 stars. Homebrew triples these thresholds when the pull request author owns the repository.
- **Age:** the GitHub repository must be at least 30 days old (`wsagency/wscommander` was created on 2026-12-03).
- **Pre-releases:** every `1.0.x` build is a GitHub pre-release. The official repository accepts that only through its own pre-release allowlist; publishing a release that is not marked as a pre-release avoids the question.

When those hold:

1. Read [Acceptable Casks](https://docs.brew.sh/Acceptable-Casks) and prepare a contribution checkout as described in [How to Open a Homebrew Pull Request](https://docs.brew.sh/How-To-Open-a-Homebrew-Pull-Request).
2. Copy `Casks/ws-commander.rb` to `Casks/w/ws-commander.rb` in that `homebrew/homebrew-cask` checkout.
3. Run the checks from [Adding Software to Homebrew](https://docs.brew.sh/Adding-Software-to-Homebrew):
   ```sh
   HOMEBREW_NO_INSTALL_FROM_API=1 brew install --cask ws-commander
   brew uninstall --cask ws-commander
   brew audit --new --cask ws-commander
   brew style --fix --cask ws-commander
   ```
4. Commit, push, and open the pull request as that guide describes.

Once the official cask is accepted, Homebrew's own automation bumps it from `livecheck`; keep the tap copy in sync or retire it.
