<h1 align="center">
  <a href="https://lelvo.app"><img src="website/icon-192.png" alt="Lelvo icon: a camel whose neck flows into a cloud" width="96" height="96"></a><br>
  Lelvo
</h1>

<p align="center">
  Your photos, end-to-end encrypted in your own cloud — Google Drive, Dropbox, OneDrive, S3, WebDAV/NAS or Telegram.
</p>

<p align="center">
  <a href="https://lelvo.app"><strong>Website</strong></a> ·
  <a href="docs/FEATURES.md"><strong>Features</strong></a> ·
  <a href="docs/INSTALL.md"><strong>Install</strong></a> ·
  <a href="docs/FAQ.md"><strong>FAQ</strong></a> ·
  <a href="docs/CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="https://t.me/lelvo_chat"><strong>Community</strong></a>
</p>

<p align="center">
  <a href="https://github.com/shahil-kv/Lelvo/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/release/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;label=RELEASE&amp;logo=lu:Tag&amp;valueColor=A78BFA" /><img alt="Latest release" src="https://shieldcn.dev/github/release/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;label=RELEASE&amp;logo=lu:Tag&amp;valueColor=7C3AED" /></picture></a>
  <a href="https://github.com/shahil-kv/Lelvo/releases"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/downloads/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;label=DOWNLOADS&amp;logo=lu:CloudDownload&amp;valueColor=60A5FA" /><img alt="Total downloads" src="https://shieldcn.dev/github/downloads/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;label=DOWNLOADS&amp;logo=lu:CloudDownload&amp;valueColor=2563EB" /></picture></a>
  <a href="https://github.com/shahil-kv/Lelvo/actions/workflows/ci.yml"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/ci/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;workflow=ci.yml&amp;label=CI&amp;logo=lu:Hammer&amp;valueColor=4ADE80" /><img alt="CI status" src="https://shieldcn.dev/github/ci/shahil-kv/Lelvo.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;workflow=ci.yml&amp;label=CI&amp;logo=lu:Hammer&amp;valueColor=16A34A" /></picture></a>
  <a href="https://t.me/lelvo_chat"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/TELEGRAM-JOIN.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=telegram&amp;valueColor=38BDF8" /><img alt="Join the Lelvo Telegram group" src="https://shieldcn.dev/badge/TELEGRAM-JOIN.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=telegram&amp;valueColor=0284C7" /></picture></a>
</p>

<p align="center">
  <a href="https://lelvo.app/support"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/SUPPORT-CARD%20%2F%20UPI.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=lu:Heart&amp;logoColor=A78BFA&amp;valueColor=A78BFA" /><img alt="Support Lelvo" src="https://shieldcn.dev/badge/SUPPORT-CARD%20%2F%20UPI.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=lu:Heart&amp;logoColor=7C3AED&amp;valueColor=7C3AED" /></picture></a>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/LICENSE-GPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=lu:Scale" /><img alt="License: GPL-3.0" src="https://shieldcn.dev/badge/LICENSE-GPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=lu:Scale" /></picture></a>
</p>

<img src="docs/images/readme-hero.jpg" alt="Lelvo on iPhone: the photo timeline, a photo open full screen, Collections, and the Backup tab">

Lelvo backs up every photo and video, in original quality and end-to-end encrypted, to **your own cloud storage** — **Google Drive**, **Dropbox**, **Microsoft OneDrive**, any **S3-compatible bucket** (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO), your own **WebDAV server or NAS** (Nextcloud, Synology, QNAP, Hetzner Storage Box), or a private channel in your own **Telegram** account. Phone and cloud photos sit together in one fast, native timeline on iPhone, Mac (Swift) and Android (Kotlin). There are no Lelvo servers, no account, no ads and no tracking, and the code is open source under GPL-3.0.

Your storage provider can't read your photos, and neither can we. Restore a whole library in seconds on a new device (1-tap iCloud Keychain / Google Block Store or 1 QR scan), free up space safely, and leave any time: the [storage format](docs/CLOUD_FORMAT.md) is public, and [lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt) can decrypt exported libraries offline with your passphrase or recovery key.

[Explore all features →](docs/FEATURES.md)

> [!NOTE]
> Lelvo connects directly to the storage providers you choose (Google Drive `drive.file`, Dropbox and OneDrive App Folder, S3, WebDAV, or the Telegram API). It is an independent app, not made, endorsed or supported by any of those providers.

## Install

| | |
|---|---|
| **iPhone** | [Download on the App Store](https://apps.apple.com/app/lelvo-photo-backup/id6831005023) · iOS 17 or later |
| **Mac** | [Download Lelvo.dmg](https://github.com/shahil-kv/Lelvo/releases/latest/download/Lelvo.dmg) · macOS 15 or later |
| **Android** | `.apk` from the [latest release](https://github.com/shahil-kv/Lelvo/releases/latest) · Android 10 or later |

Setup steps, and what to know [before you trust it with your only copy](docs/INSTALL.md#before-you-trust-it-with-your-only-copy),
are in the [install guide](docs/INSTALL.md).

## Offline recovery

Your library is never locked to Lelvo. Even if Lelvo stops working or Telegram blocks third-party API apps, you can export your private Telegram channel with the official Telegram Desktop app (Machine-readable JSON + Files) and decrypt every original photo and video offline with [lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt) using your passphrase or recovery key. No network connection or Telegram API key is needed.

## Contributing

Bug reports, ideas, translations and code are welcome. Please read the [contributing guide](CONTRIBUTING.md) first:
code changes start from an `approved` issue. To build it yourself, see [building from source](docs/INSTALL.md#building-from-source).
Report security problems privately through [SECURITY.md](SECURITY.md).

## License

Licensed under the [GPL-3.0 license](LICENSE). The Lelvo name and icon are covered by [TRADEMARKS.md](TRADEMARKS.md), and third-party licenses are in [NOTICE.md](NOTICE.md).
