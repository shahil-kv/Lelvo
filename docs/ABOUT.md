# About Lelvo

Lelvo backs up every photo and video from your iPhone, Mac or Android phone, in original quality, to your own cloud
storage — **Google Drive**, **Dropbox**, **Microsoft OneDrive**, any **S3-compatible bucket** (Cloudflare R2, Backblaze
B2, AWS S3, Wasabi, MinIO), your own **WebDAV server or NAS** (Nextcloud, Synology, QNAP, Hetzner Storage Box), or a
private channel in your own **Telegram** account. It shows what's on your device and what's in your cloud library in
one fast, native timeline.

## Why it exists

It's about ownership and privacy without lock-in. Your photos live in an account or server you already own, encrypted
on your device with a passphrase only you know. Lelvo's code and storage format are public, so if Lelvo stopped
tomorrow, your photos would still be yours.

## What it does

- **Your own storage provider:** connect Google Drive, Dropbox, OneDrive, S3, WebDAV/NAS, or Telegram — no Lelvo
  servers and no storage lock-in.
- **Original quality:** the same files you took, with their dates, places, albums, favourites and Live Photos.
- **One native timeline:** phone and cloud items together, written in native Swift on iPhone and Mac and native Kotlin
  on Android.
- **End-to-end encryption, always:** Lelvo encrypts each file on your device, so your storage provider holds only files
  it can't open.
- **Easy restore:** sign in on a new device, pick your library, or scan a QR code from your other device — everything
  comes back in seconds.
- **Free up space:** remove photos from your phone only when you choose, and only after Lelvo checks they're safely
  backed up.

## How it works

Lelvo has no servers and no accounts of its own. It connects straight from your device to the storage provider you
choose. There are no analytics and no ads. The [privacy policy](https://lelvo.app/privacy) has the details.

Lelvo uses the official APIs of the storage providers you connect (including Google Drive `drive.file`, Dropbox and
OneDrive App Folder, S3, WebDAV, and the Telegram API), and isn't made or endorsed by any of them.

## Who makes it

Lelvo is made by [Shahil](https://shahilkv.in), its founder. It's free and open source under the GPL-3.0, and every
line is on [GitHub](https://github.com/shahil-kv/Lelvo).

Questions or ideas? [Ask in Discussions](https://github.com/shahil-kv/Lelvo/discussions) or
[send an email](mailto:support@lelvo.app).
