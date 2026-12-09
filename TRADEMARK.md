# WS Commander Trademark & Brand Asset Policy

The WS Commander **source code** is open source under the [MIT License](LICENSE). The WS Commander **name, logos, app icons, and brand identity** are not. They are reserved, and this policy explains what that means for forks and redistributions.

## Who owns the brand

All copyright and trademark rights in the brand assets listed below are reserved by **WEB solutions Ltd (WS Agency, [ws.agency](https://ws.agency/))** and **Kristijan Lukačin**.

## What is reserved

The following are **excluded from the MIT License grant** and are not part of the "Software" that [`LICENSE`](LICENSE) refers to:

| Brand asset | Where it lives in this repository |
|---|---|
| The **WS Commander** name and its brand trade dress (the distinctive look of the product identity, app icon, and websites) | Throughout the app, websites, and documentation |
| The **WS** geometric monogram and the **WS Agency** / **WEB solutions Ltd** names, logos, and lockups | `marketing-web/public/brand/*`, `design-web/public/brand/*`, `Scripts/ws-agency-sign*.png` |
| The WS Commander app icon in all of its finishes (Brushed Metal, Glass White, Glass Dark, Glass Red, Glass Blue), including favicons and touch icons | `Sources/WscommanderApp/Assets.xcassets`, `marketing-web/public/icons/*`, `design-web/public/icons/*` |

The icon generator `Scripts/generate-app-icon.swift` is MIT-licensed code like the rest of the source, but the artwork it renders is the WS Commander app icon and stays reserved.

Everything else in the repository, including the design tokens in `design-web/public/tokens.css`, remains under the MIT License.

## What you may do without asking

- Use, modify, and redistribute the source code under the terms of the [MIT License](LICENSE).
- Use the name "WS Commander" in plain text to refer truthfully to this project, for example "a fork of WS Commander", "compatible with WS Commander", or in a review or article.
- Redistribute the **unmodified** official release archive published at [github.com/wsagency/wscommander/releases](https://github.com/wsagency/wscommander/releases).
- Leave internal code identifiers (module names such as `WscommanderCore`, the `wsc` command, file and directory names) unchanged in a fork. These are not treated as use of the brand.

## What forks and redistributions must do

If you distribute a modified version of the app, a build you compiled yourself, or a modified copy of the websites, you must, unless you have written permission:

1. **Rename the product.** Choose a name that is clearly distinct from "WS Commander" and "WS Agency" and use it everywhere users see a name: the app and bundle display name, menus, the About panel, window titles, installers, websites, and store or package listings.
2. **Replace all WS logos and app icons.** Remove the WS monogram, the WS Agency logos, and every WS Commander app icon finish, and ship your own artwork instead.
3. **Avoid implying endorsement.** Do not present your version as the official WS Commander, or as affiliated with or endorsed by WS Agency or WEB solutions Ltd.

The MIT License still requires you to keep the copyright and permission notice from `LICENSE` in your copies of the source code.

## Requesting permission

For any use not covered above, write to [hello@ws.agency](mailto:hello@ws.agency) and describe the intended use. Permission is only valid when given in writing.
