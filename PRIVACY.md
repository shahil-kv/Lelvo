# Privacy policy

Effective 28 December 2026. Applies to the Lelvo apps for iPhone, iPad, Mac and Android, and to lelvo.app.

**In one sentence:** Lelvo sends your photos directly from your device to your own storage provider (Telegram, Google Drive, or your own S3 bucket) and nowhere else; the people who make it never receive your photos, keys, or account data.

## Who we are

Lelvo is an open-source app maintained by [@shahil-kv](https://github.com/shahil-kv) and contributors.
Contact: [support@lelvo.app](mailto:support@lelvo.app), or an issue at
[github.com/shahil-kv/Lelvo](https://github.com/shahil-kv/Lelvo/issues). Security problems: [SECURITY.md](SECURITY.md).

## What we collect

**Nothing.** Lelvo has no account server and no photo server. It contains no analytics, advertising, tracking, or
crash-reporting SDKs, and it never sells or shares your data. We cannot see who uses the app, your photos, your
storage accounts, or your library.

**Why the store labels list data:** the App Store privacy label and Google Play's Data safety section count anything
an app's built-in code sends to another company. Lelvo uses Telegram's client library (TDLib), Google Sign-In/Drive
APIs, and StoreKit/Google Play Billing so you can connect your own storage and optionally subscribe to Lelvo Plus.
Those items are used only to run the features you turn on, never to track you or for ads, and we never receive them.

## What each provider can and cannot see

Every new Lelvo library is end-to-end encrypted on your device before upload (both the files and their caption
metadata). Your passphrase and recovery key never leave your device, and nobody—including us—can recover them.
Encryption protects your content, not network traffic metadata. Here is the exact breakdown for every external
service Lelvo can talk to:

- **Your own Telegram account (private channel):** Telegram **cannot see** your photo or video contents, captions,
  original filenames, dates, locations, albums, favorites, Locked Folder membership, or encryption key in an encrypted
  library. Telegram **can see** your Telegram account and phone number, your IP address, the approximate size of each
  encrypted part (files are not padded), upload and download timestamps, the number of messages in the channel, and
  the short role marker in the uploaded document name (for example, whether an item includes a video, Live Photo, or
  edited copy). [Telegram's privacy policy](https://telegram.org/privacy) applies.
- **Your own Google Drive (`Lelvo` folder):** Lelvo requests only Google's non-sensitive `drive.file` scope, so it
  can access **only** the `Lelvo` folder and encrypted files it creates—never the rest of your Drive, Gmail, or Google
  Photos. Google **cannot see** your photo or video contents, filenames, dates, locations, albums, favorites, Locked
  Folder membership, or encryption key. Google **can see** your Google account, your IP address, the `Lelvo` folder,
  encrypted object sizes, upload and modification timestamps, and the number of objects stored.
  [Google's privacy policy](https://policies.google.com/privacy) applies.
- **Your own S3-compatible bucket (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO):** Your S3 provider **cannot
  see** your photo or video contents, encrypted metadata headers, filenames, dates, locations, or encryption key. Your
  S3 provider **can see** your bucket name, opaque object keys, approximate encrypted object sizes, request timestamps,
  and your IP address. Your chosen storage provider's privacy policy applies.
- **Encrypted Share Links (`lelvo.app/s/...#<key>`):** When you create an encrypted share link (hosted in your own
  Google Drive), the decryption key stays in the URL `#fragment`, which web browsers never send over HTTP to any
  server. The `lelvo.app` Cloudflare Worker **cannot see** the decryption key, the photo or video contents, filenames,
  or album title. To let browsers download encrypted bytes cleanly without cross-origin errors, the Worker streams
  ciphertext from Google Drive through `/s/blob/<id>`: Cloudflare **can see** the shared Drive file ID, approximate
  encrypted size, request time, and the viewer's IP address (Worker request observability logging is turned off).
  Anyone who receives the full link including `#key` can view and download the shared items until you revoke the link
  or it expires.
- **Apple App Store and Google Play (optional Lelvo Plus):** If you subscribe to Lelvo Plus, Apple or Google processes
  the payment and subscription status directly. Lelvo never receives your payment method, billing address, or store
  account email. [Apple's privacy policy](https://www.apple.com/legal/privacy/) or
  [Google's privacy policy](https://policies.google.com/privacy) applies.
- **Optional on-device AI model downloads (GitHub Releases):** If you choose to download an optional on-device AI
  search or face model hosted on GitHub Releases, GitHub sees a standard HTTPS download request (your IP address and
  the model file requested). Lelvo verifies the model's SHA-256 checksum locally before loading it. No photos or search
  queries are ever sent to GitHub.

## Google API Services User Data Policy (Limited Use)

Lelvo's use and transfer to any other app of information received from Google APIs adheres to the
[Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including
the Limited Use requirements. Because Lelvo has no servers, Google Drive data stays strictly between your device and
your own Google Drive and is never transferred to us or any third party, never used for advertising, and never used
to train AI or machine-learning models.

## On-device search, People & Pets, places and maps

All photo analysis runs privately on your device on photos already stored on that device. Lelvo never downloads cloud
photos for machine-learning indexing, skips Locked Folder photos, and never sends photos to any AI API.

- **Things, text (OCR), Smart Cleanup, and People & Pets:** On iPhone, iPad, and Mac these run locally via Apple's
  Vision framework, which sends nothing off-device. On Android these run locally via Android's built-in face detection
  and Google's bundled on-device ML Kit image labeler; Lelvo removes ML Kit's usage-telemetry component from the
  Android app so ML Kit sends nothing. See [Google's ML Kit terms](https://developers.google.com/ml-kit/terms).
- **Place names (Search, Memories, the map):** The app asks for the name of an area about 1 km across—Apple's
  geocoder on iPhone, iPad, and Mac, or Google's geocoder on Android. It sends only the rounded center of that area,
  never a photo or your exact location.
- **Maps:** Map tiles come from Apple Maps on iPhone, iPad, and Mac, and from [OpenFreeMap](https://openfreemap.org)
  on Android. Like any map, the map tile service sees which part of the world is on screen and your IP address.
- **Safe Share:** When you choose **Share without location & info**, Lelvo creates a temporary copy on your device
  with GPS coordinates, camera make/model, lens/serial tags, and timestamps stripped before opening your device's share
  sheet, and deletes the unstripped intermediate copy right away.

## The website's waiting list

If you joined the waiting list on the website, your email address and chosen device are stored in a Google Sheet that
only the maintainer can open, with the date you joined. They are used only to notify you about releases and never
shared or sold. To be removed, email [support@lelvo.app](mailto:support@lelvo.app). Google's
[privacy policy](https://policies.google.com/privacy) applies to the Sheet. The apps never collect your email.

## What stays on your device

- Your Telegram session (in an encrypted database), Google Drive refresh token (if connected), S3 access keys (if
  connected), and library encryption key—stored in the Apple Keychain or Android Keystore, readable only by Lelvo on
  this device.
- A local SQLite index of your library (names, dates, sizes, places, cloud file IDs) plus local caches for thumbnails,
  viewed items, offline travel favorites, search labels, People & Pets groups, and active share-link records. These are
  excluded from device cloud backups because your library can be rebuilt from your storage provider.
- A diagnostic log that never leaves your device unless you choose to share it. Phone numbers, API secrets, keys,
  channel IDs, and file IDs are redacted from it.

**Settings → Sign out and reset** deletes all local data, caches, S3 keys, share-link records, and People & Pets data
from the device, and so does uninstalling the app. It never deletes your library from Telegram, Google Drive, or S3.

## Keeping and deleting your data

- **On your device:** data stays until you use **Settings → Sign out and reset** or delete the app.
- **In your storage provider:** your library stays in your own Telegram, Google Drive, or S3 account until you delete
  it. You can delete your library from **Settings → Delete library** in Lelvo (on Telegram this deletes the private
  channel; on Google Drive this moves the `Lelvo` folder to Drive's Trash for 30 days; on S3 this deletes the library
  objects under your prefix), or manage it directly in your provider's dashboard.
- **Revoking access:** signing out removes this device's credentials without signing out other devices. You can revoke
  Lelvo completely anytime in Telegram (**Settings → Devices**), your Google Account (**Security → Third-party apps &
  services**), or by rotating/deleting your S3 access key. Turning off Photos access in device settings stops new
  backups.

## Permissions

- **Photos:** to read photos you choose to back up and save restored originals back. Limited access—or no Photos
  access—still lets you browse your cloud library.
- **Biometrics / device passcode (optional):** used locally by iOS, macOS, or Android to unlock Locked Folder or App
  Lock. Lelvo never sees your biometric data or device passcode.
- **Network:** to connect directly to your chosen storage provider (Telegram, Google Drive, or S3), map tiles, and
  optional model downloads.
- **Notifications (optional):** generated locally on your device to show backup progress or completion counts.
- **Android location in photos (`ACCESS_MEDIA_LOCATION`):** used locally to read GPS EXIF from your own photos for
  Places and the Map.

## Children

Lelvo is not directed at children under 13 and does not knowingly collect personal data from anyone.

## Changes

If this policy changes, the new version is published here with a new effective date, and the complete history is
visible in this repository.
