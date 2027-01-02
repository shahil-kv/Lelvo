# Features

What Lelvo does, how it keeps your photos private, and what it doesn't do. To install it, see
[INSTALL.md](INSTALL.md). For questions, see the [FAQ](FAQ.md).

- [Why Lelvo](#why-lelvo)
- [Everything it does](#everything-it-does)
- [How it works](#how-it-works)
- [Privacy](#privacy)
- [Limitations](#limitations)

## Why Lelvo

Every photo cloud makes the same deal: free at first, then lock-in on their own servers, run by a company that can see
your library. Lelvo flips that around: bring the cloud storage you already own — **Google Drive**, **Dropbox**,
**Microsoft OneDrive**, any **S3-compatible bucket** (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO), your own
**WebDAV server or NAS** (Nextcloud, Synology, QNAP, Hetzner Storage Box), or a private channel in your own
**Telegram** account — and Lelvo encrypts every photo and video on your device before it leaves.

No Lelvo servers, no Lelvo account, no analytics and no ads. Your photos go straight from your device to your own
storage provider and nowhere else.

| | Lelvo | iCloud Photos | Google Photos |
|---|---|---|---|
| **Where photos live** | Your own Google Drive, Dropbox, OneDrive, S3, WebDAV/NAS or Telegram | Apple's servers | Google's servers |
| **Original files, bit for bit** | Yes | Yes | Yes (Original quality uses your storage) |
| **End-to-end encryption** | Always on | Only with Advanced Data Protection | No |
| **Open source** | Yes, every line | No | No |
| **Leave any time** | Export everything, or decrypt with the [open format](CLOUD_FORMAT.md) | Yes | Yes (Takeout) |

> [!NOTE]
> Lelvo connects directly to the third-party storage APIs you choose (Google Drive, Dropbox, OneDrive, S3, WebDAV, or
> Telegram). It is an independent app, not made, endorsed or supported by any of those providers.

## Everything it does

- **Bring your own storage.** Connect Google Drive, Dropbox, Microsoft OneDrive, S3-compatible storage (R2, B2, AWS,
  Wasabi, MinIO), WebDAV/NAS (Nextcloud, Synology, QNAP, Hetzner), or Telegram — plus optional automatic Second Copy
  across two providers.
- **Original files.** HEIC, ProRAW, RAW + JPEG, HEVC, ProRes, 4K, HDR and Dolby Vision are uploaded bit for bit, with
  EXIF, location, edits and Live Photos intact.
- **End-to-end encrypted.** Every file and its details are locked on your device before upload. Your storage provider
  only ever stores files it can't open.
- **One timeline.** Photos on your device and in your cloud library together, by day, month or year, with Collections,
  Memories, albums, favorites, a map and on-device search.
- **Fast from the cloud.** Videos get a small 1080p copy made on your device, so they start in under a second. Switch
  to the 4K original at any time. Saving or sharing always gives you the original file.
- **Automatic backup.** New photos back up in the background on iPhone, Mac and Android.
- **Instant multi-device restore.** Sign in on a new phone or Mac — unlock in 1 tap with iCloud Keychain / Google Block
  Store or 1 QR scan from your other device, with dates, places, albums, favorites and Live Photos intact.
- **Never twice.** Items are matched by fingerprint, so nothing uploads twice across reinstalls or devices.
- **Verified before it counts.** An item is backed up only after your storage provider confirms every part with the
  expected size.
- **Free up space safely.** Only items checked complete in your cloud library are offered, and the system asks you to
  confirm before anything leaves your device.
- **Big files work.** Large 4K videos and ProRes clips are split into encrypted parts when needed and joined seamlessly
  on playback.
- **Recently Deleted.** Items you delete from your backup stay recoverable for 30 days on all your devices.
- **Import from Google Photos.** Bring in Google Takeout zips with dates, places, albums and favorites.
- **Keep a second copy.** Keep an automatic second copy in another cloud provider, or export to a Mac folder / drive.
- **Native on every platform.** SwiftUI on iPhone and Mac, Jetpack Compose on Android.

## How it works

<img src="images/e2e-telegram.jpg" width="300" align="right" alt="The library channel in Telegram: every file is an unreadable .cge file with an encrypted caption">

1. You sign in with your own Telegram account. Lelvo creates a private channel there: your library.
2. Each photo is encrypted on your device with AES-256-GCM, using a key made from your passphrase (PBKDF2,
   600,000 rounds). Its date, name and size are encrypted too.
3. Lelvo uploads it to your channel, at most two files at a time, and waits whenever Telegram asks it to slow down.
4. Any of your devices can open the library with your passphrase or recovery key.

Open the channel in the normal Telegram app and you only see unreadable `.cge` files. Telegram can't open them, and
neither can we. The channel is the source of truth, and its [storage format](CLOUD_FORMAT.md) is public, so your
photos stay yours even without Lelvo. More in [ARCHITECTURE.md](ARCHITECTURE.md).

<br clear="right">

## Privacy

Lelvo has no servers and never receives your data: no analytics, crash reporting or tracking. Your phone number and
login code go only to Telegram. Your session and encryption key stay in your device's Keychain or Keystore. Logs stay
on your device unless you share them, with phone numbers, keys and IDs removed first.
Full policy: **[PRIVACY.md](../PRIVACY.md)**.

## Limitations

- No shared albums, links or family libraries. It's a private backup of your own photos.
- No face or object search. Nothing analyses your photos, on a server or otherwise.
- No Windows, Linux or web app is planned ([why](not-planned.md)). The [open format](CLOUD_FORMAT.md) lets
  anyone build compatible tools.
- On iPhone, a big first backup needs the app open, or iOS 26's background continuation.
- Cloud speed is Telegram's. Free accounts get about 1 MB/s, so a 4K original takes a while to save.
- Telegram's limits and terms apply to your storage, and Lelvo can't change them.
