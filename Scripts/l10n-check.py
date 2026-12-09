#!/usr/bin/env python3
"""Localization status and validation for WS Commander's String Catalogs.

    python3 Scripts/l10n-check.py --status          completion table for every locale
    python3 Scripts/l10n-check.py --check           validate; exits 1 on any problem
    python3 Scripts/l10n-check.py --check --status  both (what CI runs)

Python 3 standard library only. See TRANSLATING.md for the translation workflow.
"""

import argparse
import json
import re
import sys
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent.parent / "Sources" / "WscommanderApp"
CATALOGS = ("Localizable.xcstrings", "InfoPlist.xcstrings")

# Shipped locales must be 100% translated. Every other locale found in the catalogs is a
# community locale: it may be partial, but what it does translate is validated the same way.
# Keep in sync with `shippedLocales` in Tests/WscommanderCoreTests/LocalizationCatalogTests.swift.
SHIPPED_LOCALES = ("hr", "de")

# Cardinal plural categories each language must provide (CLDR). Languages not listed here
# only need "other"; extra CLDR categories (for example "many" in French) are always allowed.
CLDR_CATEGORIES = {"zero", "one", "two", "few", "many", "other"}
PLURAL_CATEGORIES = {
    "ar": {"zero", "one", "two", "few", "many", "other"},
    "bs": {"one", "few", "other"},
    "cs": {"one", "few", "many", "other"},
    "da": {"one", "other"},
    "de": {"one", "other"},
    "el": {"one", "other"},
    "en": {"one", "other"},
    "es": {"one", "other"},
    "fi": {"one", "other"},
    "fr": {"one", "other"},
    "hr": {"one", "few", "other"},
    "hu": {"one", "other"},
    "it": {"one", "other"},
    "nb": {"one", "other"},
    "nl": {"one", "other"},
    "pl": {"one", "few", "many", "other"},
    "pt": {"one", "other"},
    "ro": {"one", "few", "other"},
    "ru": {"one", "few", "many", "other"},
    "sk": {"one", "few", "many", "other"},
    "sl": {"one", "two", "few", "other"},
    "sr": {"one", "few", "other"},
    "sv": {"one", "other"},
    "tr": {"one", "other"},
    "uk": {"one", "few", "many", "other"},
}

# Localizable.xcstrings keeps one entry per line so translation diffs stay reviewable. Saving it
# from Xcode's String Catalog editor rewrites every entry across a dozen lines; reject that.
SINGLE_LINE_CATALOG = "Localizable.xcstrings"
MAX_LINES_PER_KEY = 3

APP_SHORTCUTS = "AppShortcuts.strings"
APPLICATION_NAME = "${applicationName}"
MAX_REPORTED = 40

SPECIFIER = re.compile(
    r"%%|%(?:([0-9]+)\$)?[-+#0 ]*(?:[0-9]+|\*)?(?:\.[0-9]+|\.\*)?((?:hh|h|ll|l|z|t|j)?[@diuoxXfFeEgGaAcsp])"
)
STRINGS_PAIR = re.compile(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')


def load_catalog(path, warnings):
    """Parses one .xcstrings file; raises ValueError when it is not a usable String Catalog."""

    def pairs(items):
        seen = set()
        for key, _ in items:
            if key in seen:
                warnings.append(f"{path.name}: duplicate key {key!r} (the last occurrence wins)")
            seen.add(key)
        return dict(items)

    try:
        text = path.read_text(encoding="utf-8")
        catalog = json.loads(text, object_pairs_hook=pairs)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"{path.name}: cannot be parsed as JSON: {error}") from error
    if not isinstance(catalog, dict) or not isinstance(catalog.get("strings"), dict) \
            or not isinstance(catalog.get("sourceLanguage"), str):
        raise ValueError(f'{path.name}: expected an object with "sourceLanguage" and "strings"')
    for key, entry in catalog["strings"].items():
        localizations = entry.get("localizations", {}) if isinstance(entry, dict) else None
        if not isinstance(localizations, dict) or not all(isinstance(value, dict) for value in localizations.values()):
            raise ValueError(f'{path.name}: entry {key!r} has a malformed "localizations" object')
    catalog["lineCount"] = text.count("\n")
    return catalog


def string_units(node):
    """Yields every stringUnit of a localization, including plural variations and substitutions."""
    if isinstance(node, dict):
        for key, child in node.items():
            if key == "stringUnit" and isinstance(child, dict):
                yield child
            else:
                yield from string_units(child)


def is_translated(localization):
    units = list(string_units(localization))
    return bool(units) and all(
        unit.get("state") == "translated" and isinstance(unit.get("value"), str) for unit in units
    )


def string_values(localization):
    """Format strings of a localization, with each %#@name@ expanded to its substitution's argument."""
    substitutions = localization.get("substitutions", {})
    main = {key: value for key, value in localization.items() if key != "substitutions"}
    values = [unit["value"] for unit in string_units(main) if isinstance(unit.get("value"), str)]
    for name, substitution in substitutions.items():
        argument = f"%{substitution.get('argNum')}${substitution.get('formatSpecifier')}"
        values = [value.replace(f"%#@{name}@", argument) for value in values]
    return values


def arguments(text):
    """Sorted (position, conversion) pairs, so "%2$lld of %1$@" equals "%@ ... %lld" only if the types line up."""
    found, implicit = [], 0
    for match in SPECIFIER.finditer(text):
        if match.group(0) == "%%":
            continue
        if match.group(1):
            position = int(match.group(1))
        else:
            implicit += 1
            position = implicit
        found.append((position, match.group(2)))
    return sorted(found)


def describe(pairs):
    return " ".join(f"%{position}${conversion}" for position, conversion in pairs) or "(none)"


def plural_groups(localization):
    """Plural category sets used by a localization, at the top level and inside substitutions."""
    nodes = [localization, *localization.get("substitutions", {}).values()]
    return [
        set(node["variations"]["plural"])
        for node in nodes
        if isinstance(node, dict) and isinstance(node.get("variations", {}).get("plural"), dict)
    ]


def required_categories(locale):
    return PLURAL_CATEGORIES.get(locale) or PLURAL_CATEGORIES.get(re.split(r"[-_]", locale)[0]) or {"other"}


def check_catalog(name, catalog, problems):
    source = catalog["sourceLanguage"]
    for key, entry in catalog["strings"].items():
        localizations = entry.get("localizations", {})
        source_localization = localizations.get(source, {})
        source_values = string_values(source_localization)
        expected = arguments(source_values[0] if source_values else key)
        counted = bool(plural_groups(source_localization)) or "(s)" in key or "count: %" in key
        for locale, localization in localizations.items():
            where = f"{name} [{locale}] {key!r}"
            for value in string_values(localization):
                if arguments(value) != expected:
                    problems.append(
                        f"{where}: format specifiers differ: expected {describe(expected)}, "
                        f"found {describe(arguments(value))} in {value!r}"
                    )
            groups = plural_groups(localization)
            for categories in groups:
                invalid = categories - CLDR_CATEGORIES
                missing = required_categories(locale) - categories
                if invalid:
                    problems.append(f"{where}: unknown plural categories: {', '.join(sorted(invalid))}")
                if missing:
                    problems.append(f"{where}: missing plural categories: {', '.join(sorted(missing))}")
            if locale in SHIPPED_LOCALES and counted and not groups:
                problems.append(f"{where}: counts items and needs plural variations")
        for locale in SHIPPED_LOCALES:
            if not is_translated(localizations.get(locale)):
                problems.append(f"{name} [{locale}] {key!r}: missing or untranslated (shipped locales must be complete)")
    if name == SINGLE_LINE_CATALOG and catalog["lineCount"] > MAX_LINES_PER_KEY * len(catalog["strings"]):
        problems.append(
            f"{name}: {catalog['lineCount']} lines for {len(catalog['strings'])} keys. The catalog was reformatted "
            "(probably saved from Xcode); restore it and add translations as single-line entries (see TRANSLATING.md)"
        )


def check_app_shortcuts(problems):
    def phrases(locale):
        path = APP_DIR / f"{locale}.lproj" / APP_SHORTCUTS
        try:
            return dict(STRINGS_PAIR.findall(path.read_text(encoding="utf-8"))) if path.is_file() else None
        except UnicodeDecodeError:
            problems.append(f"{locale}.lproj/{APP_SHORTCUTS}: must be saved as UTF-8")
            return {}

    source = phrases("en") or {}
    present = {path.parent.name[: -len(".lproj")] for path in APP_DIR.glob(f"*.lproj/{APP_SHORTCUTS}")}
    for locale in sorted(present | set(SHIPPED_LOCALES)):
        translated = phrases(locale)
        where = f"{locale}.lproj/{APP_SHORTCUTS}"
        if translated is None:
            problems.append(f"{where}: missing (shipped locales must translate the App Shortcuts phrases)")
            continue
        if set(translated) != set(source):
            problems.append(f"{where}: keys must be exactly the phrases in en.lproj/{APP_SHORTCUTS}")
        for key, value in translated.items():
            if APPLICATION_NAME not in value:
                problems.append(f"{where}: {key!r} must keep the {APPLICATION_NAME} placeholder")


def print_status(catalogs):
    source = next(iter(catalogs.values()))["sourceLanguage"]
    locales = {locale for catalog in catalogs.values() for entry in catalog["strings"].values()
               for locale in entry.get("localizations", {})}
    locales = [source, *sorted(locales - {source})]
    header = ["Locale", "Role", *(name.split(".")[0] for name in catalogs), "Translated", "Total", "Complete"]
    rows = []
    for locale in locales:
        counts = []
        for catalog in catalogs.values():
            entries = [entry.get("localizations", {}).get(locale) for entry in catalog["strings"].values()]
            # The source language needs no explicit entry: the key itself is the source string.
            counts.append(sum(1 for item in entries if (locale == source and item is None) or is_translated(item)))
        totals = [len(catalog["strings"]) for catalog in catalogs.values()]
        role = "source" if locale == source else "shipped" if locale in SHIPPED_LOCALES else "community"
        rows.append([
            locale, role, *(f"{count}/{total}" for count, total in zip(counts, totals)),
            str(sum(counts)), str(sum(totals)), f"{100 * sum(counts) / max(sum(totals), 1):.1f}%",
        ])
    widths = [max(len(row[column]) for row in [header, *rows]) for column in range(len(header))]
    for row in [header, ["-" * width for width in widths], *rows]:
        cells = [cell.ljust(width) if column < 2 else cell.rjust(width)
                 for column, (cell, width) in enumerate(zip(row, widths))]
        print("  ".join(cells).rstrip())


def main():
    parser = argparse.ArgumentParser(description="WS Commander localization status and validation.")
    parser.add_argument("--status", action="store_true", help="print translation completion for every locale")
    parser.add_argument("--check", action="store_true",
                        help="exit non-zero on malformed JSON, incomplete shipped locales, "
                             "mismatched format specifiers, or invalid plural categories")
    options = parser.parse_args()

    warnings, problems, catalogs = [], [], {}
    for name in CATALOGS:
        try:
            catalogs[name] = load_catalog(APP_DIR / name, warnings)
        except ValueError as error:
            print(f"error: {error}", file=sys.stderr)
            return 1

    if options.status or not options.check:
        print_status(catalogs)
    if options.check:
        for name, catalog in catalogs.items():
            check_catalog(name, catalog, problems)
        check_app_shortcuts(problems)
        if options.status:
            print()
        for warning in warnings:
            print(f"warning: {warning}")
        for problem in problems[:MAX_REPORTED]:
            print(f"error: {problem}")
        if len(problems) > MAX_REPORTED:
            print(f"error: ... and {len(problems) - MAX_REPORTED} more")
        if problems:
            print(f"l10n check failed: {len(problems)} problem(s).")
            return 1
        shipped = ", ".join(SHIPPED_LOCALES)
        print(f"l10n check passed: shipped locales ({shipped}) are complete; "
              "format specifiers and plural categories are consistent in every locale.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
