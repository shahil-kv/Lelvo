# Terms of use

Effective 30 December 2026. Applies to the Lelvo apps for iPhone, iPad, Mac and Android, and to lelvo.app.

**In one sentence:** Lelvo is open-source software provided "as is" that backs up your photos directly from your
device to your own storage providers (Telegram, Google Drive, Dropbox, Microsoft OneDrive, your own S3-compatible
bucket, or your own WebDAV server/NAS); you are responsible for your storage accounts, your encryption key, and
keeping a second copy of anything you cannot afford to lose.

## What Lelvo is

Lelvo is an independent, open-source app maintained by [@shahil-kv](https://github.com/shahil-kv) and contributors. It
backs up your photos and videos directly from your device to your own storage account. Lelvo has no account servers or
photo servers and does not store, host, or receive your files.

By downloading or using Lelvo, you agree to these terms and to the [privacy policy](https://lelvo.app/privacy). If you
do not agree, do not use the app.

## Third-party storage providers and self-hosted servers

Telegram, Google Drive, Dropbox, Microsoft OneDrive, S3-compatible providers (such as Cloudflare R2, Backblaze B2, AWS
S3, Wasabi, or MinIO), and WebDAV or NAS hosts (such as Nextcloud, Synology, QNAP, or Hetzner Storage Box) are
independent services or servers that we do not own, operate, or control. Lelvo is not affiliated with, endorsed by, or
supported by Telegram, Google, Dropbox, Microsoft, or any S3, WebDAV, or NAS provider.

- Your use of each provider is governed by that provider's own terms, including
  [Telegram's Terms of Service](https://telegram.org/tos),
  [Google's Terms of Service](https://policies.google.com/terms),
  [Dropbox's Terms of Service](https://www.dropbox.com/terms),
  [Microsoft Services Agreement](https://www.microsoft.com/servicesagreement), and your S3 or WebDAV host's terms and
  billing rules.
- You are solely responsible for following each provider's terms, paying any storage, API, or egress fees charged by
  your providers (such as Google One, Dropbox, OneDrive, or S3/WebDAV charges), and keeping access to your accounts,
  credentials, two-step verification, and active sessions.
- If you connect a self-hosted S3 or WebDAV server or NAS, you are solely responsible for securing that server,
  maintaining valid HTTPS/TLS certificates, managing network access, and keeping hardware and drives healthy.
- Providers can change their policies, impose rate limits, restrict API access, charge fees, freeze, suspend, or ban
  accounts, or delete inactive accounts, channels, folders, or buckets at any time without notice to us.
- Even with end-to-end encryption enabled, providers can still observe service metadata such as your account identity,
  IP address, approximate encrypted file sizes, object counts, and upload/download timestamps. See the
  [privacy policy](https://lelvo.app/privacy) for the exact per-provider breakdown.
- While Lelvo paces uploads and honors provider rate limits, we cannot guarantee that any provider will keep your
  account active or keep your files available.

## Your data, Free Up Space, and encryption keys

- **Keep a second copy:** never rely on a single cloud account as the only copy of photos and videos you cannot afford
  to lose. Keep another backup (for example, using Multi-Copy across two independent providers, a local folder copy on
  Mac, or **Download a copy of your library**), especially before removing originals from your device with **Free up
  space**.
- **Second Copy (Multi-Copy):** If you enable Second Copy across two providers, both providers' terms and any storage
  or egress charges apply. Second Copy reduces single-provider risk, but you remain responsible for verifying both
  copies, keeping both accounts active, and safeguarding your encryption key.
- **Device deletions:** Lelvo only removes items from your device when you explicitly choose to do so and confirm the
  system prompt. Once removed from your device, recovery depends entirely on your storage accounts and your own
  backups.
- **Encryption passphrase and recovery key:** encrypted libraries can only be opened with your passphrase or recovery
  key. They never leave your device. If you lose both, nobody—including us—can decrypt or recover your files. Use
  **Test recovery key or passphrase** in Settings to verify your copy before you need it.

## Encrypted Share Links

- When you create an encrypted share link (`lelvo.app/s/...#<key>`), the encrypted copy is stored in your own storage
  account (currently Google Drive) and the decryption key is placed in the URL `#fragment`.
- You are solely responsible for the content you share, for who receives the link, and for revoking the link when you
  no longer want it accessible. Anyone with the complete URL (including `#key`) can view and download the shared items
  until the link expires or is revoked.
- Do not use `lelvo.app` share links to distribute illegal, infringing, or abusive content. We reserve the right to
  rate-limit or block abuse of the `lelvo.app` viewer proxy to keep the service reliable for everyone.

## Optional Lelvo Plus subscriptions

- Core photo backup, restore, and end-to-end encryption are free. Optional extra tools are available
  through **Lelvo Plus** auto-renewing subscriptions (Monthly or Yearly, with an optional free trial where offered)
  purchased through the Apple App Store or Google Play.
- Payment is charged to your Apple Account or Google Play account at confirmation of purchase (or at the end of a free
  trial if not canceled). Subscriptions renew automatically unless canceled at least 24 hours before the end of the
  current billing period or free trial. Any unused portion of a free trial, if offered, is forfeited when you purchase
  a subscription.
- You can manage or cancel your subscription anytime in your Apple Account Settings or Google Play Subscriptions.
  Billing, renewals, cancellations, and refunds are handled exclusively by Apple or Google under their respective store
  terms. Because Lelvo has no user-account server, subscriptions are tied to the store platform where you purchased
  them (your Apple Account across iPhone, iPad, and Mac, or your Google Account across Android devices).
- **No lock-in if you cancel:** if your Lelvo Plus subscription ends, your photos remain yours. Free backup, restore,
  existing libraries, and viewing items already inside your Locked Folder continue to work; only Plus-only actions
  (such as adding new Locked Folder items, mirroring new second copies, creating new share links, or running Plus
  scans) pause until you renew.

## Open-source license

Lelvo is free software licensed under the [GNU General Public License, version 3](LICENSE). Nothing in these terms
restricts the rights granted to you under that license.

## No warranty

To the fullest extent permitted by applicable law, Lelvo is provided **"as is"** and **"as available"**, without
warranty of any kind, whether express, implied, or statutory, including implied warranties of merchantability, fitness
for a particular purpose, non-infringement, accuracy, or uninterrupted availability. You use Lelvo at your own risk.

## Limitation of liability

To the fullest extent permitted by applicable law, the maintainer and contributors of Lelvo are not liable for any
direct, indirect, incidental, special, consequential, or punitive damages—including loss of photos, videos, data,
encryption keys, provider billing charges, or access to third-party accounts or servers (such as Telegram, Google,
Dropbox, Microsoft, S3, or WebDAV bans, freezes, suspensions, outages, or deletions)—arising out of or related to your
use of or inability to use Lelvo, even if advised of the possibility of such damages.

Where liability cannot be excluded by law, our total aggregate liability for any claim relating to Lelvo is limited to
the amount you paid us for the app in the 12 months before the claim arose, or zero if you used the app for free.
Nothing in these terms excludes or limits liability that cannot legally be excluded under applicable law (such as
fraud or mandatory consumer rights).

## Changes and contact

We may update these terms from time to time by publishing a new version here with a new effective date, with the full
history visible in this repository.

Questions: [support@lelvo.app](mailto:support@lelvo.app) or
[github.com/shahil-kv/Lelvo/issues](https://github.com/shahil-kv/Lelvo/issues).
