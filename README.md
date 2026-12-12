# Aidoku (Personal Fork)

This is a personal fork of [Aidoku/Aidoku](https://github.com/Aidoku/Aidoku) with additional features for multi-device sync and Kindle reading. It is **not** an official Aidoku build and remains licensed under [GPLv3](LICENSE) (translations under [Apache 2.0](https://spdx.org/licenses/Apache-2.0.html)).

## Additions in This Fork (`local/patches`)

### 1. iCloud Source Sync
- Syncs source lists and installed sources across devices via iCloud Key-Value Storage (KVS).
- Fixes a deadlock in `SourceSyncManager.register`.

### 2. Send to Kindle as EPUB
- **Auto Content Detection**: Packages downloaded chapters (folder or `.cbz`) automatically as fixed-layout comic EPUBs or reflowable EPUB 3 novels (plain text, Markdown, HTML, and illustrated novels).
- **Comic Pipeline**: Auto border crop, per-page color detection (8-bit grayscale for B&W pages, color JPEG for color pages), no upscaling of small images, wide-page splitting, RTL/LTR progression, and safe vertical margins for Kindle screens.
- **Novel Pipeline**: Automatic volume splitting, oversized chapter splitting, cover/TOC generation, horizontal layout by default with optional vertical writing mode.
- **Smart Delivery (Mail or File Export)**: Books that fit within the email size budget are sent directly via built-in SMTP (implicit TLS 465 / STARTTLS 587 with Keychain-stored app passwords), with export queue, retries, and send history. Larger books (or when SMTP is not configured) are exported as a single complete `.epub` file with an in-app **Save to Files** action for manual import (e.g. Send to Kindle web or USB).
- **In-App UI**: Dedicated **Settings → Kindle** page (presets, connection test, test mail), jobs list showing volume/chapter titles, send actions in library/series/chapter/downloads screens, and English / Simplified Chinese / Traditional Chinese localization.

## Branches

- `main`: Tracks upstream `Aidoku/Aidoku`.
- `local/patches` *(default)*: Active daily-driver patches on top of upstream releases (iCloud source sync + Send to Kindle as EPUB).
- `local/kindle-export`: Feature branch for Kindle EPUB export development (merged into `local/patches`).

## Building

This fork does not distribute prebuilt IPAs. To build and install on your own devices, clone `local/patches`, configure your own Apple Developer signing certificate, Bundle ID, and provisioning profile in Xcode, and build the `Aidoku` scheme.

---

# Aidoku

A free and open source manga reading application for iOS, iPadOS, and macOS.

<p>
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/library-noframe.png" width="25%" alt="Library">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/source-noframe.png" width="25%" alt="Source">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/reader-noframe.png" width="25%" alt="Reader">
</p>

## Features

- No ads
- Local file reading (CBZ)
- Built-in reading service providers (Komga, Kavita, Suwayomi)
- WASM external source system
- Downloads
- Tracker integration (AniList, MyAnimeList, etc.)
- OCR dictionary lookup

## Installation

For detailed installation instructions, check out [the website](https://aidoku.app).

### TestFlight

To join the TestFlight, you will need to join the [Aidoku Discord](https://discord.gg/kh2PYT8V8d).

### AltStore

We have an AltStore repo that contains the latest releases ipa. You can copy the [direct source URL](https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json) and paste it into AltStore. Note that AltStore PAL is not supported.

### Manual Installation

The latest ipa file will always be available from the [releases page](https://github.com/Aidoku/Aidoku/releases). Nightly ipas are also built on each commit, but it's not recommended to use these since they may have in-progress changes that could cause issues when updating later.

## Contributing

Aidoku is still in a beta phase, and there are a lot of planned features and fixes. If you're interested in contributing, I'd first recommend checking with me on [Discord](https://discord.gg/kh2PYT8V8d) in the app development channel.

This repo (excluding translations) is licensed under [GPLv3](https://github.com/Aidoku/Aidoku/blob/main/LICENSE), but contributors must also sign the project [CLA](https://gist.github.com/Skittyblock/893952ff23f0df0e5cd02abbaddc2be9). Essentially, this just gives me (Skittyblock) the ability to distribute Aidoku via TestFlight/the App Store, but others must obtain an exception from me in order to do the same. Otherwise, GPLv3 applies and this code can be used freely as long as the modified source code is made available.

### Translations

Interested in translating Aidoku? We use [Weblate](https://hosted.weblate.org/engage/aidoku/) to crowdsource translations, so anyone can create an account and contribute!

Translations are licensed separately from the app code, under [Apache 2.0](https://spdx.org/licenses/Apache-2.0.html).
