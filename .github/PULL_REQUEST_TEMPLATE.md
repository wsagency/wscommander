## Summary

<!-- Briefly describe what this pull request changes and why. -->

## Linked Issue

Closes #

## Key Changes

-

## Verification Checklist

- [ ] `WscommanderCoreTests` passed locally (`xcodebuild` / `xcrun xctest`)
- [ ] AppKit smoke checks (`WscommanderAppSmoke`) or shell tests (`Tests/wsc/test-wsc*.sh`, `Tests/wsc/test-direct-copy.pl`) passed where relevant
- [ ] `Sources/WscommanderCore/` remains strictly `AppKit`-free and free of `String(localized:)`
- [ ] Any new user-facing UI strings in `Sources/WscommanderApp/` use `String(localized:)` and have matching Croatian (`hr`) and German (`de`) entries in `Sources/WscommanderApp/Localizable.xcstrings` (`python3 Scripts/l10n-check.py --check`)
- [ ] Website builds (`marketing-web` / `design-web`) ran cleanly if docs or site files changed
