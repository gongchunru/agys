# agys

English | [简体中文](README.zh-CN.md)

A lightweight native macOS 15+ menu bar app for monitoring multi-account Gemini remaining quota, expanding full per-model breakdowns on demand, and switching accounts in one click.

`agys` is an independent SwiftUI / AppKit menu bar frontend. It bundles no third-party login or API source code, and delegates account listing, usage queries, and account switching to your locally installed `agys` CLI (formerly named `agyx`; the legacy name is still detected).

## Preview

| Rings (Dark) | Per-Account Breakdown (Dark) |
| --- | --- |
| ![Rings Dark](docs/rings-compact-dark.png) | ![Expanded Dark](docs/expanded-dark.png) |

| Privacy Mask (Dark) | Compact Numbers (Light) |
| --- | --- |
| ![Privacy Dark](docs/privacy-dark.png) | ![Compact Light](docs/compact-light.png) |

## Features

### Menu Bar & Native Panel
- **Crisp status indicator**: Renders a `@2x` template menu bar icon alongside the active account's minimum Gemini remaining quota, automatically switching icons when remaining quota drops below 20% or a refresh fails.
- **Account avatars & quota colors**: Each account row shows its Google avatar (cached locally; falls back to the number circle, hidden in Privacy mode). Quota rings/bars are blue by default, turn orange at ≤30% and red at ≤10%.
- **Top-anchored floating panel**: Built with `NSStatusItem` and a top-anchored `NSPanel` that stays pinned under the menu bar as rows expand or collapse and toggles cleanly on click.

### Quota Views & Privacy
- **Multi-account overview**: Displays local nicknames, aliases, or email prefixes with **Ultra**, **Pro**, and **Starter** tier badges.
- **Numbers & progress rings**: Right-aligned `7d` and `5h` quotas with one-click switching between numeric and embedded-percentage ring views. Hover any ring or number to view exact remaining percentages and reset countdowns.
- **On-demand model details**: Click any account row or its chevron to expand `Gemini`, `Claude/GPT`, and other model groups individually, or use the top bar toggle to expand/collapse all rows.
- **One-click privacy mask**: Mask account names and email addresses in place for screenshots or screen recordings.

### Caching & Rate-Limit-Friendly Refresh
- **Persistent disk cache**: Saves account lists and the latest quota snapshot to `~/Library/Application Support/agys/cache.json` for instant cold starts and offline fallback.
- **Staggered serial refresh**: Batch refreshes run serially (active account first, then remaining accounts with 1.2–2.0s jitter), showing live queue progress and preventing duplicate refresh clicks.
- **Automatic failure retry on open**: Opening the menu bar panel automatically re-queues accounts whose previous refresh failed, while background polling keeps exponential backoff.

### Multi-Account Safety & Localization
- **Pre-switch confirmation & fast CLI conflict detection**: Before switching accounts, `agys` probes running `Antigravity` desktop instances and active `agy` CLI sessions via native `Darwin/libproc` + log-head inspection (filtering out sessions already using the target account) and prompts for confirmation (default: cancel). After switching, an expandable tiered banner distinguishes confirmed other-account sessions from unknown ones, with a safe **Close Old** action to avoid closing unknown sessions by mistake.
- **Optional active account lock**: Enable **Lock Active Account (Anti-Overwrite)** in the `•••` menu to run a local-only 10-second Keychain guard (no remote quota requests) that restores the locked account if an older `agy` CLI overwrites Keychain during token refresh, while still following explicit `agys use` switches.
- **Bilingual UI**: Supports English and Simplified Chinese, following the macOS system language by default with live switching in the `•••` menu.
- **Built-in auto-updates**: Checks GitHub Releases automatically every 12 hours (or manually via the `•••` menu), downloads the Universal `.zip`, verifies its SHA-256 checksum, bundle identity, and code signature, and replaces & relaunches `agys.app` in place with rollback protection.

## Requirements

- macOS 15.0 or later (Apple Silicon & Intel Universal)
- Locally installed `agys` CLI (legacy name: `agyx`) supporting `ls`, `usage <account> --json`, `use`, `add`, `import`, and `rm`
- Xcode 16+ / Swift 6.0+ (only required when building from source)

`agys` automatically locates the CLI in the following order (the legacy `agyx` name is tried after `agys`):

1. `AGYS_CLI` environment variable (if set)
2. `~/.local/bin/agys`, then `~/.local/bin/agys-cli`
3. `/opt/homebrew/bin/agys`, `/usr/local/bin/agys`
4. Legacy: `~/.local/bin/agyx`, `/opt/homebrew/bin/agyx`, `/usr/local/bin/agyx`, `/Applications/Agyx.app/Contents/MacOS/agyx`
5. `agys` / `agyx` in `$PATH`

> **Menu bar shows `—` with a single account?** The menu bar follows the account marked `*` in `agys ls` (the one `agy` is currently signed in with). If none is marked — e.g. you only ran `add` — it falls back to the lowest remaining quota across all accounts. Run `agys use 1` to make an account current.

## Installation

### Option 1: Download from GitHub Releases (Recommended)

1. Download the latest `.dmg` or `.zip` package from [GitHub Releases](https://github.com/gongchunru/agys/releases/latest).
2. Open the `.dmg` and drag `agys.app` to `Applications` (or unzip `agys.app` into `~/Applications` / `/Applications`).
3. Launch `agys.app`.

> **Note on Gatekeeper**: Release builds are ad-hoc signed without Apple notarization. If macOS blocks the first launch, clear the quarantine attribute and open it again:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/agys.app
> ```
>
> *(Adjust the path to `~/Applications/agys.app` if installed in your user Applications folder.)*

### Option 2: Build from Source

```bash
git clone https://github.com/gongchunru/agys.git
cd agys

# Run unit tests
swift test

# Build release bundle with local ad-hoc signature
./build.sh

# Install and launch
ditto .build/agys.app ~/Applications/agys.app
open ~/Applications/agys.app
```

## Quick Guide

- **Top bar icons (left to right)**:
  - **Eye**: Toggle privacy masking for account names and emails
  - **Ring**: Switch between numeric and progress ring views
  - **Layout**: Expand all accounts or switch back to compact list
  - **Refresh**: Refresh quota for all accounts via staggered queue
  - **`•••` Menu**: Add account, import current account, remove spare account, display options, active account lock, auto-update toggle & manual update check, auto-refresh interval, language, quit
- **Account rows**:
  - **Number badge**: Click to set a local nickname (leave empty to restore default)
  - **Row body or chevron**: Expand or collapse per-model breakdown for that account
  - **Row refresh icon**: Refresh that account only
  - **Switch button**: Switch active account via `agys use`

## License

Released under the [MIT License](LICENSE). `agys` is an independent frontend wrapper around your local CLI and does not include or redistribute any upstream CLI binary or source code.
