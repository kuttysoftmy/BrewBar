# BrewBar

A lightweight, native macOS Menu Bar auto-updater and monitor for Homebrew.

## Features

- **Menu Bar Badge & Status**: Shows live outdated Homebrew package count right in your menu bar without Dock clutter (`LSUIElement`).
- **Auto Check + Optional Auto-Upgrade**: Check on schedule (`1h`, `6h`, `12h`, `24h`, or `Manual Only`). Toggle **Auto-Upgrade on Schedule** to either silently upgrade outdated packages or notify you so you can review and upgrade in 1 click.
- **Per-Package or Bulk Upgrade**: Upgrade everything at once (`Upgrade All`) or click an individual outdated formula/cask directly from the menu. Pinned formulae are respected and left untouched.
- **Formulae + Casks (incl. `.pkg` Installers)**: Optional `--greedy` toggle to catch auto-updating GUI casks, plus native macOS administrator authentication (`SUDO_ASKPASS`) for `.pkg` casks on manual upgrades and resilient per-cask fallback if one package requires attention.
- **Auto Cleanup & Health Check**: Optional non-fatal `brew cleanup` after upgrades plus *Run brew cleanup Now* and *Run brew doctor Now* actions.
- **Live Update Log & Notifications**: Built-in live log viewer window + native macOS notification alerts.
- **Launch at Login**: Native `SMAppService` support.

## Download (macOS Universal: Apple Silicon & Intel)

Download `BrewBar-1.1.0-macOS.dmg` (or `.zip`) from [Releases](https://github.com/kuttysoftmy/BrewBar/releases), drag `BrewBar.app` into **Applications**, and launch it.

> **Note for Gatekeeper (ad-hoc signed build)**: If macOS says the app cannot be opened because it is from an unidentified developer, run:
> ```bash
> xattr -cr /Applications/BrewBar.app
> ```
> or Control-click `BrewBar.app` → **Open**.

## Requirements

- macOS 13.0 (Ventura) or later
- Homebrew (`/opt/homebrew/bin/brew` or `/usr/local/bin/brew`)

## Build from Source

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
ditto build/BrewBar.app /Applications/BrewBar.app
open /Applications/BrewBar.app
```

## Run Tests

```bash
swift test
```
