# AI Usage Tracker

A menu bar app for Claude and ChatGPT subscription usage on macOS 14 or later. The meters show the percentage used. Each account can pin its own meters, and the menu lists every limit returned for the account. The defaults are Claude 5-hour and weekly, and ChatGPT weekly.

1. Download the installer from [GitHub Releases](https://github.com/koutique/ai-usage-tracker/releases) and open it to install the app in **Applications**. The package includes a universal app for Apple silicon and Intel Macs.
2. The installer starts **AI Usage Tracker** from Applications. Click the gauge in the menu bar, then **Add account**. Sign in through the provider’s CLI or select an existing Claude Code or Codex profile folder. Repeat for each account or workspace.
3. Click the pin beside a metric to add or remove it from the menu bar. Click the account menu to change its short label or restore its default pins.
4. Open **Settings** from the tracker menu and turn **Launch at login** on or off. If macOS requests approval, use **Open Login Items** in the same settings view.

The app refreshes every five minutes and after wake. Live readings come from Claude Code’s `/usage` panel and the Codex App Server. Additional windows and balances appear when the provider supplies them. The account menu can import dashboard text for browser-only values such as GitHub code review, when shown on the dashboard. Imported values show their capture time and use an asterisk in the menu bar. An asterisk also marks stale live readings.

Claude Code and the Codex CLI need to be installed for live usage. Set their executable paths in **Settings** if automatic discovery misses them. Profile data and settings are local under `~/Library/Application Support/AI Usage Tracker`.

## App updates

Open **Settings → Check for Updates** to look for a release. The update window shows the release notes before installation. Automatic checking starts enabled, and automatic installation starts disabled. Both switches are in Settings.

The app checks public GitHub Releases on startup and every 12 hours. It verifies the download against the selected asset’s SHA-256 digest from GitHub and verifies the app’s bundle identity, version, and macOS code signature before replacement. If macOS prevents changes to the current app location, the update window opens the verified `.pkg` for installation instead. That path can require administrator approval. During installation, the package quits the old tracker, replaces its app bundle, and opens the new version in the active desktop session.

## Publishing releases

`VERSION` is the release version and starts at `1.0`. For the next release, bump it by `0.1` and add a matching `## 1.1` section in `CHANGELOG.md`. After `1.9`, use `2.0`. Merge both files into the default branch. The release workflow tests the project, builds a universal app and installer, and publishes them with a `v1.1` tag and the matching changelog text. It uploads both artifacts before making the release public. The workflow can also be rerun manually from Actions.

The updater uses public release metadata and downloads, so the repository needs to be publicly readable. The release workflow uses the GitHub Actions token provided by the repository.

## Build locally

Run `./build-installer.sh` with the macOS Swift toolchain to rebuild the app and package. Run `./scripts/build-release.sh` to produce the GitHub release assets in `dist/`. Run `./build-app.sh` to build the app bundle alone. The local bundle uses ad hoc signing. The local installer package is unsigned.

## App icon

The built-in image generator created [Resources/AppIcon.png](Resources/AppIcon.png). The build converts it to the macOS app icon formats.

<details>
<summary>Image generation prompt</summary>

> Create an original native macOS app icon for a small utility that monitors AI subscription usage. Square 1024 px icon canvas with transparent space outside a centered full-bleed rounded-square macOS app tile. The tile is deep midnight indigo with subtle satin glass depth and a restrained periwinkle rim. In the center, one bold clean gauge arc made of illuminated lavender to icy cyan segments, with a bright four-point AI sparkle acting as the gauge needle above a single small hub. The combined silhouette must be immediately readable at 32 pixels. Keep the visual centered, crisp, elegant, balanced, and restrained. Soft studio light, strong contrast, clean dark corners. No lettering, no digits, no gradients outside the tile, no brand logos, no device mockup, no external drop shadow. Leave equal transparent corner and edge clearance. Deliver a single finished app icon.

</details>
