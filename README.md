<p align="center">
  <img src="docs/assets/img/icon.png" width="128" alt="Spacewise icon">
</p>

<h1 align="center">Spacewise</h1>

<p align="center">
  See what's filling up your iCloud storage, decide what to keep, and free up space.<br>
  A free, open-source Mac app for your Photos library and Messages attachments.
</p>

<p align="center">
  <a href="https://ramyman-tech.github.io/spacewise/">Website</a> ·
  <a href="https://ramyman-tech.github.io/spacewise/docs.html">Documentation</a> ·
  <a href="https://github.com/ramyman-tech/spacewise/releases">Download</a>
</p>

![The library, sorted by size](docs/assets/img/library-light.png)

## What it does

- **Every photo and video, sorted by size.** Reads your Photos library and lists all of it, biggest first, with kind, length, date, the app that saved it, where it's stored, the place and the people in it.
- **Filters that stack.** Kind, source app, location (country → state → town), people, date range, on this Mac or only in iCloud, and favorites. Pick several of each.
- **Save Space suggestions.** Duplicates, big and old videos, slo-mo, old screenshots, huge photos, things saved from chat apps and accidental clips, each with how much space it would free. You set the thresholds.
- **Decide, then act.** Mark items Download, Keep or Delete, and undo with ⌘Z. Export the originals you want to keep, make review albums in Photos, or move the Delete pile to Recently Deleted in one step.
- **Messages in iCloud.** Your Messages attachments are stored apart from Photos and are often a big part of iCloud storage. See them by conversation, file and year.
- **Private by design.** Everything happens on your Mac. Nothing is uploaded, there's no account and no tracking.

| Save Space | Messages in iCloud |
| --- | --- |
| ![Save Space suggestions](docs/assets/img/save-space-light.png) | ![Messages attachments by conversation](docs/assets/img/messages-light.png) |

## Requirements

- macOS 14 Sonoma or later, on Apple silicon or Intel (the light and dark app icon needs macOS 26)
- A Photos library on the Mac. With iCloud Photos, "Optimize Mac Storage" is fine: the app reads the library's database, not the photos themselves.

## Install

Spacewise is free, and you don't need an Apple developer account. There are two ways to install it. **Pick one; you don't need both.** Both get you the same app.

| | Option 1: One-line install | Option 2: Download the zip |
| --- | --- | --- |
| How | Paste one command into Terminal | Download, unzip, drag to Applications |
| Security prompt | None | **Open Anyway** once, the first time |
| Updating | Run the same command again | Download the new zip from Releases |

### Option 1: One-line install (recommended)

Paste this into Terminal and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/ramyman-tech/spacewise/main/install.sh | bash
```

That's all. It downloads the latest release, checks that it's signed with the Spacewise release certificate, puts it in Applications and opens it. To update later, run the same line again. [Read the script](install.sh) first if you like; it's short.

### Option 2: Download the zip

Use this if you'd rather not use Terminal.

1. Download `Spacewise.zip` from the [latest release](https://github.com/ramyman-tech/spacewise/releases/latest), unzip it, and drag **Spacewise** to Applications.
2. Open it. The first time, macOS says it can't check the app, because releases aren't notarized by Apple (that needs a paid developer account). Click **Done**, open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once.

### For developers: build from source

You need Swift: install Xcode, or the Command Line Tools with `xcode-select --install`. Xcode 26 or later also builds the app icon.

```bash
git clone https://github.com/ramyman-tech/spacewise.git
cd spacewise
./build.sh --install
```

`./build.sh` alone leaves the app in `build/`. If you have an Apple Development certificate (any free Apple ID signed in to Xcode has one), the build is signed with it, and macOS remembers the permissions you give the app across rebuilds. Apps you build yourself never show the Gatekeeper warning.

## First run

1. Open the app and click **Open Photos Library…**. It starts in your Pictures folder; pick your library.
2. If macOS blocks it, either give the app **Full Disk Access** (System Settings → Privacy & Security → Full Disk Access), or copy `Photos.sqlite` out of the library with Finder and open that copy. The welcome screen explains both.
3. To make albums, export originals or delete, the app asks for **Photos** access the first time you do one of those.
4. For **Messages in iCloud**, the app needs Full Disk Access, and asks for **Contacts** so conversations show names instead of phone numbers.

The full guide is in the [documentation](https://ramyman-tech.github.io/spacewise/docs.html).

## Privacy and safety

- The app reads a **temporary copy** of the Photos and Messages databases, never the originals, and never changes either database.
- Changes to your library only happen through Apple's Photos framework when you ask: adding to albums, exporting, or moving items to **Recently Deleted**, where they stay recoverable for 30 days. Photos asks you to confirm deletions too.
- The Messages page only reads. Deleting attachments happens in the Messages app.
- The app itself only goes online for Apple's place lookup (turning photo coordinates into town names), which you start yourself; results are saved on your Mac. When you preview or export an item that's only in iCloud, Photos downloads it from iCloud as usual.
- No analytics, no accounts, no third-party services.

## Project layout

| Path | What's in it |
| --- | --- |
| `Sources/` | The app: SwiftUI views, the library and Messages readers, filtering, suggestions |
| `Tools/make-icon.swift` | Draws the app icon (light and dark) as an Icon Composer file |
| `Tests/`, `test.sh` | Tests with made-up data; run `./test.sh` |
| `Spacewise.entitlements` | Lets the hardened app ask for Photos and Contacts |
| `build.sh` | Compiles for Apple silicon and Intel, adds the icon, signs; `--install` copies it to Applications |
| `install.sh` | The one-line installer: downloads the latest release and checks its signature |
| `scripts/package.sh` | Builds `build/Spacewise.zip` for a GitHub release |
| `scripts/make-release-cert.sh` | Creates the release signing certificate, once |
| `docs/` | The website (GitHub Pages) |

The app is plain Swift files compiled with `swiftc`; there's no Xcode project. `Reader.swift` reads `Photos.sqlite`, `MessagesReader.swift` reads `chat.db`, `Store.swift` holds the app's state, and `Filtering.swift` does the filtering off the main thread.

## Making a release

Releases are signed with a free, self-signed certificate rather than an Apple Developer ID. It doesn't remove the Gatekeeper warning for browser downloads, but it keeps the app's signature the same from release to release, so macOS keeps the Full Disk Access people gave it when they update.

1. Once, on the Mac you release from: `scripts/make-release-cert.sh`. It creates the certificate in its own keychain (`~/Library/Keychains/spacewise-release.keychain-db`). **Back that keychain up**: a new certificate means a new signature, and `install.sh` pins the current one.
2. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`, and run `./test.sh`.
3. `scripts/package.sh` builds and signs `build/Spacewise.zip`.
4. Publish it under exactly that file name, so the "latest" download link and `install.sh` find it:
   ```bash
   gh release create v1.1 build/Spacewise.zip --title "Spacewise 1.1" --generate-notes
   ```

## Contributing

Issues and pull requests are welcome. Please describe what you changed and how you tested it, and never attach a real Photos or Messages database (they're full of personal data). The `.gitignore` blocks database files for that reason.

## License

[MIT](LICENSE). Free to use, change and share.

iCloud, Photos and Messages are trademarks of Apple Inc. This project isn't affiliated with or endorsed by Apple.
