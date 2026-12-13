# Xius It's Dead

> DoT kill prediction overlays, Time-to-Kill readout, and the “IT'S DEAD!” alert.

## Overview

**Xius It's Dead** watches your damage-over-time effects and health trends, then paints clear overlays on unit frames and nameplates when a target is about to die. A Time-to-Kill (TTK) badge and crimson **IT'S DEAD!** alert help you finish kills without guessing.

Settings live inside **Xius Core**. Open them with `/xdead` or from the `/xius` workspace.

## Features

- **Time-to-Kill badge** — Live TTK estimate for your target (and optional focus)
- **“IT'S DEAD!” alert** — Triggers when your active player DoTs will finish the target
- **Health-bar DoT overlays** — Striped remaining-DoT segments and a lethal threshold line on target/focus frames
- **Nameplate support** — DoT status painting on enemy nameplates (Blizzard and custom layouts)
- **Portrait / skull options** — Optional red portrait mark and auto-skull when a kill is locked in
- **Presets** — Quick looks: Minimal, Classic, and Ultimate
- **Secret-safe Forever handling** — Built to work with Forever’s protected health values without throwing errors
- **Simulation test** — Preview the TTK countdown and DoT bar with `/xdead test`
- **Xius Core integration** — Unit toggles, alert style, and presets in the shared settings window

## Slash Commands

Primary command: `/xdead` (aliases: `/xid`, `/xiusitsdead`)

| Command | Action |
| :--- | :--- |
| `/xdead` | Open It's Dead settings in Xius Core |
| `/xdead test` | Simulate a TTK countdown and DoT overlay |
| `/xdead preset <id>` | Apply a preset (`minimal`, `classic`, `ultimate`) |
| `/xdead reset` | Reset settings |
| `/xdead debug` | Print target overlay diagnostics |

## Dependencies

Requires **[Xius Core](https://github.com/XiusTV/XiusCore)** (`/xius`).

## Compatibility

Built for **WoW Forever**.

## Author

**Xius** ([Twitch](https://www.twitch.tv/xiustv) | [GitHub](https://github.com/XiusTV))
