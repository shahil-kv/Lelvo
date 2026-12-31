package app.lelvo.core.onboarding

/**
 * Storage kinds that can back up a Lelvo library.
 *
 * Only kinds that actually ship in the current build are passed into [OnboardingCopy];
 * Release builds pass `[StorageKind.Telegram]` until additional providers ship (D-009).
 */
enum class StorageKind {
    Telegram,
    OwnCloud,
    S3,
    WebDAV,
    LelvoCloud,
}

/** The five pages of the welcome flow (phase-1-onboarding.md). */
enum class IntroStep {
    Hook,
    Compare,
    Features,
    Privacy,
    Memories,
}

/** A storage row shown on page 4 and in the in-app storage chooser. */
data class StorageCardCopy(
    val kind: StorageKind,
    val title: String,
    val detail: String,
    val badge: String,
    val chooserTitle: String,
)

/** One row in the "Storage Lelvo works with" section of the Independence sheet. */
data class IndependenceProvider(
    val kind: StorageKind,
    val name: String,
    val detail: String,
)

/** One row in the 8-row summary table on page 2. */
data class ComparisonSummaryRow(
    val label: String,
    val others: String,
)

/** Value shown in the "Most clouds" column of the full comparison sheet. */
sealed interface ComparisonCell {
    data object Check : ComparisonCell
    data class Label(val text: String) : ComparisonCell
}

/** One row in the 23-row full comparison sheet. */
data class ComparisonDetailRow(
    val title: String,
    val detail: String?,
    val lelvoSupported: Boolean,
    val others: ComparisonCell,
)

/** One group in the full comparison sheet (4 groups, 23 rows total). */
data class ComparisonGroup(
    val title: String,
    val rows: List<ComparisonDetailRow>,
)

/** Stable icon key for feature tiles and the "Everything Lelvo does" sheet. */
enum class FeatureIcon {
    CloudUpload,
    Storage,
    Duplicates,
    Restore,
    Play,
    Search,
    Memories,
    Map,
    AutoBackup,
    SecondCopy,
    Trash,
    Albums,
    Lock,
    Key,
    OpenSource,
    Devices,
    Import,
}

/** One tappable tile on page 3, with its detail sheet text. */
data class FeatureTileCopy(
    val icon: FeatureIcon,
    val title: String,
    val subtitle: String,
    val detailTitle: String,
    val detailBody: String,
)

/** One row in the 17-item "Everything Lelvo does" sheet. */
data class FeatureItemCopy(
    val icon: FeatureIcon,
    val title: String,
    val detail: String,
)

/** One group in the "Everything Lelvo does" sheet. */
data class FeatureGroupCopy(
    val title: String,
    val items: List<FeatureItemCopy>,
)

/** Provider-neutral FAQ entry shown in the "Questions?" sheet on page 4. */
data class OnboardingFaq(
    val question: String,
    val answer: String,
)

/**
 * Single source of truth for onboarding and storage-chooser copy on Android.
 *
 * Every line that names a storage kind is derived from [enabled], so Debug and Release builds
 * cannot drift and unshipped providers never appear in Release text.
 */
data class OnboardingCopy(
    val enabled: List<StorageKind>,
    val deviceName: String = "phone",
    /**
     * On-device things search ("beach" finds shore, ocean and sand) ships free in Android Release via ML Kit
     * `PhotoLabels` + `SearchMatcher` synonyms (F3). Kept as a flag for parity with Swift `OnboardingCopy`.
     */
    val thingsSearch: Boolean = true,
) {
    init {
        require(enabled.isNotEmpty()) { "At least one storage kind must be enabled." }
    }

    val distinctEnabled: List<StorageKind> = enabled.distinct()

    /** The five ordered pages of the welcome pager. */
    val steps: List<IntroStep> = listOf(
        IntroStep.Hook,
        IntroStep.Compare,
        IntroStep.Features,
        IntroStep.Privacy,
        IntroStep.Memories,
    )

    // Page 1: Hook
    val hookTitle: String = "One app for\nevery photo."
    val hookBody: String = "Back up every original, free up space, and keep it all private."
    val hookTrustLine: String = "End-to-end encrypted · Open source"
    val hookButton: String = "Get started"

    /**
     * Prominent disclosure on page 1 (Telegram API terms 2.2) whenever Telegram is enabled.
     * Always visible on page 1, followed inline by [hookLearnMoreLabel].
     */
    val hookFootnoteLead: String = if (StorageKind.Telegram in distinctEnabled) {
        "Lelvo uses the Telegram API and is part of the Telegram ecosystem. It's independent of every storage company."
    } else {
        "Lelvo is independent of every storage company."
    }
    val hookLearnMoreLabel: String = "Learn more"

    // Page 1 sheet: Independent, by design
    val independenceTitle: String = "Independent, by design"
    val independenceBody: String =
        "Lelvo is an independent, open-source app. It isn't made, endorsed or approved by any storage company, and none of them can open your photos."
    val independenceSectionTitle: String = "Storage Lelvo works with"
    val independenceProviders: List<IndependenceProvider> = distinctEnabled.map { kind ->
        when (kind) {
            StorageKind.Telegram -> IndependenceProvider(
                kind = kind,
                name = "Telegram",
                detail = "Lelvo uses the Telegram API and is part of the Telegram ecosystem. Not made, reviewed or approved by Telegram.",
            )
            StorageKind.OwnCloud -> IndependenceProvider(
                kind = kind,
                name = "Your own cloud",
                detail = "Not affiliated with or endorsed by Google or any other cloud provider.",
            )
            StorageKind.S3 -> IndependenceProvider(
                kind = kind,
                name = "Cloud Storage (S3)",
                detail = "Connect your own Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO bucket.",
            )
            StorageKind.WebDAV -> IndependenceProvider(
                kind = kind,
                name = "Personal Server (WebDAV)",
                detail = "Connect your own Nextcloud, Synology NAS, Hetzner Storage Box, or WebDAV server.",
            )
            StorageKind.LelvoCloud -> IndependenceProvider(
                kind = kind,
                name = "Lelvo Cloud",
                detail = "Encrypted on your $deviceName before upload. Lelvo cannot open your photos.",
            )
        }
    }

    // Page 2: How Lelvo compares
    val compareTitle: String = "How Lelvo compares"
    val compareBody: String = "What you get, next to most photo clouds."
    val compareLelvoColumn: String = "Lelvo"
    val compareOthersColumn: String = "Most clouds"
    val compareLinkLabel: String = "See the full comparison"
    val fullCompareTitle: String = "Lelvo and other photo clouds"

    val compareSummaryRows: List<ComparisonSummaryRow> = listOf(
        ComparisonSummaryRow("End-to-end encrypted, always", "Usually not"),
        ComparisonSummaryRow("Choose where it's stored", "No"),
        ComparisonSummaryRow("Every original, full quality", "Not always"),
        ComparisonSummaryRow("No ads, no tracking", "Not always"),
        ComparisonSummaryRow("Keep a second copy on a drive (on Mac)", "Rarely"),
        ComparisonSummaryRow("Import from another photo service", "Rarely"),
        ComparisonSummaryRow("Readable without the app", "Rarely"),
        ComparisonSummaryRow("Open source", "Rarely"),
    )

    private val storageChoiceDetail: String = run {
        val labels = distinctEnabled.map { kind ->
            when (kind) {
                StorageKind.Telegram -> "an account you already have"
                StorageKind.OwnCloud -> "your own cloud"
                StorageKind.S3 -> "your own S3 bucket"
                StorageKind.WebDAV -> "your own server or NAS"
                StorageKind.LelvoCloud -> "Lelvo Cloud"
            }
        }
        val joined = when (labels.size) {
            1 -> labels[0]
            2 -> "${labels[0]} or ${labels[1]}"
            else -> "${labels.dropLast(1).joinToString(", ")}, or ${labels.last()}"
        }
        joined.replaceFirstChar { it.uppercase() }
    }

    val fullCompareGroups: List<ComparisonGroup> = listOf(
        ComparisonGroup(
            title = "Privacy",
            rows = listOf(
                ComparisonDetailRow("End-to-end encrypted, always", "No setting to turn it off", true, ComparisonCell.Label("Usually not")),
                ComparisonDetailRow("Locked on your $deviceName before upload", null, true, ComparisonCell.Label("Usually not")),
                ComparisonDetailRow("Search runs on your $deviceName", "Your photos aren't scanned in the cloud", true, ComparisonCell.Label("Often in the cloud")),
                ComparisonDetailRow("No ads, no tracking", null, true, ComparisonCell.Label("Not always")),
                ComparisonDetailRow("Open source", "Anyone can check the code", true, ComparisonCell.Label("Rarely")),
            ),
        ),
        ComparisonGroup(
            title = "Storage",
            rows = listOf(
                ComparisonDetailRow("Choose where it's stored", storageChoiceDetail, true, ComparisonCell.Label("No")),
                ComparisonDetailRow("Every original, full quality", "Nothing compressed", true, ComparisonCell.Label("Not always")),
                ComparisonDetailRow("Readable without the app", "A documented format", true, ComparisonCell.Label("Rarely")),
                ComparisonDetailRow("Download everything, any time", null, true, ComparisonCell.Check),
                ComparisonDetailRow("Keep a second copy on a drive (on Mac)", "External drive or NAS", true, ComparisonCell.Label("Rarely")),
            ),
        ),
        ComparisonGroup(
            title = "Photos and videos",
            rows = listOf(
                ComparisonDetailRow("Phone and cloud in one timeline", null, true, ComparisonCell.Check),
                ComparisonDetailRow("Free up space safely", "Only what's checked as backed up", true, ComparisonCell.Check),
                ComparisonDetailRow("Search by places, dates and kinds", null, true, ComparisonCell.Check),
                ComparisonDetailRow("Memories and a map", null, true, ComparisonCell.Check),
                ComparisonDetailRow("Albums and favorites", "Stay in sync with your gallery", true, ComparisonCell.Check),
                ComparisonDetailRow("Duplicates and similar photos", null, true, ComparisonCell.Label("Sometimes")),
                ComparisonDetailRow("Videos play at once", "No full download", true, ComparisonCell.Check),
                ComparisonDetailRow("Motion Photos kept", null, true, ComparisonCell.Check),
                ComparisonDetailRow("Import from another photo service", null, true, ComparisonCell.Label("Rarely")),
            ),
        ),
        ComparisonGroup(
            title = "Where others are ahead",
            rows = listOf(
                ComparisonDetailRow("Search by faces and people", null, false, ComparisonCell.Check),
                ComparisonDetailRow("Edit photos in the app", "Use your gallery app for edits", false, ComparisonCell.Check),
                ComparisonDetailRow("Web app", null, false, ComparisonCell.Check),
                ComparisonDetailRow("Shared albums", null, false, ComparisonCell.Check),
            ),
        ),
    )

    // Page 3: Everything in one app
    val featuresTitle: String = "Everything in one app"
    val featuresBody: String = "Tap any feature to learn more."
    val featuresLinkLabel: String = "See everything Lelvo does"
    val everythingTitle: String = "Everything Lelvo does"
    val everythingFootnote: String = ""

    val featureTiles: List<FeatureTileCopy> = listOf(
        FeatureTileCopy(
            icon = FeatureIcon.CloudUpload,
            title = "Every original, backed up",
            subtitle = "Full quality, nothing compressed",
            detailTitle = "Every original, backed up",
            detailBody = "The same files you took, at full quality, with their dates, places, albums, favorites and Motion Photos. Big videos are split automatically.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Storage,
            title = "Free up space safely",
            subtitle = "Only what's backed up",
            detailTitle = "Free up space safely",
            detailBody = "Remove photos from your $deviceName only when you choose, and only after Lelvo checks each one is complete in your backup. They stay in your $deviceName's trash for 30 days.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Duplicates,
            title = "Duplicates and similar",
            subtitle = "Pick the extras to delete",
            detailTitle = "Duplicates and similar photos",
            detailBody = "Lelvo finds exact copies and near-identical shots. You pick the extras to delete, and see each one marked before anything goes.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Restore,
            title = "Easy restore",
            subtitle = "Everything on a new phone",
            detailTitle = "Easy restore",
            detailBody = "Sign in on a new iPhone, Mac or Android phone, pick your library, unlock it, and everything is there.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Play,
            title = "Videos play at once",
            subtitle = "No full download",
            detailTitle = "Videos play at once",
            detailBody = "Long videos start in a moment, streamed from your backup without a full download. Playback speed works too.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Search,
            title = "Find any photo",
            subtitle = "Places, dates and kinds",
            detailTitle = "Find any photo",
            detailBody = if (thingsSearch) {
                "Search by place, date, album and kind of photo. Searching \u201Cbeach\u201D also finds shore, ocean and sand. It all runs on your $deviceName."
            } else {
                "Search by place, date, album and kind of photo. It all runs on your $deviceName."
            },
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Memories,
            title = "Your best days",
            subtitle = "Picked for you",
            detailTitle = "Your best days",
            detailBody = "Memories gathers your best days and trips, picked for you on your $deviceName.",
        ),
        FeatureTileCopy(
            icon = FeatureIcon.Map,
            title = "Every trip on a map",
            subtitle = "See where you were",
            detailTitle = "Every trip on a map",
            detailBody = "See every photo where it was taken, from the place saved in each photo.",
        ),
    )

    val everythingGroups: List<FeatureGroupCopy> = listOf(
        FeatureGroupCopy(
            title = "Backup",
            items = listOf(
                FeatureItemCopy(FeatureIcon.CloudUpload, "Every original, backed up", "Full quality, with dates, places, albums and Motion Photos"),
                FeatureItemCopy(FeatureIcon.AutoBackup, "Automatic backup", "New photos are backed up in the background"),
                FeatureItemCopy(FeatureIcon.Restore, "Easy restore", "Sign in on a new phone and everything is there"),
                FeatureItemCopy(FeatureIcon.SecondCopy, "A second copy on a drive (on Mac)", "External drive, NAS or folder"),
            ),
        ),
        FeatureGroupCopy(
            title = "Space",
            items = listOf(
                FeatureItemCopy(FeatureIcon.Storage, "Free up space safely", "Only items checked as backed up, and you confirm each time"),
                FeatureItemCopy(FeatureIcon.Duplicates, "Duplicates and similar photos", "Pick the extras to delete"),
                FeatureItemCopy(FeatureIcon.Trash, "Recently Deleted on all devices", "Change your mind for 30 days"),
            ),
        ),
        FeatureGroupCopy(
            title = "Find and relive",
            items = listOf(
                FeatureItemCopy(FeatureIcon.Search, "Search", "Places, dates and kinds of photos, on your $deviceName"),
                FeatureItemCopy(FeatureIcon.Memories, "Memories", "Your best days, picked for you"),
                FeatureItemCopy(FeatureIcon.Map, "Map", "Every photo where it was taken"),
                FeatureItemCopy(FeatureIcon.Albums, "Albums and favorites", "Stay in sync with your gallery"),
                FeatureItemCopy(FeatureIcon.Play, "Videos play at once", "Streamed, with playback speed"),
            ),
        ),
        FeatureGroupCopy(
            title = "Privacy",
            items = listOf(
                FeatureItemCopy(FeatureIcon.Lock, "End-to-end encrypted, always", "Locked on your $deviceName before upload"),
                FeatureItemCopy(FeatureIcon.Key, "Passphrase and recovery key", "Saved in your password manager if you like"),
                FeatureItemCopy(FeatureIcon.OpenSource, "Open source", "Anyone can check how it works"),
            ),
        ),
        FeatureGroupCopy(
            title = "Everywhere",
            items = listOf(
                FeatureItemCopy(FeatureIcon.Devices, "iPhone, Mac and Android", "One library on all of them"),
                FeatureItemCopy(FeatureIcon.Import, "Import from another photo service", "Bring your old library with you"),
            ),
        ),
    )

    // Page 4: End-to-end encrypted. Always.
    val privacyTitle: String = "End-to-end encrypted.\nAlways."
    val privacyBody: String =
        "Every photo is locked on your $deviceName before upload, on any storage you choose."
    val privacyQuestionsLabel: String = "Questions?"
    val privacyQuestionsTitle: String = "Questions"
    val privacyQuestionsSubtitle: String =
        "Straight answers, including the parts that aren't in our favor."

    val storageCards: List<StorageCardCopy> = distinctEnabled.map { kind ->
        when (kind) {
            StorageKind.Telegram -> StorageCardCopy(
                kind = kind,
                title = "An account you already have",
                detail = "No storage bill. Uses your own Telegram account.",
                badge = "No storage bill",
                chooserTitle = "Telegram",
            )
            StorageKind.OwnCloud -> StorageCardCopy(
                kind = kind,
                title = "Your own cloud",
                detail = "Uses the storage plan you have there.",
                badge = "Your storage",
                chooserTitle = "Google Drive",
            )
            StorageKind.S3 -> StorageCardCopy(
                kind = kind,
                title = "Cloud Storage (S3)",
                detail = "Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO.",
                badge = "Plus",
                chooserTitle = "Cloud Storage (S3)",
            )
            StorageKind.WebDAV -> StorageCardCopy(
                kind = kind,
                title = "Personal Server (WebDAV)",
                detail = "Nextcloud, Synology NAS, Hetzner Storage Box, or custom server.",
                badge = "Plus",
                chooserTitle = "Personal Server",
            )
            StorageKind.LelvoCloud -> StorageCardCopy(
                kind = kind,
                title = "Lelvo Cloud",
                detail = "We store your encrypted library for you.",
                badge = "Pro",
                chooserTitle = "Lelvo Cloud",
            )
        }
    }

    /** Straight answers shown in the "Questions?" sheet on page 4. */
    val faqs: List<OnboardingFaq> = buildList {
        add(
            OnboardingFaq(
                question = "Can Lelvo see my photos?",
                answer = "No. Every photo is locked on your $deviceName before upload, and only your passphrase opens it. We have no way to see your library.",
            ),
        )
        add(
            OnboardingFaq(
                question = "Can the storage company see them?",
                answer = "No. Wherever you keep your library, it only stores files it can't open.",
            ),
        )
        add(
            OnboardingFaq(
                question = "Will Lelvo delete photos from my $deviceName?",
                answer = "Only when you choose Free Up Space, and only items Lelvo has checked are complete in your backup. You confirm every deletion, and they stay in your $deviceName's trash for 30 days.",
            ),
        )
        add(
            OnboardingFaq(
                question = "What does storage cost?",
                answer = buildString {
                    append("It depends on where you keep your library.")
                    if (StorageKind.Telegram in distinctEnabled) {
                        append(" With an account you already have, there's no storage bill.")
                    }
                    if (StorageKind.OwnCloud in distinctEnabled) {
                        append(" With your own cloud, it uses your plan there.")
                    }
                    if (StorageKind.LelvoCloud in distinctEnabled) {
                        append(" With Lelvo Cloud, you pick a plan in the app.")
                    }
                },
            ),
        )
        add(
            OnboardingFaq(
                question = "What if I forget my passphrase?",
                answer = "Your recovery key opens the library and lets you set a new passphrase. If you lose both, nobody can open your photos, including us. Keep them in a password manager.",
            ),
        )
        add(
            OnboardingFaq(
                question = "What if I lose my storage account?",
                answer = "Your library goes with it. For a second copy, download a copy of your library to a drive or folder at any time.",
            ),
        )
        add(
            OnboardingFaq(
                question = "What if Lelvo stops being developed?",
                answer = "Your photos stay where you keep them, as normal files in a documented format. The code is open source, so anyone can keep it going.",
            ),
        )
        if (StorageKind.Telegram in distinctEnabled) {
            add(
                OnboardingFaq(
                    question = "Is Lelvo made by Telegram?",
                    answer = "No. Lelvo uses the Telegram API and is part of the Telegram ecosystem, but it's an independent project, not made or approved by Telegram.",
                ),
            )
        }
    }

    // Page 5: Memories & numbers
    val numbersTitle: String = "Your library in numbers"
    val numbersSubtitle: String =
        "Counted on this $deviceName. Nothing is uploaded until you turn on backup."
    val numbersPermissionNote: String =
        "Choose Allow all so every photo is shown and ready to back up. You can change it in Settings at any time."
    val numbersDeniedTitle: String = "No access to photos"
    val numbersDeniedBody: String =
        "You can still open Lelvo and turn on backup later. To see and back up this $deviceName's photos, allow access in Settings."
    val numbersAskButton: String = "Continue"
    val numbersFinishButton: String = "Start using Lelvo"
    val memoriesHeadline: String = "memories. Let's keep them safe."
    val numbersSpaceNote: String =
        "You can free that space once it's backed up. Counted on this $deviceName; nothing is uploaded yet."

    /**
     * The page before Google's sign-in opens (phase-3-drive.md, flow step 2; Google API Services User Data Policy:
     * say what Lelvo accesses, in context). Mirrors Swift `OnboardingCopy.DriveSetup`.
     */
    data class DriveSetup(
        val title: String = "Back up to Google Drive",
        val body: String = "Lelvo makes a folder named Lelvo in your Google Drive, with your library inside. It can see only the files it puts there.",
        val points: List<String> = listOf(
            "Everything in it is end-to-end encrypted. Google can't see your photos.",
            "You can rename or move the folder. Please don't edit the files inside.",
            "It uses the storage plan you have in Google Drive.",
        ),
        val button: String = "Continue with Google",
        val footnote: String = "Not affiliated with or endorsed by Google.",
    )

    val driveSetup: DriveSetup = DriveSetup()

    // In-app no-storage timeline card & chooser (Task 1.7)
    val backupCardTitle: String = "Back up your photos"
    val backupCardBody: String = "Choose where to keep them."
    val backupCardButton: String = "Turn on backup"

    val chooserTitle: String = "Choose where to back up"
    val chooserSubtitle: String =
        "Your photos are locked on your $deviceName before upload. You can change or add storage later."

    companion object {
        /** Release builds ship with Telegram and Google Drive. */
        val release: OnboardingCopy = OnboardingCopy(listOf(StorageKind.Telegram, StorageKind.OwnCloud))

        /** Parses a comma-separated debug override like `"telegram,ownCloud"`. */
        fun fromDebugSpec(spec: String?): OnboardingCopy {
            if (spec.isNullOrBlank()) return release
            val parsed = spec.split(',').mapNotNull { token ->
                when (token.trim().lowercase()) {
                    "telegram" -> StorageKind.Telegram
                    "owncloud", "drive", "cloud" -> StorageKind.OwnCloud
                    "lelvocloud", "pro" -> StorageKind.LelvoCloud
                    else -> null
                }
            }
            return if (parsed.isEmpty()) release else OnboardingCopy(parsed)
        }
    }
}
