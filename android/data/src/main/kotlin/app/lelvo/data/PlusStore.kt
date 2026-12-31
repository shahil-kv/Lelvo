package app.lelvo.data

import android.app.Activity
import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.support.AppLog
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import java.text.NumberFormat
import java.util.Currency
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Controls which Lelvo Plus features ship in the current release (mirrors Swift `PlusReleaseFlags`).
 * All Plus features stay built and tested in the repository; each release flips the next wave's flag(s) to `true`.
 */
object PlusReleaseFlags {
    const val LOCKED_FOLDER = true
    const val FREE_UP_SPACE = true
    const val MULTIPLE_LIBRARIES = true
    const val MULTI_COPY = true
    const val S3_STORAGE = true
    const val WEBDAV_STORAGE = true
    const val ENCRYPTED_SHARING = false
    const val SMART_SEARCH = false
    const val SMART_CLEANUP = false
    const val PEOPLE = false
    const val MEMORIES_THEMES = false
    const val SELECTIVE_BACKUP = false
    const val OFFLINE_TRAVEL_AND_INSIGHTS = false
    const val METADATA_EDITOR = false
    const val RECOVERY_KEY_DRILL = false

    val isWave1Launch: Boolean
        get() = LOCKED_FOLDER && FREE_UP_SPACE && MULTIPLE_LIBRARIES && MULTI_COPY
            && !S3_STORAGE && !WEBDAV_STORAGE && !ENCRYPTED_SHARING
            && !SMART_SEARCH && !SMART_CLEANUP && !PEOPLE && !MEMORIES_THEMES
            && !SELECTIVE_BACKUP && !OFFLINE_TRAVEL_AND_INSIGHTS
            && !METADATA_EDITOR && !RECOVERY_KEY_DRILL
}

/** Contextual copy for the Lelvo Plus paywall sheet. */
enum class PlusFeature(
    val headline: String,
    val subtitle: String,
    val benefitTitle: String,
    val benefitDetail: String,
) {
    MultiCopy(
        headline = "Keep a second cloud copy",
        subtitle = "Back up each photo to two providers, check every part and repair missing copies.",
        benefitTitle = "Second cloud copy",
        benefitDetail = "Back up to two providers and repair missing files",
    ),
    MultipleLibraries(
        headline = "Keep separate libraries",
        subtitle = "Keep personal, work or family libraries separate across providers and switch anytime.",
        benefitTitle = "Multiple libraries",
        benefitDetail = "Keep personal, work or family libraries separate",
    ),
    LockedFolder(
        headline = "Keep private photos out of sight",
        subtitle = "Lock sensitive photos behind your screen lock, synced encrypted across your devices.",
        benefitTitle = "Locked Folder & App Lock",
        benefitDetail = "Keep private photos behind your screen lock",
    ),
    FreeUpSpace(
        headline = "Free up space safely",
        subtitle = "Verify every backed-up photo and reclaim space on this phone in one tap. Your cloud library stays untouched.",
        benefitTitle = "Free up space",
        benefitDetail = "Verify backed-up photos and reclaim storage on this phone",
    ),
    SmartSearch(
        headline = "Search objects and scenes in photos",
        subtitle = "Find beaches, pets, food and everyday objects, indexed privately on this phone.",
        benefitTitle = "Search objects & scenes",
        benefitDetail = "Find places, pets, food and objects on this phone",
    ),
    SmartCleanup(
        headline = "Clean up space safely",
        subtitle = "Review similar shots, old screenshots and large videos. Your cloud library stays untouched.",
        benefitTitle = "Smart Cleanup",
        benefitDetail = "Review similar shots, old screenshots and large videos",
    ),
    MemoriesThemes(
        headline = "Theme memories",
        subtitle = "Automatic stories for pets, trips, food and more, built on this phone.",
        benefitTitle = "Theme memories",
        benefitDetail = "Automatic stories for pets, trips, food and more",
    ),
    FolderBackup(
        headline = "Keep a local folder copy",
        subtitle = "Mirror your library into Year/Month folders on storage you own.",
        benefitTitle = "Local folder copy",
        benefitDetail = "Mirror your library into Year/Month folders",
    ),
    EncryptedSharing(
        headline = "Share photos privately",
        subtitle = "Create encrypted links on your own storage and revoke them anytime.",
        benefitTitle = "Encrypted share links",
        benefitDetail = "Share encrypted links from your own storage and revoke anytime",
    ),
    S3Storage(
        headline = "Back up to your own cloud or server",
        subtitle = "Connect Cloudflare R2, Backblaze B2, AWS S3, MinIO, Nextcloud, or your own NAS over WebDAV.",
        benefitTitle = "More clouds & your own server",
        benefitDetail = "Connect Cloudflare R2, Backblaze B2, S3, Nextcloud or WebDAV",
    ),
    SelectiveBackup(
        headline = "Choose what backs up and when",
        subtitle = "Skip screen recordings or messaging folders, and set quiet hours for uploads.",
        benefitTitle = "Selective backup rules",
        benefitDetail = "Skip clutter folders and schedule quiet hours",
    ),
    People(
        headline = "Group photos by people and pets",
        subtitle = "Find photos of family, friends and pets privately on this phone.",
        benefitTitle = "People & Pets",
        benefitDetail = "Group photos of family, friends and pets on this phone",
    ),
    MetadataEditor(
        headline = "Edit photo dates and places",
        subtitle = "Fix wrong photo dates and missing locations in your local library index.",
        benefitTitle = "Edit dates & places",
        benefitDetail = "Fix photo dates and locations in your library index",
    ),
    OfflineTravel(
        headline = "Keep favorites ready offline",
        subtitle = "Keep your favorite cloud photos cached on this phone for flights and areas without signal.",
        benefitTitle = "Offline Travel Mode",
        benefitDetail = "Keep favorite cloud photos cached offline on this phone",
    ),
}

/** A purchasable Lelvo Plus plan returned by Google Play Billing. */
data class PlusOffer(
    val productId: String,
    val formattedPrice: String,
    val priceAmountMicros: Long,
    val priceCurrencyCode: String,
    val hasFreeTrial: Boolean,
    val trialDurationText: String?,
    val trialCtaLabel: String?,
    val productDetails: ProductDetails,
    val offerToken: String?,
)

/**
 * Lelvo Plus entitlement on Android via Google Play Billing Library 8.x.
 * No Lelvo account server; entitlements are verified on-device from Google Play.
 */
class PlusStore(
    context: Context,
    private val isDebugBuild: Boolean = false,
) : PurchasesUpdatedListener {
    private val appContext = context.applicationContext
    private val p: SharedPreferences =
        appContext.getSharedPreferences("plus", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val stateLock = Any()

    // All guarded by stateLock so Play Billing's background callbacks and main-thread callers never race.
    private var playProductId: String? = null
    private var playEntitled: Boolean = false
    private var playAutoRenewing: Boolean? = null
    private var connecting: Boolean = false
    private var pendingUserRestore: Boolean = false
    private val acknowledgingTokens = mutableSetOf<String>()

    private val _isPlus = MutableStateFlow(computeEntitledLocked())
    val isPlus: StateFlow<Boolean> = _isPlus.asStateFlow()

    private val _activeProductId = MutableStateFlow<String?>(null)
    val activeProductId: StateFlow<String?> = _activeProductId.asStateFlow()

    private val _isAutoRenewing = MutableStateFlow<Boolean?>(null)
    val isAutoRenewing: StateFlow<Boolean?> = _isAutoRenewing.asStateFlow()

    private val _offers = MutableStateFlow<List<PlusOffer>>(emptyList())
    val offers: StateFlow<List<PlusOffer>> = _offers.asStateFlow()

    private val _productsLoaded = MutableStateFlow(false)
    val productsLoaded: StateFlow<Boolean> = _productsLoaded.asStateFlow()

    private val _productsLoadFailed = MutableStateFlow(false)
    val productsLoadFailed: StateFlow<Boolean> = _productsLoadFailed.asStateFlow()

    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    private val _errorMessage = MutableStateFlow<String?>(null)
    val errorMessage: StateFlow<String?> = _errorMessage.asStateFlow()

    private val _statusMessage = MutableStateFlow<String?>(null)
    val statusMessage: StateFlow<String?> = _statusMessage.asStateFlow()

    var debugUnlocked: Boolean
        get() = isDebugBuild && p.getBoolean(KEY_DEBUG, false)
        set(v) {
            if (!isDebugBuild) return
            p.edit().putBoolean(KEY_DEBUG, v).apply()
            refreshLocalState()
        }

    private val billingClient: BillingClient = BillingClient.newBuilder(appContext)
        .setListener(this)
        .enablePendingPurchases(
            PendingPurchasesParams.newBuilder()
                .enableOneTimeProducts()
                .enablePrepaidPlans()
                .build(),
        )
        .enableAutoServiceReconnection()
        .build()

    init {
        if (OFFERED) {
            startConnection()
        }
    }

    val yearlyOffer: PlusOffer? get() = _offers.value.firstOrNull { it.productId == YEARLY_ID }
    val monthlyOffer: PlusOffer? get() = _offers.value.firstOrNull { it.productId == MONTHLY_ID }

    fun offer(forProductId: String): PlusOffer? = _offers.value.firstOrNull { it.productId == forProductId }

    fun activePlanLabel(): String? = planLabel(_activeProductId.value, debugUnlocked)

    fun manageSubscriptionUrl(): String =
        manageSubscriptionUrl(appContext.packageName, _activeProductId.value)

    fun clearMessages() {
        _errorMessage.value = null
        _statusMessage.value = null
    }

    fun startConnection(userInitiatedRestore: Boolean = false) {
        if (!OFFERED) return
        if (billingClient.isReady) {
            queryProducts()
            queryActivePurchases(userInitiatedRestore = userInitiatedRestore)
            return
        }
        val shouldStart = synchronized(stateLock) {
            if (userInitiatedRestore) pendingUserRestore = true
            if (connecting) {
                false
            } else {
                connecting = true
                true
            }
        }
        if (!shouldStart) return

        billingClient.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                val restoreRequested = synchronized(stateLock) {
                    connecting = false
                    val r = pendingUserRestore
                    pendingUserRestore = false
                    r
                }
                if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                    queryProducts()
                    queryActivePurchases(userInitiatedRestore = restoreRequested)
                } else {
                    _productsLoaded.value = true
                    _productsLoadFailed.value = _offers.value.isEmpty()
                    if (restoreRequested) {
                        _busy.value = false
                        _errorMessage.value = "Couldn't reach Google Play. Check your connection and try again."
                    }
                    AppLog.warn("Plus: Play Billing setup failed (code=${result.responseCode})")
                }
            }

            override fun onBillingServiceDisconnected() {
                val restoreRequested = synchronized(stateLock) {
                    connecting = false
                    val r = pendingUserRestore
                    pendingUserRestore = false
                    r
                }
                if (restoreRequested) {
                    _busy.value = false
                    _errorMessage.value = "Couldn't reach Google Play. Try again."
                }
            }
        })
    }

    fun queryProducts() {
        if (!OFFERED) return
        _productsLoadFailed.value = false
        val subsParams = QueryProductDetailsParams.newBuilder()
            .setProductList(
                listOf(YEARLY_ID, MONTHLY_ID).map { id ->
                    QueryProductDetailsParams.Product.newBuilder()
                        .setProductId(id)
                        .setProductType(BillingClient.ProductType.SUBS)
                        .build()
                },
            )
            .build()

        billingClient.queryProductDetailsAsync(subsParams) { subsResult, subsResponse ->
            if (subsResult.responseCode == BillingClient.BillingResponseCode.OK) {
                val collected = mutableListOf<PlusOffer>()
                for (details in subsResponse.productDetailsList) {
                    val allOffers = details.subscriptionOfferDetails.orEmpty()
                    // Prefer an eligible free-trial offer (starts with a 0-cost phase followed by a paid phase),
                    // then the base plan (offerId == null), then the first available offer.
                    val offer = allOffers.firstOrNull { candidate ->
                        val p = candidate.pricingPhases.pricingPhaseList
                        p.firstOrNull()?.priceAmountMicros == 0L && p.any { it.priceAmountMicros > 0L }
                    } ?: allOffers.firstOrNull { it.offerId == null } ?: allOffers.firstOrNull() ?: continue

                    val phases = offer.pricingPhases.pricingPhaseList
                    val trialPhase = phases.firstOrNull()?.takeIf { it.priceAmountMicros == 0L }
                    val recurringPhase = phases.lastOrNull { it.priceAmountMicros > 0L } ?: phases.lastOrNull() ?: continue
                    val trialPeriod = trialPhase?.billingPeriod
                    collected += PlusOffer(
                        productId = details.productId,
                        formattedPrice = recurringPhase.formattedPrice,
                        priceAmountMicros = recurringPhase.priceAmountMicros,
                        priceCurrencyCode = recurringPhase.priceCurrencyCode,
                        hasFreeTrial = trialPhase != null,
                        trialDurationText = trialPeriod?.let { formatTrialDuration(it) },
                        trialCtaLabel = trialPeriod?.let { formatTrialCtaLabel(it) },
                        productDetails = details,
                        offerToken = offer.offerToken,
                    )
                }
                _offers.value = collected.sortedBy { offerSortOrder(it.productId) }
                _productsLoadFailed.value = collected.isEmpty()
            } else {
                _productsLoadFailed.value = _offers.value.isEmpty()
                AppLog.warn("Plus: couldn't query Play products (code=${subsResult.responseCode})")
            }
            _productsLoaded.value = true
        }
    }

    fun launchPurchase(activity: Activity, offer: PlusOffer) {
        if (_busy.value) return
        _busy.value = true
        _errorMessage.value = null
        _statusMessage.value = null
        val detailsParams = BillingFlowParams.ProductDetailsParams.newBuilder()
            .setProductDetails(offer.productDetails)
            .apply { offer.offerToken?.let { setOfferToken(it) } }
            .build()
        val flowParams = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(detailsParams))
            .build()
        val result = billingClient.launchBillingFlow(activity, flowParams)
        if (result.responseCode != BillingClient.BillingResponseCode.OK) {
            _busy.value = false
            _errorMessage.value = "Couldn't open Google Play billing. Try again."
            AppLog.warn("Plus: launchBillingFlow failed (code=${result.responseCode})")
        }
    }

    fun restore() {
        if (_busy.value) return
        _busy.value = true
        _errorMessage.value = null
        _statusMessage.value = null
        if (!billingClient.isReady) {
            startConnection(userInitiatedRestore = true)
        } else {
            queryActivePurchases(userInitiatedRestore = true)
        }
    }

    fun refresh() {
        refreshLocalState()
        if (!OFFERED) return
        if (billingClient.isReady) {
            if (_offers.value.isEmpty()) queryProducts()
            queryActivePurchases(userInitiatedRestore = false)
        } else {
            startConnection()
        }
    }

    override fun onPurchasesUpdated(result: BillingResult, purchases: MutableList<Purchase>?) {
        when (result.responseCode) {
            BillingClient.BillingResponseCode.OK -> {
                _busy.value = false
                if (purchases != null) {
                    handlePurchases(purchases, notifyActivated = true)
                } else {
                    queryActivePurchases(userInitiatedRestore = false)
                }
            }
            BillingClient.BillingResponseCode.USER_CANCELED -> {
                _busy.value = false
            }
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> {
                queryActivePurchases(userInitiatedRestore = true)
            }
            else -> {
                _busy.value = false
                _errorMessage.value = "Couldn't complete the purchase. Try again."
                AppLog.warn("Plus: onPurchasesUpdated failed (code=${result.responseCode})")
            }
        }
    }

    private fun queryActivePurchases(userInitiatedRestore: Boolean) {
        val subsParams = QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.SUBS)
            .build()
        billingClient.queryPurchasesAsync(subsParams) { subsResult, subsPurchases ->
            if (subsResult.responseCode == BillingClient.BillingResponseCode.OK) {
                val hasPending = handlePurchases(subsPurchases, notifyActivated = false)
                _busy.value = false
                if (userInitiatedRestore) {
                    when {
                        _isPlus.value -> _statusMessage.value = "Purchases restored."
                        hasPending -> _statusMessage.value = "Your purchase is still pending approval in Google Play."
                        else -> _errorMessage.value = "No Plus subscription found for this Google account."
                    }
                }
            } else {
                _busy.value = false
                AppLog.warn("Plus: queryPurchasesAsync failed (code=${subsResult.responseCode})")
                if (userInitiatedRestore) {
                    _errorMessage.value = "Couldn't reach Google Play. Check your connection and try again."
                }
            }
        }
    }

    /** Returns true if a matching Plus purchase is currently in `PENDING` state. */
    private fun handlePurchases(purchases: List<Purchase>, notifyActivated: Boolean): Boolean {
        val activeByProduct = mutableMapOf<String, Purchase>()
        var hasPending = false
        for (purchase in purchases) {
            val matched = purchase.products.filter { it in PRODUCT_IDS }
            if (matched.isEmpty()) continue
            when (purchase.purchaseState) {
                Purchase.PurchaseState.PURCHASED -> {
                    for (id in matched) {
                        activeByProduct[id] = purchase
                    }
                    if (!purchase.isAcknowledged) {
                        acknowledge(purchase)
                    }
                }
                Purchase.PurchaseState.PENDING -> hasPending = true
            }
        }
        val resolved = resolveActiveProduct(activeByProduct.keys)
        val matchedPurchase = resolved?.let { activeByProduct[it] }
        val entitledNow: Boolean
        synchronized(stateLock) {
            playProductId = resolved
            playEntitled = resolved != null
            playAutoRenewing = matchedPurchase?.isAutoRenewing
            entitledNow = playEntitled
        }
        refreshLocalState()
        if (notifyActivated) {
            if (entitledNow) {
                _statusMessage.value = "Lelvo Plus is active."
            } else if (hasPending) {
                _statusMessage.value = "Purchase is pending approval."
            }
        }
        return hasPending
    }

    private fun acknowledge(purchase: Purchase, attempt: Int = 1) {
        val token = purchase.purchaseToken
        if (attempt == 1) {
            val added = synchronized(stateLock) { acknowledgingTokens.add(token) }
            if (!added) return
        }
        scope.launch {
            val params = AcknowledgePurchaseParams.newBuilder()
                .setPurchaseToken(token)
                .build()
            billingClient.acknowledgePurchase(params) { result ->
                if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                    synchronized(stateLock) { acknowledgingTokens.remove(token) }
                    return@acknowledgePurchase
                }
                AppLog.warn("Plus: acknowledgePurchase failed (code=${result.responseCode}, attempt=$attempt)")
                val transient = result.responseCode == BillingClient.BillingResponseCode.SERVICE_DISCONNECTED ||
                    result.responseCode == BillingClient.BillingResponseCode.SERVICE_UNAVAILABLE ||
                    result.responseCode == BillingClient.BillingResponseCode.NETWORK_ERROR ||
                    result.responseCode == BillingClient.BillingResponseCode.ERROR
                if (transient && attempt < 3) {
                    scope.launch {
                        delay(if (attempt == 1) 1500L else 4000L)
                        acknowledge(purchase, attempt = attempt + 1)
                    }
                } else {
                    synchronized(stateLock) { acknowledgingTokens.remove(token) }
                }
            }
        }
    }

    private fun computeEntitledLocked(): Boolean = playEntitled || debugUnlocked

    private fun refreshLocalState() {
        val productId: String?
        val autoRenew: Boolean?
        val entitled: Boolean
        synchronized(stateLock) {
            productId = playProductId
            autoRenew = playAutoRenewing
            entitled = computeEntitledLocked()
        }
        _activeProductId.value = productId
        _isAutoRenewing.value = autoRenew
        _isPlus.value = entitled
    }

    companion object {
        /** Plus is enabled on `phase2_plus`. Free backup, restore and Free Up Space never depend on it. */
        const val OFFERED = true

        const val MONTHLY_ID = "lelvo_plus_monthly"
        const val YEARLY_ID = "lelvo_plus_yearly"
        val PRODUCT_IDS: Set<String> = setOf(YEARLY_ID, MONTHLY_ID)

        /** Google Play code redemption URL (supports promo codes such as LELVOFOUNDERS). */
        const val REDEEM_CODE_URL = "https://play.google.com/redeem"

        private const val KEY_DEBUG = "plusDebugUnlocked"

        internal fun offerSortOrder(productId: String): Int = when (productId) {
            YEARLY_ID -> 0
            MONTHLY_ID -> 1
            else -> 2
        }

        /** Prefer Yearly over Monthly if multiple entitlements are ever present. */
        internal fun resolveActiveProduct(productIds: Collection<String>): String? {
            val valid = productIds.filter { it in PRODUCT_IDS }
            if (YEARLY_ID in valid) return YEARLY_ID
            if (MONTHLY_ID in valid) return MONTHLY_ID
            return null
        }

        internal fun planLabel(productId: String?, debugUnlocked: Boolean): String? = when (productId) {
            YEARLY_ID -> "Yearly"
            MONTHLY_ID -> "Monthly"
            else -> if (debugUnlocked) "Debug" else null
        }

        /** Keeps current selection when available (or before offers load); otherwise picks first available SKU. */
        fun reconciledSelection(current: String, availableIds: Collection<String>): String {
            if (availableIds.isEmpty()) return current
            if (current in availableIds) return current
            return availableIds.minByOrNull { offerSortOrder(it) } ?: current
        }

        /** Dynamic percentage saved by choosing Yearly over 12 Monthly payments (rounded, only when >= 5%). */
        fun savingsPercent(yearlyMicros: Long, monthlyMicros: Long): Int? {
            val annualMonthly = monthlyMicros * 12L
            if (annualMonthly <= 0L || yearlyMicros <= 0L || yearlyMicros >= annualMonthly) return null
            val pct = ((1.0 - yearlyMicros.toDouble() / annualMonthly.toDouble()) * 100.0).roundToInt()
            return if (pct >= 5) pct else null
        }

        /** Formats yearly price divided by 12 in the offer's real currency (never hardcoded USD). */
        fun formatMonthlyEquivalent(yearlyMicros: Long, currencyCode: String): String? {
            if (yearlyMicros <= 0L || currencyCode.isBlank()) return null
            return runCatching {
                val fmt = NumberFormat.getCurrencyInstance()
                fmt.currency = Currency.getInstance(currencyCode)
                fmt.format(yearlyMicros / 1_000_000.0 / 12.0)
            }.getOrNull()
        }

        /** Noun phrase for subtitles & billing disclosures ("7 days", "1 month", "1 year"). */
        fun formatTrialDuration(isoPeriod: String): String? {
            val (unit, value) = parseIsoPeriod(isoPeriod) ?: return null
            return when (unit) {
                'D' -> if (value == 1) "1 day" else "$value days"
                'W' -> "${value * 7} days"
                'M' -> if (value == 1) "1 month" else "$value months"
                'Y' -> if (value == 1) "1 year" else "$value years"
                else -> null
            }
        }

        /** Hyphenated modifier for CTA labels ("Start 7-day free trial", "Start 1-month free trial"). */
        fun formatTrialCtaLabel(isoPeriod: String): String? {
            val (unit, value) = parseIsoPeriod(isoPeriod) ?: return null
            return when (unit) {
                'D' -> "$value-day"
                'W' -> "${value * 7}-day"
                'M' -> "$value-month"
                'Y' -> "$value-year"
                else -> null
            }
        }

        /** Parses Google Play ISO-8601 billing periods (P7D, P1W, P1M, P1Y) into unit + positive count. */
        private fun parseIsoPeriod(isoPeriod: String): Pair<Char, Int>? {
            val trimmed = isoPeriod.trim().uppercase()
            if (!trimmed.startsWith("P") || trimmed.length < 3) return null
            val unit = trimmed.last()
            if (unit !in charArrayOf('D', 'W', 'M', 'Y')) return null
            val value = trimmed.substring(1, trimmed.length - 1).toIntOrNull() ?: return null
            if (value <= 0) return null
            return unit to value
        }

        fun manageSubscriptionUrl(packageName: String, productId: String?): String =
            if (productId != null) {
                "https://play.google.com/store/account/subscriptions?sku=$productId&package=$packageName"
            } else {
                "https://play.google.com/store/account/subscriptions"
            }
    }
}
