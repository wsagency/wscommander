# Translating WS Commander

WS Commander is translated by pull request. This guide covers adding a new language, improving an existing one, and checking your work before you open the PR.

| Locale | Status |
| --- | --- |
| English (`en`) | Source language |
| Croatian (`hr`), German (`de`) | Shipped: always 100% complete, enforced by CI |
| Any other locale | Community: may be partial, untranslated text falls back to English |

Run `python3 Scripts/l10n-check.py --status` at any time to see how complete each locale is.

## 1. Coordinate first

Open a [Translation issue](https://github.com/wsagency/wscommander/issues/new?template=translation.yml) (or comment on the existing one for your language) so two people do not translate the same language in parallel. Then fork the repository and branch from `main`, for example `l10n/fr`.

Partial translations are welcome. Start with the menus and the main window, open a PR, and continue in follow-up PRs.

## 2. Files you edit

All three live in `Sources/WscommanderApp/`:

| File | Contains |
| --- | --- |
| `Localizable.xcstrings` | Every string in the app (about 2,000 keys) |
| `InfoPlist.xcstrings` | Finder Services titles, copyright, and macOS privacy prompts (9 keys) |
| `<locale>.lproj/AppShortcuts.strings` | Two Siri / Shortcuts phrases |

Use the macOS locale code for your language: `fr`, `es`, `it`, `pl`, `cs`, `ja`, `zh-Hans`, `pt-BR`, and so on.

## 3. How the String Catalogs work

An `.xcstrings` file is JSON. Each key is the English source text, and each entry lists its translations per locale:

```json
"Move to Trash" : { "localizations" : { "hr" : { "stringUnit" : { "state" : "translated", "value" : "Premjesti u Smeće" } }, "de" : { "stringUnit" : { "state" : "translated", "value" : "In den Papierkorb legen" } } } },
```

There is usually no `en` entry because the key itself is the English text. Where an `en` entry exists (plurals, and the keys in `InfoPlist.xcstrings`), translate its `value`, not the key.

### Keep one entry per line

**Edit the catalogs as text. Do not save them from Xcode's String Catalog editor.** Xcode rewrites the whole file with one JSON token per line, which turns a 20-line translation diff into a 30,000-line one that nobody can review. `Scripts/l10n-check.py --check` rejects a reformatted catalog.

To add a translation, append your locale at the end of the entry's `localizations` object, on the same line, and leave everything else on the line untouched:

```diff
-    "Settings" : { "localizations" : { "hr" : { "stringUnit" : { "state" : "translated", "value" : "Postavke" } }, "de" : { "stringUnit" : { "state" : "translated", "value" : "Einstellungen" } } } },
+    "Settings" : { "localizations" : { "hr" : { "stringUnit" : { "state" : "translated", "value" : "Postavke" } }, "de" : { "stringUnit" : { "state" : "translated", "value" : "Einstellungen" } }, "fr" : { "stringUnit" : { "state" : "translated", "value" : "Réglages" } } } },
```

- Always set `"state" : "translated"`. Other states count as untranslated.
- A few entries are spread over several lines (they carry `"extractionState": "manual"`). Add your locale as one more block in the same style.
- Never rename, reorder, or delete keys, and do not touch other locales' text in a translation PR.
- Escape `"` as `\"` and a line break as `\n`, as JSON requires. Write accented and non-Latin characters directly (UTF-8), not as `\u` escapes.
- Before committing, run `git diff --stat`. You should see roughly one changed line per translated string.

## 4. Format specifiers

Placeholders are replaced at run time. Your translation must contain exactly the same placeholders as the English text, or the app shows garbage or crashes.

| Specifier | Replaced with |
| --- | --- |
| `%@` | Text, such as a file name or path |
| `%lld`, `%d`, `%u`, `%llu` | A whole number |
| `%lf` | A decimal number |
| `%%` | A literal percent sign |
| `%1$@`, `%2$lld`, … | The same, with an explicit argument position |

Rules:

- Keep every specifier with its exact letters. `%lld` must stay `%lld`, not `%d` or `%@`.
- To change the word order, use positional specifiers. The number is the argument's position in the English text:

  ```text
  English   SHA-256: %1$@ · %2$lld bytes read
  Allowed   %2$lld octets lus · SHA-256 : %1$@
  Wrong     SHA-256 : %2$@ · %1$lld octets lus      (the types of arguments 1 and 2 are swapped)
  ```

  If the English text uses `%@ … %lld` without numbers, `%1$` is the first specifier and `%2$` the second.
- Write a literal percent sign as `%%`, and mind your language's spacing: `%lld %%` is correct, `50 % der` is not, because `% d` is read as a specifier.
- Keep `\n` line breaks, leading and trailing spaces, and separators such as ` · ` exactly where the English text has them. Some strings are fragments that the app joins together (for example `" · %1$@"` or `" cancelled"`).
- Keep the single-character ellipsis `…` where the English text ends with it. It marks menu commands that open a dialog.

## 5. Plurals

Strings that count things need one form per plural category of your language. macOS follows the [CLDR plural rules](https://www.unicode.org/cldr/charts/latest/supplemental/language_plural_rules.html):

| Language | Categories |
| --- | --- |
| German, English, Spanish, French, Italian, Dutch, Portuguese, Swedish | `one`, `other` |
| Croatian, Serbian, Bosnian, Romanian | `one`, `few`, `other` |
| Polish, Czech, Slovak, Russian, Ukrainian | `one`, `few`, `many`, `other` |
| Slovenian | `one`, `two`, `few`, `other` |
| Arabic | `zero`, `one`, `two`, `few`, `many`, `other` |
| Japanese, Chinese, Korean | `other` |

A plural translation replaces the single `stringUnit` with `variations`:

```json
"%1$lld files" : { "localizations" : { "hr" : { "variations" : { "plural" : { "one" : { "stringUnit" : { "state" : "translated", "value" : "%1$lld datoteka" } }, "few" : { "stringUnit" : { "state" : "translated", "value" : "%1$lld datoteke" } }, "other" : { "stringUnit" : { "state" : "translated", "value" : "%1$lld datoteka" } } } } }, "de" : { "variations" : { "plural" : { "one" : { "stringUnit" : { "state" : "translated", "value" : "%1$lld Datei" } }, "other" : { "stringUnit" : { "state" : "translated", "value" : "%1$lld Dateien" } } } } } } },
```

- Provide plural variations wherever the `hr` or `de` entry has them. These are the keys that count items, including every key containing `(s)` or `count: %`.
- Every form keeps the same specifiers, including `one`. `one` is a grammatical category, not the number 1: in Croatian it also covers 21, 31, 101.
- `other` is always required, together with the categories listed above for your language. Further CLDR categories (for example `many` in French) are accepted; names outside `zero`, `one`, `two`, `few`, `many`, `other` are rejected.
- A few entries count two things at once and use `substitutions` with a `%#@name@` token in the main text and `%arg` in the plural forms. Copy the structure of the `de` entry, keep `argNum` and `formatSpecifier` unchanged, and translate only the `value` texts.

## 6. Terminology and text the app reads back

- Keep product and technology names: WS Commander, Lister, Finder, Spotlight, Quick Look, iCloud Drive, FTP, SFTP, SMB, MCP, SHA-256.
- Keep key names and shortcuts as printed on keyboards in your region: `F1`–`F12`, `Esc`, `Tab`. Do not translate `F5 Copy` into a different function key.
- Follow the wording macOS itself uses in your language for standard commands (Trash, Save, Cancel, Quit, Settings). Apple's localized macOS and the [Apple Style Guide](https://support.apple.com/guide/applestyleguide/welcome/web) are the reference.
- Use one term per concept throughout: pane, tab, folder, volume, archive, operation, queue. The shipped `hr` and `de` entries show how recurring terms were handled.
- Some prompts ask the user to type a literal word that the app compares in English. Keep that word and explain it if needed:

  | English text | Keep literally |
  | --- | --- |
  | `Recursive comparison? Type yes or no.` | `yes`, `no` |
  | `Choose combined or per-file output.` | `combined`, `per-file` |
  | `Format: base64, uue, or xxe.` | `base64`, `uue`, `xxe` |
  | `line:123 or offset:0x1000` | `line:`, `offset:` |
  | `archive:/path.zip!/inner`, `remote:<profile-id>:/path` | The whole pattern |

- Keep code-like text unchanged: file names (`known_hosts`), bundle IDs (`com.example.App`), wildcards (`*.txt`), mask tokens (`[N]`, `[C]`, `[E]`), and date patterns (`yyyy-MM-dd HH:mm:ss`).
- A few keys are lowercase lists of search keywords for the Settings search field (for example `logging level reset`). Translate them as keywords a user would type; keeping the English technical terms alongside is fine.
- macOS dialogs and menus have limited width. Prefer the shorter of two equally good translations, and check long labels in the running app (step 9).

## 7. `AppShortcuts.strings`

The phrases that Siri and the Shortcuts app recognize live outside the catalogs. Create `Sources/WscommanderApp/<locale>.lproj/AppShortcuts.strings`, saved as UTF-8, with both phrases from `en.lproj/AppShortcuts.strings`:

```text
"Open folder in ${applicationName}" = "Ordner in ${applicationName} öffnen";
"Get selected files from ${applicationName}" = "Ausgewählte Dateien aus ${applicationName} abrufen";
```

Keep the left-hand side in English and keep `${applicationName}` in every translation; macOS substitutes the app's name.

The catalogs need no project changes: a new locale in an `.xcstrings` file is built into the app automatically. `AppShortcuts.strings` does have to be registered in `Wscommander.xcodeproj/project.pbxproj`. If you are comfortable editing that file, mirror the four places where `de` appears (`knownRegions`, the `AppShortcuts.strings` variant group and its file reference, and `INFOPLIST_KEY_CFBundleLocalizations` in both app configurations). Otherwise leave it out and say so in the PR; a maintainer will add it.

## 8. Validate

```bash
python3 Scripts/l10n-check.py --check --status
```

The script needs only Python 3. It prints the completion table and exits non-zero when:

- a catalog is not valid JSON, or `Localizable.xcstrings` was reformatted;
- a shipped locale (`hr`, `de`) is missing a translation;
- any translation in any locale has different format specifiers than the English text;
- any plural translation uses an unknown category or lacks one your language requires;
- an `AppShortcuts.strings` file has the wrong phrases or lost `${applicationName}`.

```text
Locale  Role       Localizable  InfoPlist  Translated  Total  Complete
------  ---------  -----------  ---------  ----------  -----  --------
en      source       1976/1976        9/9        1985   1985    100.0%
de      shipped      1976/1976        9/9        1985   1985    100.0%
fr      community     412/1976        9/9         421   1985     21.2%
hr      shipped      1976/1976        9/9        1985   1985    100.0%
```

CI runs the same command on every pull request, followed by `LocalizationCatalogTests`. To run those tests yourself (requires Xcode):

```bash
xcodebuild build-for-testing -project Wscommander.xcodeproj -scheme Wscommander -destination 'platform=macOS' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
xcrun xctest -XCTest WscommanderCoreTests.LocalizationCatalogTests build/DerivedData/Build/Products/Debug/WscommanderCoreTests.xctest
```

## 9. Try it in the app

Build the app (the `xcodebuild` command above, or Run in Xcode), quit any running copy, and launch it in your language:

```bash
open -a "WS Commander" --args -AppleLanguages "(de)"
```

`open -a "WS Commander"` starts the installed copy. To start the build you just made, pass its path instead and set the region formats too:

```bash
open -na "build/DerivedData/Build/Products/Debug/WS Commander.app" --args -AppleLanguages "(de)" -AppleLocale de_DE
```

In Xcode, the same switch is **Product → Scheme → Edit Scheme… → Run → Options → App Language**.

Walk through the menus, Settings, the F5/F6 transfer dialogs, Find Files, and Batch Rename. Look for text that is cut off, overlaps, or still appears in English, and for counts that read wrong with 1, 2, and 5 items.

## 10. Open the pull request

- Title: `Add French (fr) translation` or `Improve German (de) translation`.
- Link the translation issue (`Closes #123`, or `Refs #123` for a partial translation).
- Paste the `--status` row for your locale, and mention how you tested it in the app.
- Keep the PR to translation files. Code changes and new English strings belong in separate PRs.

## Promoting a locale to shipped

When a community locale reaches 100% and has a maintainer willing to keep it there, a maintainer adds it to `SHIPPED_LOCALES` in `Scripts/l10n-check.py` and to `shippedLocales` in `Tests/WscommanderCoreTests/LocalizationCatalogTests.swift`. From then on CI requires every new string to be translated into it.

## Adding or changing English strings (developers)

A new `String(localized:)` call needs a catalog key with translations for every shipped locale (`hr` and `de`) in the same PR, or `LocalizationCatalogTests` and `l10n-check.py --check` fail. Community locales fall back to English until a translator catches up.
