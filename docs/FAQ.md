# Questions and answers

Plain answers to what people ask before and after trusting Lelvo with their photos. Lelvo connects directly from your
device to your own cloud storage provider — **Google Drive**, **Dropbox**, **Microsoft OneDrive**, any **S3-compatible
bucket** (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO), your own **WebDAV server or NAS** (Nextcloud, Synology,
QNAP, Hetzner Storage Box), or a private channel in your own **Telegram** account.

- [How it works](#how-it-works)
- [Signing in](#signing-in)
- [Backing up](#backing-up)
- [Switching from Google Photos](#switching-from-google-photos)
- [When something goes wrong in Telegram](#when-something-goes-wrong-in-telegram)
- [Privacy and encryption](#privacy-and-encryption)
- [Storage on your device](#storage-on-your-device)
- [Restoring and new devices](#restoring-and-new-devices)
- [iPhone sideloading](#iphone-sideloading)
- [Mac](#mac)
- [Reporting a problem](#reporting-a-problem)

---

## How it works

**Where are my photos stored?**
In the cloud storage provider you choose:
- **Google Drive**: a private `Lelvo` folder in your own Drive (using only the restricted `drive.file` scope).
- **Dropbox / Microsoft OneDrive**: a private `Apps/Lelvo` App Folder (restricted to Lelvo's own files).
- **S3-compatible storage / WebDAV / NAS**: your own bucket or folder (Cloudflare R2, Backblaze B2, AWS S3, Wasabi,
  MinIO, Nextcloud, Synology, QNAP, Hetzner Storage Box, etc.).
- **Telegram**: a private channel in your own Telegram account ("Lelvo Library" unless you renamed it).

Every file is end-to-end encrypted on your device before upload. The storage format is documented in
[CLOUD_FORMAT.md](CLOUD_FORMAT.md), so your library isn't tied to this app.

**Does Lelvo have servers? Does it see my photos?**
No servers, and no. The app talks directly from your device to the storage provider you choose. The project has no way
to see your library, your encryption keys, your accounts or anything else.

**What happens if Lelvo stops being maintained? Can I still open my encrypted photos?**
Yes — your photos are never trapped in Lelvo. We plan to keep maintaining Lelvo for the long term, and because there
are no Lelvo servers, the app keeps working even if our website goes offline. If Lelvo ever stopped being developed,
both the app and its [storage format](CLOUD_FORMAT.md) are open source, and our standalone offline decryptor
([lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt)) lets you decrypt every original photo and video on your
own computer using your passphrase or recovery key — no Lelvo servers needed.

**Is this allowed by my storage providers?**
Yes. Lelvo uses each provider's official API with minimal scopes: Google Drive's non-sensitive `drive.file` scope,
Dropbox and OneDrive's restricted App Folder scopes, standard S3 and WebDAV protocols, and Telegram's
[API Terms of Service](https://core.telegram.org/api/terms) (with its own `api_id`, rate-limit pacing, and no AI
training or data collection).

**How does storage space work?**
You use the storage quota of the provider you connect (for example your Google One, Dropbox, OneDrive, S3/R2/B2,
home NAS, or Telegram account). Lelvo never charges you for storage space. Large videos are split into encrypted parts
automatically when needed and joined seamlessly on playback.

**Why "Not affiliated with Google, Dropbox, Microsoft, or Telegram"?**
Because it isn't. Lelvo is an independent open-source project. None of those providers make, review or support Lelvo.
Questions about your storage account go to your provider; questions about Lelvo come here.

---

## Signing in

**Why does it need my phone number?**
Telegram accounts are identified by phone number. Lelvo signs in to *your* account, like any Telegram app,
so that files go to your own channel. The number goes only to Telegram.

**The login code doesn't arrive.**
Telegram first sends it as a message to your other Telegram apps (look in the chat named "Telegram"), not by SMS.
If you have no other Telegram app signed in, wait for the option to receive it by SMS or call. Codes are 5 or 6
digits; some numbers get a word or phrase instead, and the code screen adapts to whichever Telegram sends.

**It asks for a password.**
That's your Telegram two-step verification password, the one you set in Telegram → Settings → Privacy and Security.
Lelvo never sees it after it is sent to Telegram.

**It says the app key was refused and asks for an `api_id` / `api_hash`.**
Telegram decides which apps may connect. If it ever refuses the key built into this copy of the app, you can keep
going with your own free key: log in at [my.telegram.org](https://my.telegram.org), open **API development tools**,
create an app (any name), and paste the two values. Your library isn't affected. Builds from source without keys
always ask for this.

**Does signing in log me out of my other Telegram apps?**
No. Lelvo is one more session, like Telegram Desktop. You'll see it in Telegram → Settings → Devices.

---

## Backing up

**What gets backed up?**
Photos, videos and Live Photos (both parts), as the original files, plus the edited version of anything you edited in
Photos. You can limit it to photos or videos, skip screenshots, include or exclude albums, or start from a date
(Settings → Backup options).

**Does it back up on its own?**
Yes, if **Back up new photos automatically** is on. It's offered at the end of setup and starts switched on. Lelvo backs
up when you open it, in short background moments, and overnight. If you switch it off, nothing uploads until you tap
**Back up now** (everything not yet backed up) or **Back up** on photos you picked.

**Why did backup stop on my Android phone?**
Android, and some phone makers, stop apps that run in the background. Open the Backup tab. If Lelvo can only see the photos you selected, new photos are not backed up until you allow all photos. If Android has stopped background use, or the phone has been saving battery since yesterday, tap Fix. That opens Lelvo's page in Settings. On a Samsung phone, also remove Lelvo from Sleeping apps. On Xiaomi, Redmi or POCO, also turn on Autostart. Force-stopping Lelvo stops automatic backup until you open Lelvo again.

**Why doesn't Lelvo back up in the background like Google Photos?**
Your photos are end-to-end encrypted before they leave your iPhone. iPhone only lets apps upload in the background
when the photo goes to the app maker's own server unencrypted. Google Photos can do that because Google can see your
photos. Lelvo can't, and won't.

So Lelvo backs up when you open it, in the short moments iPhone gives it now and then, and overnight. For faster
backup, a Shortcuts automation wakes Lelvo when you close Camera.

**How do I set up faster backup?**
Settings → Backup → **Faster backup** shows each step. In short: 1. Open **Shortcuts** and tap **Automation**.
2. Tap **+**. 3. Tap **App**. 4. Choose **Camera**, then **Done**. 5. Untick **Is Opened**, tick **Is Closed**.
6. Choose **Run Immediately** and turn off **Notify When Run**, then tap **Next**. 7. Search for **Lelvo**, tap
**Back Up New Photos**, then **Done**. Lelvo then shows **Working** in Settings.

**Why does a big backup need the app open?**
iOS lets apps run in the background only in short, system-controlled windows, and Telegram's connection can't use
iOS's background transfer service. Lelvo uploads while it's open; on iOS 26 and later, **Back up now**
continues in the background with progress on the Lock Screen; it also runs overnight while charging, and for about
25 seconds per Shortcuts run. Everything is saved as it goes, so each run continues where the last stopped.

**How do I make a big backup go through in one go?**
Plug in your iPhone, and before you start set **Settings → Display & Brightness → Auto-Lock → Never** (set it back
afterwards). On iOS 26, a locked iPhone that goes to sleep stops background work, a known iOS issue, so keeping it
awake keeps the backup running, even while you use other apps. Lelvo also keeps the screen on by itself while a backup
runs with the app open (Backup tab → *Keep iPhone awake while backing up*). If iOS pauses it anyway, open Lelvo and it
continues where it stopped.

**It says "Telegram asked to slow down".**
Telegram limits how fast any account may send. When it asks Lelvo to wait, the app waits exactly as long as
asked, then continues on its own. That's normal and protects your account. Lelvo also uploads at most two
files at a time on purpose.

**Some items failed.**
**Backup → Failed** lists every one with the reason and a **Retry** button. Common reasons: no internet, a photo
still downloading from iCloud Photos, or a file removed from the phone mid-upload.

**What's the "fast version" of a video?**
A small copy (1080p HEVC, about 2 Mbit/s, sound copied untouched) that your device makes while backing up a video,
stored next to the original in your Telegram. Telegram sends free accounts roughly 1 MB/s, while iPhone videos need
15–60 Mbit/s, so originals can't stream smoothly but the fast version opens in under a second and seeks instantly.
It adds about 10% to the video's size in Telegram. The original is never changed or replaced. Turn it off in
Settings → Backup options → *Make fast versions of videos*.

**How do I watch the original 4K?**
Tap the quality button at the top right of a cloud video (**1080p ⌄**) and choose *Play Original Quality*, or set
Settings → Backup options → *Play cloud videos* → *Original Quality* to always start with it. On a slow connection the
original may stop to load. Saving, sharing and Download a copy always use the original. Videos still on your device
always play from it.

**Older cloud videos have no fast version.**
Fast versions are made while backing up. For a video backed up before, tap the quality button → *Make Fast Version*:
it downloads the original once, converts it on your device and uploads the small copy.

**Why does saving a cloud video take a while?**
It downloads the full original (a minute of iPhone 4K is about 170–400 MB). At Telegram's usual ~1 MB/s for free accounts that's a few
minutes; the bar at the top shows the progress and lets you cancel. Telegram Premium raises the speed.

**Does it upload the same photo twice?**
No. Each photo is checked by its Photos identifier and its SHA-256 checksum, so copies are recognised even after a
reinstall or on another device. **Backup → Duplicates** finds anything that was already stored twice and removes only
the extra copies.

---

## Switching from Google Photos

**Can I move my Google Photos or Google Drive library to Lelvo?**
Yes. Google doesn't let an app read a whole library, so the way out is Google Takeout. Backup → **Import from Google
Photos** (or **Import from Google Drive**) explains each step. You download one zip at a time, and Lelvo uploads the
photos and videos straight to your Telegram library. Nothing is added to the Photos app.

**What should I choose in Google Takeout?**
Deselect all, then select only Google Photos, or only Drive. Send the download link by email, export once, file type
.zip, size 2 GB. A .tgz file won't open here. Request a new export and choose .zip.

**My phone doesn't have room for the whole library.**
Download the first zip and import it. When Lelvo says that zip is done, you can delete it and download the next one.
Delete asks you to confirm, and it only appears once every photo and video in that zip is in your Telegram library.
Lelvo never deletes a zip on its own. If the phone can't delete the file, delete it in Files.

**Some photos are waiting.**
A photo with no date from Google, and none in the file, waits in case its details are in a zip you haven't added yet.
When every zip is here, tap **That's all my files**. Those photos are imported with the date stored in the zip, and
listed under **Imported without a date from Google** so you can check them.

**What doesn't get imported?**
Only photos and videos. Everything else is listed under **Not imported (not a photo or video)** and is never uploaded.
Photos that didn't go through are listed under **Failed**.

**Will photos I already backed up from my phone be uploaded again?**
No. The same file is recognised and counted as already in your library. Google's albums and favourites are added to
it. Nothing is removed.

**A few things to know.**
Photos saved in Google's Storage saver quality are smaller copies, so they won't match the originals on your phone
and can appear twice. The Duplicates tool only catches exact copies. Google's export of an edited photo is sometimes
the edit only. Whatever Google gives is imported. Pixel motion photos import as one JPEG with the video inside, shown
as a still for now. A Live Photo or edited copy split across two zips imports as two separate items, and the delete
step names them.

---

## When something goes wrong in Telegram

Your backup is only as safe as the Telegram account and channel it lives in. None of the cases below ever delete
photos that are still on your phone: Lelvo only deletes from your phone when you ask it to, and iOS always
asks you to confirm.

**I deleted the library channel (or Telegram did).**
Every file in it is gone and can't be restored, by Lelvo or anyone else. When Lelvo re-scans the library
(Backup → Re-scan, or after a library switch), items that are still on your phone are marked failed with "Not found in the Telegram channel any more" and can be
backed up again with Retry, into a new library. Items that existed only in the channel are lost. This is why
[a second copy](#storage-on-your-device) of what you can't lose matters.

**I deleted some messages in the channel from the Telegram app.**
Those items are no longer backed up. After **Backup → Re-scan**, items still on your phone show as failed and Retry
uploads them again. Please don't edit, forward or delete messages in the library channel by hand.

**I renamed the channel.**
Nothing happens. Libraries are recognised by a pinned header message, not by their name. Don't unpin or delete that
header message.

**My Telegram account was deleted for inactivity.**
Telegram deletes accounts that don't come online for a set time, 18 months by default, and everything in them goes
with them ([Telegram FAQ: account self-destruction](https://telegram.org/faq#q-how-does-account-self-destruction-work)).
A deleted account can't be restored. To prevent it, Lelvo shows the current setting in Settings → Telegram
and can change it to the maximum Telegram allows, 2 years (730 days). You can also set it in the Telegram app under
Settings → Privacy and Security, in the "delete my account if away for" option. And open the Telegram app now and then.

**I deleted my Telegram account myself.**
Deleting an account "permanently removes all your messages and contacts", and channels you created are left without
an owner ([Telegram FAQ: deleting your account](https://telegram.org/faq#q-how-do-i-delete-my-account)). Treat the
library as gone. Download a copy first (Settings → Download a copy of your library).

**My account is frozen.**
Telegram freezes accounts that were restricted after reports from other users. A frozen account can still read its
chats but can't send messages or post content, and you can appeal in the Telegram app; if the restriction was a
mistake, the account is unfrozen ([Telegram FAQ: frozen accounts](https://telegram.org/faq#q-what-is-a-frozen-account)).
In Lelvo this means: browsing, viewing and downloading your library keep working, uploads fail with a message
about the frozen account, and backups resume once the account is unfrozen. Retry the failed items afterwards.

**My account is limited ("can only message mutual contacts").**
That's Telegram's anti-spam limit on messaging people who don't have your number. Telegram says to contact
[@SpamBot](https://t.me/SpamBot) if you think it was applied by mistake, and that first limits usually last a few days
([Telegram spam FAQ](https://telegram.org/faq_spam)). If Telegram also stops the account from creating a channel,
Lelvo says so and suggests using an existing channel or another account.

**My phone number was banned.**
Telegram bans numbers under its [Terms of Service](https://telegram.org/tos) and automated anti-abuse systems, which Lelvo doesn't control. Lelvo can't sign in to a banned number. Lelvo only posts to your own private channel, paces its uploads and follows Telegram's limits, but we can't guarantee Telegram won't restrict or ban an account. Keep a second copy of anything you can't afford to lose.

**I ended the Lelvo session from Telegram → Devices.**
Lelvo shows the sign-in screen again. Sign in with the same account and your library is still there.

**I changed my phone number in Telegram.**
Telegram lets you change your number and keep everything ([Telegram FAQ](https://telegram.org/faq#q-how-do-i-change-my-phone-number)).
Lelvo stays signed in; if you sign in again later, use the new number.

**I lost my phone number.**
Telegram sends login codes to your other signed-in Telegram apps first, so keep at least one other device signed in
(Telegram Desktop or a Mac, for example), and set up two-step verification with a recovery email in Telegram.

**Telegram is down or slow.**
Backups wait and continue later; nothing is lost. Items already on your phone stay viewable.

---

## Privacy and encryption

**Can Telegram see my photos?**
No. Every new library is end-to-end encrypted: Lelvo encrypts every file and caption on your device before upload
(AES-256-GCM, with a random library key locked by your passphrase through Argon2id). Telegram then stores only
unreadable `.cge` files. Details: [CLOUD_FORMAT.md](CLOUD_FORMAT.md#6-end-to-end-encryption).

Libraries created as **Standard** in earlier versions still open and back up as before. Their files are stored like
any Telegram cloud chat, which isn't end-to-end encrypted ([Telegram FAQ](https://telegram.org/faq#q-so-how-do-you-encrypt-data)).
To move to encryption, create a new library (Settings → Library → New library) and back up into it.

**Can I open my photos in the Telegram app?**
No. Telegram holds only encrypted files, so only Lelvo—or the standalone offline tool [lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt)—can open them with your passphrase or recovery key. Inside Lelvo you can download every original at any time with **Download a copy of your library**.

**What if Lelvo disappears or Telegram blocks third-party apps?**
Your photos stay recoverable. Export your private Telegram library channel from the official Telegram Desktop app (Machine-readable JSON + Files), then run [lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt) offline with your passphrase or recovery key to restore every original photo, video, date and filename—without Lelvo and without any Telegram API key.

**I forgot my passphrase.**
Unlock with the recovery key you saved when you created the library, then set a new passphrase (Settings → Library → Passphrase and recovery key).
If you lose both, nobody can open the encrypted files, including the people who make Lelvo. That's what end-to-end
means. Keep both in a password manager.

**Can I turn encryption off?**
No. Every new library is end-to-end encrypted, so there's nothing to choose and nothing to get wrong. An older
Standard library can't be converted in place; create a new library (Settings → Library → New library) and back up
into that one.

**What does Lelvo store on my device?**
Your Telegram session (encrypted), app keys and encryption key in the Keychain, a local index of your library, and
capped caches of thumbnails and viewed items. Everything is removed by **Settings → Sign out and reset** or by
deleting the app. See [PRIVACY.md](../PRIVACY.md).

**Are there ads or analytics?**
No ads, no analytics, no crash reporting, no tracking.

---

## Storage on your device

**Does it fill up my phone?**
No. Thumbnails (300 MB) and viewed photos and videos (1 GB) are capped and can be changed or cleared in
Settings → Storage. Clearing never touches your photos or your backup.

**I used Free Up Space but my storage didn't change.**
Removed items go to Photos → Recently Deleted for 30 days. Empty it to get the space back now.

**What does Free Up Space remove?**
Only items that Lelvo has just checked are completely in your Telegram channel with the right size, and that
weren't edited after their backup. Everything else is never offered. iOS asks you to confirm every deletion.

**How do I keep a second copy?**
Settings → **Download a copy of your library** saves every original (and edit, and Live Photo video) to a folder you
choose: Files, iCloud Drive, a USB drive or SSD, or a Mac folder. It's resumable and skips files already there.

---

## Restoring and new devices

**New phone, or reinstalled the app?**
Install, sign in with the same Telegram account, and choose your library. Lelvo reads the channel and
rebuilds everything: dates, places, albums, favourites and Live Photo pairs. Photos still on the phone are matched to
their backups, so they aren't uploaded again.

**Several devices, one library?**
Yes. Sign in on each; they all back up into, and show, the same library.

**Several libraries?**
Yes: Settings → Library lists every library in your account. Switch, rename or create one without signing out.

---

## iPhone sideloading

**The app stopped opening after a week.**
Apps signed with a free Apple ID expire after 7 days, as Apple's developer support
[confirms](https://developer.apple.com/forums/thread/92538). SideStore and AltStore refresh it automatically; with
Sideloadly, install the same IPA again. Installing over the old copy keeps your sign-in and data. Even a full reinstall
only means signing in again: the library is in Telegram.

**"Untrusted developer" or "Developer Mode required".**
Settings → General → VPN & Device Management → trust your Apple ID; and Settings → Privacy & Security → Developer
Mode → on, if iOS asks.

**Is it on the App Store?**
Yes. [Download Lelvo on the App Store](https://apps.apple.com/app/lelvo-photo-backup/id6831005023) for iPhone (iOS 17 or later).

---

## Mac

**Does the Mac back up its Photos library?**
Yes, the Photos library on that Mac, into the same Telegram library as your iPhone if you sign in with the same
account. With automatic backup on, it checks every hour while Lelvo is open, even with its window closed.

**"Apple could not verify Lelvo".**
Releases from 0.3.0 on are notarized and don't show this. For an older build or one made from source, open
**System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Lelvo, once.

**Where does it keep its files?**
`~/Library/Application Support/app.lelvo.mac` and `~/Library/Caches/app.lelvo.mac`.

---

## Reporting a problem

Settings → **Report a problem** attaches the log when you email or post in the Lelvo group, or use Settings → **Logs**
→ share. The log helps debug bugs we can't reproduce. Phone numbers, login codes, passwords, keys, channel IDs and
file IDs are removed automatically; photo file names and what the app was doing may still appear. Read the log before
you send it. Security problems go to [SECURITY.md](../SECURITY.md), never to a public issue.
