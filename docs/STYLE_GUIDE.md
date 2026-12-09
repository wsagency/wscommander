# WS Commander documentation style guide

This guide applies to every page a user reads: the user guide in `docs/guide/*.md` (which becomes the in-app Help window and `wscommander.com/docs`), the hand-written reference pages in `marketing-web/`, and the Markdown twins served to agents.

It combines three sources. Follow them when this guide is silent:

- [Google developer documentation style guide](https://developers.google.com/style) for voice, wording, and formatting.
- [Write the Docs guide](https://www.writethedocs.org/guide/) for the docs-as-code workflow.
- [Diátaxis](https://diataxis.fr/) for deciding what kind of page you are writing.

## Choose the kind of page (Diátaxis)

Every guide topic declares one `diataxis` value in its frontmatter. The value decides which sidebar group the topic appears in on the website, and it decides how you write the page.

| `diataxis` | The reader wants to | Write it as | Topics |
|---|---|---|---|
| `tutorials` | Learn by doing, for the first time | One guided path with a visible result at each step. No options, no detours. | Getting started |
| `how-to` | Finish a specific task | Steps toward a goal the reader already has. Name the goal in the heading. | Navigation, viewer and editor, transfers, archives and servers, search and rename, cleanup |
| `reference` | Look up a fact | Complete, consistent, and dry. Describe; do not teach. | Keyboard shortcuts, `wsc` CLI and MCP, REST API |
| `explanation` | Understand why something works the way it does | Background, trade-offs, and causes. | Troubleshooting, security model |

Do not mix kinds on one page. If a how-to needs three paragraphs of background, move the background to an explanation page and link to it.

## Voice and wording

- **Address the reader as "you".** Write "Press F5 to copy the selection", not "The user can press F5" or "We let you copy".
- **Use the present tense and the active voice.** Write "WS Commander stores passwords in the Keychain", not "Passwords will be stored".
- **Start steps with a verb.** "Open", "Press", "Select", "Run".
- **Keep sentences short.** One idea per sentence. If a sentence needs two commas and a slash, split it.
- **State conditions before instructions.** Write "To delete permanently, press Shift+F8", not "Press Shift+F8 to delete permanently" when the condition is what the reader scans for.
- **Describe what the product does, not how good it is.** Leave out "simply", "just", "easily", "cleanly", "seamlessly", and "blazing".
- **Give numbers with their unit and their limit.** "Up to 16 MiB per archive entry", not "large entries".
- **Use the product's own terms.** [`CONTEXT.md`](../CONTEXT.md) is the glossary: pane, tab, Lister, Quick View, Branch View, Direct Copy (SMB). Use one term for one thing on every page.

## Headings

- Write task-oriented headings in a how-to or tutorial: "Copy and move files", not "Transfers".
- Write noun headings in reference and explanation pages: "Default shortcuts", "License and trademarks".
- Use sentence case. Capitalize product names and key names only.
- Keep a heading stable once it is published. Its slug is the `#anchor` in `https://wscommander.com/docs/<slug>#<anchor>`, and the in-app Help window uses the same anchor to open a section.

## Formatting

| Element | Format | Example |
|---|---|---|
| UI labels: menus, buttons, settings, window titles | Bold, with ` > ` between menu levels | `**Settings > Keyboard**`, `**Run Now**` |
| Commands, flags, paths, file names, config keys, API methods, values the reader types | Code font | `` `wsc mcp` ``, `` `~/Library` ``, `` `--dry-run` `` |
| Keyboard keys and shortcuts | Plain text, key names capitalized, joined with `+` | Press Option+Cmd+B |
| Multi-line commands or configuration | A fenced code block with a language | ` ```bash ` |
| New terms, on first use only | Plain text followed by a short definition | "Branch View, a flat list of every file under the folder" |

Write shortcuts with the names on a Mac keyboard: Cmd, Option, Ctrl, Shift, Return, Esc, Space, Tab. Write modifiers in the order Ctrl, Option, Shift, Cmd.

Do not use bold for emphasis. If a sentence needs emphasis, it probably belongs in a callout.

## Lists, steps, and callouts

- Use a bullet list for items the reader scans in any order. Keep each bullet to one line of thought and give all bullets the same grammatical shape.
- Use a code block for anything the reader copies.
- Name prerequisites before the first step of a workflow that has them: permissions, settings that must be on, tools that must be installed.
- Use a callout for information that must not be missed, and use at most two in a section:

  | Callout | Use it for |
  |---|---|
  | `> **Note:**` | A fact that changes what the reader should expect |
  | `> **Tip:**` | A faster or safer way to do the same thing |
  | `> **Warning:**` | An action that deletes data, cannot be undone, or weakens security |

## Links

- Write link text that says where the link goes: "See the [MCP server setup](https://wscommander.com/docs/mcp-server)", never "click here" or a bare URL in a sentence.
- Link to a section with its full address, `/docs/<slug>#<anchor>`.
- The user guide (`docs/guide/*.md`) has no link syntax because the Help window works offline. Name the destination in bold or code instead: "See `TRADEMARK.md` in the GitHub repository".

## Troubleshooting entries

Write each troubleshooting entry in the same order, so that readers can scan for their symptom:

1. **Symptom**: what the reader sees, in their words, including the exact message.
2. **Cause**: one sentence.
3. **Fix**: the steps, starting with a verb.

## Guide file format

`docs/guide/<id>.md` is parsed strictly by `Scripts/sync-docs.mjs`; the header of that script lists every rule. In short:

````markdown
---
id: transfers-queue
slug: transfers-queue
helpTopicID: transfersQueue
order: 4
diataxis: how-to
category: Files & Transfers
title: Copy, Move, and Queue Transfers
subtitle: One line that says what the page covers
symbolName: arrow.left.arrow.right.circle
keywords:
  - copy
summary: One sentence for search results and API responses.
---

## Section heading

Exactly one body paragraph.

- Optional bullets, one line each.

> **Warning:** Optional callouts, one line each.

```bash
optional code block, at most one per section
```
````

Inline formatting inside a paragraph, bullet, or callout is limited to `**bold**` and `` `code` ``.

## Workflow (docs as code)

- **Change the docs in the same pull request as the feature.** A change to a shortcut, menu label, setting, CLI flag, or MCP tool is not finished until the guide says the same thing.
- **Edit the source, never the output.** Edit `docs/guide/*.md`, run `node Scripts/sync-docs.mjs`, and commit the source together with the generated files. CI runs `node Scripts/sync-docs.mjs --check`.
- **Review docs like code.** A reviewer checks that every shortcut, label, path, and number is true in the current build.
- **Put the quickstart first.** The getting-started topic is the first thing a new reader sees; keep it short enough to finish in a few minutes.
- **Keep release facts in one place.** Version numbers, download URLs, and checksums follow the release checklist in [`AGENTS.md`](../AGENTS.md); do not repeat them in the user guide.

## Checklist before you open a pull request

- [ ] The page has one `diataxis` kind, and its headings match that kind.
- [ ] Every instruction is in the second person, present tense, active voice.
- [ ] UI labels are bold; commands, paths, and flags are in code font; shortcuts are plain text.
- [ ] Prerequisites come before the steps that need them, and destructive actions carry a `Warning` callout.
- [ ] Every shortcut, label, and number was checked against the app.
- [ ] `node Scripts/sync-docs.mjs --check` passes.
