# Contributing to WS Commander

Thank you for your interest in contributing to **WS Commander**! All issues, feature requests, and pull requests are tracked publicly on [GitHub](https://github.com/wsagency/wscommander).

This page is the short version: the workflow, the rules every change must keep, and the pull request checklist. The commands and step-by-step recipes are in the **[Developer Contributor Guide](dev-docs/contributing-guide.md)**.

## What You Can Contribute

- **Bug fixes and features** in the macOS app (`Sources/`).
- **Tests**: Core unit tests, AppKit smoke lanes, and the shell tests for the `wsc` launcher.
- **CLI and MCP improvements**: the `wsc` launcher, the local automation API, and its MCP tools.
- **Documentation and website updates**: `README.md`, `dev-docs/`, `marketing-web/`, and `design-web/`.

New here? Issues labeled [`good first issue`](https://github.com/wsagency/wscommander/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) are a good place to start.

## Workflow

1. **Search existing issues** or open a new [Bug Report / Feature Request](https://github.com/wsagency/wscommander/issues/new/choose) before starting larger work so we can align on scope.
2. **Fork or branch** from `main` using a descriptive branch name (`feat/...`, `fix/...`, `docs/...`).
3. **Build, change, and test** by following the [guide](dev-docs/contributing-guide.md). You need macOS 13.0+ and Xcode; no Apple Developer account and no third-party packages.
4. **Commit** with an imperative subject line that says what the change does (`Add …`, `Fix …`, `Make …`).
5. **Keep PRs focused** and reference the corresponding issue (`Closes #123`) using the PR template.

## Where to Look

| I want to… | Read |
|---|---|
| Set up Xcode, build without a signing identity, and run the app | [Set up your environment](dev-docs/contributing-guide.md#1-set-up-your-environment) |
| Understand which folder does what | [Tour of the codebase](dev-docs/contributing-guide.md#2-tour-of-the-codebase) |
| Find the existing mechanism before adding a new one | [Reuse before you add](dev-docs/contributing-guide.md#3-reuse-before-you-add) |
| Add a built-in command, with its shortcut and translation | [Add a built-in command](dev-docs/contributing-guide.md#add-a-built-in-command) |
| Add or change a local MCP tool | [Add or update a local MCP tool](dev-docs/contributing-guide.md#add-or-update-a-local-mcp-tool) |
| Write a Core test, or run one test class | [Write and run Core unit tests](dev-docs/contributing-guide.md#write-and-run-core-unit-tests) |
| Run the AppKit smoke without touching my own settings | [Run the AppKit smoke tests safely](dev-docs/contributing-guide.md#run-the-appkit-smoke-tests-safely) |
| Change the `wsc` launcher or the agent guard files | [Verify `wsc guard` payload parity](dev-docs/contributing-guide.md#verify-wsc-guard-payload-parity) |
| Change `wscommander.com` or the design system site | [Change the websites](dev-docs/contributing-guide.md#change-the-websites) |
| Inspect the automation socket, the audit log, or app logs | [Debugging](dev-docs/contributing-guide.md#5-debugging) |
| Run everything before I push | [Run every check before you push](dev-docs/contributing-guide.md#6-run-every-check-before-you-push) |
| Translate WS Commander into another language | [TRANSLATING.md](TRANSLATING.md) |

Deeper background: [architecture](dev-docs/architecture.md), [automation API reference](dev-docs/automation-api.md), [decision records](dev-docs/decisions/), and the [glossary](CONTEXT.md).

## Ground Rules

These hold for every change. The guide explains how to check each one.

- **Zero third-party dependencies.** No Swift packages and no new npm packages. WS Commander is pure Swift 5, AppKit, and Darwin system APIs.
- **Core stays headless.** `Sources/WscommanderCore/` never imports `AppKit` and gets no new `String(localized:)` calls. UI belongs in `Sources/WscommanderApp/`.
- **Reuse the existing mechanisms.** Commands go through the command registry, file changes through the operation queue, and automation through the method catalog. Do not build a parallel path.
- **Every user-facing string is localized.** Use `String(localized:)` and add both Croatian (`hr`) and German (`de`) translations to `Sources/WscommanderApp/Localizable.xcstrings` (see [TRANSLATING.md](TRANSLATING.md) and run `python3 Scripts/l10n-check.py --check --status`).
- **Every new command is classified for automation** in `AutomationCommandPolicy`, and a default key binding must not conflict with an existing one.
- **The agent guard copies match.** The payloads embedded in `Sources/wsc/wsc` stay byte-identical to `Scripts/agent-guard/`.
- **Tests never touch a real home folder.** Core tests use temporary directories; the AppKit smoke runs in its own isolated home.
- **No secrets and no build output in Git.** Never commit signing keys, credentials, `.wrangler/` directories, or `build/` outputs.
- **One public repository.** Pull requests target `main` of `wsagency/wscommander`. Maintainers push public commits and release tags to the `github` remote only.

## Pull Request Checklist

- [ ] The PR does one thing, links its issue (`Closes #123`), and fills in the PR template.
- [ ] `WscommanderCoreTests` passes locally. New Core behavior has a test.
- [ ] For changes under `Sources/WscommanderApp/`: the AppKit smoke passes through `verify-home-safety.sh`, and the PR says which run you did.
- [ ] For changes to `wsc`, `wsc-mcp`, or `Scripts/agent-guard/`: the tests in `Tests/wsc/` pass.
- [ ] For changes to `marketing-web/` or `design-web/`: `npx astro check` and `npm run build` finish with zero errors, and `package.json` has no new dependencies.
- [ ] `Sources/WscommanderCore/` is still `AppKit`-free.
- [ ] New UI strings are localized with Croatian (`hr`) and German (`de`) entries (`python3 Scripts/l10n-check.py --check`), and new controls have accessibility labels.
- [ ] New commands and MCP tools are documented where the guide says.
- [ ] For changes to Help or user-guide text: you edited `docs/guide/*.md` following [`docs/STYLE_GUIDE.md`](docs/STYLE_GUIDE.md), ran `node Scripts/sync-docs.mjs`, and committed the regenerated files (`node Scripts/sync-docs.mjs --check` passes).
- [ ] `git status` shows only files you meant to change: no `build/`, `.wrangler/`, keys, or credentials.
- [ ] GitHub Actions is green on the pull request.

## Questions and Security

Ask questions about a change on its issue or pull request. To add or update translations, follow [TRANSLATING.md](TRANSLATING.md). If the guide is wrong or unclear, that is a bug: please open an issue or fix it in your PR.

Please report security vulnerabilities privately as described in [SECURITY.md](SECURITY.md) rather than in a public issue.

## License

By contributing to WS Commander, you agree that your contributions will be licensed under the [MIT License](LICENSE).

The MIT License covers the source code only. The WS Commander name, the WS monogram and WS Agency logos, and all app icons are reserved brand assets under [TRADEMARK.md](TRADEMARK.md). Contributing does not grant you any rights in them, and a fork you distribute must use its own name, logos, and app icons.
