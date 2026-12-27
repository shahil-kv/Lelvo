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

/** Contextual copy for the Lelvo Plus paywall sheet. */
enum class PlusFeature(val headline: String, val subtitle: String) {
    MultiCopy(
        headline = "Keep a second cloud copy",
        subtitle = "Back up each photo to two providers, check every part and repair missing copies.",
    ),
    MultipleLibraries(
        headline = "Keep separate libraries",
        subtitle = "Keep personal, work or family libraries separate across providers and switch anytime.",
    ),
    LockedFolder(
        headline = "Keep private photos out of sight",
        subtitle = "Lock sensitive photos behind your screen lock, synced encrypted across your devices.",
    ),
    SmartSearch(
        headline = "Search text and scenes in photos",
        subtitle = "Find text inside receipts, documents and screenshots, indexed privately on this phone.",
    ),
    SmartCleanup(
        headline = "Clean up space safely",
        subtitle = "Review similar shots, old screenshots and large videos. Your cloud library stays untouched.",
    ),
    MemoriesThemes(
        headline = "Theme memories",
        subtitle = "Automatic stories for pets, trips, food and more, built on this phone.",
    ),
    FolderBackup(
        headline = "Keep a local folder copy",
        subtitle = "Mirror your library into Year/Month folders on storage you own.",
    ),
    EncryptedSharing(
        headline = "Share photos privately",
        subtitle = "Create encrypted links on your own storage and revoke them anytime.",
    ),
    S3Storage(
        headline = "Back up to your own cloud",
        subtitle = "Connect your Cloudflare R2, Backblaze B2, AWS S3 or MinIO bucket.",
    ),
    SelectiveBackup(
        headline = "Choose what backs up and when",
        subtitle = "Skip screen recordings or messaging folders, and set quiet hours for uploads.",
    ),
    People(
        headline = "Group photos by people and pets",
        subtitle = "Find photos of family, friends and pets privately on this phone.",
    ),
    MetadataEditor(
        headline = "Edit photo dates and places",
        subtitle = "Fix camera dates and locations, synced encrypted across your devices.",
    ),
}

/** A purchasable Lelvo Plus plan returned by Google Play Billing. */
data class PlusOffer(
    val productId: String,
    val formattedPrice: String,
    val priceAmountMicros: Long,
    val priceCurrencyCode: String,
    val hasFreeTrial: Boolean,
    val trialDays: Int?,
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

    private var playProductId: String? = null
    private var playEntitled: Boolean = false

    private val _isPlus = MutableStateFlow(computeEntitled())
    val isPlus: StateFlow<Boolean> = _isPlus.asStateFlow()

    private val _activeProductId = MutableStateFlow<String?>(null)
    val activeProductId: StateFlow<String?> = _activeProductId.asStateFlow()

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

    fun activePlanLabel(): String? = planLabel(_activeProductId.value, debugUnlocked)

    fun manageSubscriptionUrl(): String =
        manageSubscriptionUrl(appContext.packageName, _activeProductId.value)

    fun clearMessages() {
        _errorMessage.value = null
        _statusMessage.value = null
    }

    fun startConnection() {
        if (!OFFERED) return
        if (billingClient.isReady) {
            queryProducts()
            queryActivePurchases(userInitiatedRestore = false)
            return
        }
        billingClient.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                    queryProducts()
                    queryActivePurchases(userInitiatedRestore = false)
                } else {
                    _productsLoaded.value = true
                    _productsLoadFailed.value = _offers.value.isEmpty()
                    AppLog.warn("Plus: Play Billing setup failed (code=${result.responseCode})")
                }
            }

            override fun onBillingServiceDisconnected() {
                // Auto-reconnection is enabled on the BillingClient builder; next call reconnects.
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
                    // Prefer an eligible free-trial offer, then the base plan (offerId == null), then first.
                    val offer = allOffers.firstOrNull { candidate ->
                        candidate.pricingPhases.pricingPhaseList.any { it.priceAmountMicros == 0L }
                    } ?: allOffers.firstOrNull { it.offerId == null } ?: allOffers.firstOrNull() ?: continue

                    val phases = offer.pricingPhases.pricingPhaseList
                    val trialPhase = phases.firstOrNull { it.priceAmountMicros == 0L }
                    val recurringPhase = phases.lastOrNull { it.priceAmountMicros > 0L } ?: phases.lastOrNull() ?: continue
                    collected += PlusOffer(
                        productId = details.productId,
                        formattedPrice = recurringPhase.formattedPrice,
                        priceAmountMicros = recurringPhase.priceAmountMicros,
                        priceCurrencyCode = recurringPhase.priceCurrencyCode,
                        hasFreeTrial = trialPhase != null,
                        trialDays = trialPhase?.billingPeriod?.let { parseTrialDays(it) },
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
            _errorMessage.value = "Couldn't open Google Play billing. Try again."
            AppLog.warn("Plus: launchBillingFlow failed (code=${result.responseCode})")
        }
    }

    fun restore() {
        _busy.value = true
        _errorMessage.value = null
        _statusMessage.value = null
        if (!billingClient.isReady) {
            billingClient.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(result: BillingResult) {
                    if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                        queryActivePurchases(userInitiatedRestore = true)
                    } else {
                        _busy.value = false
                        _errorMessage.value = "Couldn't reach Google Play. Check your connection and try again."
                    }
                }

                override fun onBillingServiceDisconnected() {
                    _busy.value = false
                }
            })
        } else {
            queryActivePurchases(userInitiatedRestore = true)
        }
    }

    fun refresh() {
        refreshLocalState()
        if (!OFFERED) return
        if (billingClient.isReady) {
            queryActivePurchases(userInitiatedRestore = false)
        } else {
            startConnection()
        }
    }

    override fun onPurchasesUpdated(result: BillingResult, purchases: MutableList<Purchase>?) {
        when (result.responseCode) {
            BillingClient.BillingResponseCode.OK -> {
                if (purchases != null) {
                    handlePurchases(purchases, notifyActivated = true)
                }
            }
            BillingClient.BillingResponseCode.USER_CANCELED -> Unit
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> {
                queryActivePurchases(userInitiatedRestore = true)
            }
            else -> {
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
                handlePurchases(subsPurchases, notifyActivated = false)
            } else {
                AppLog.warn("Plus: queryPurchasesAsync failed (code=${subsResult.responseCode})")
            }
            _busy.value = false
            if (userInitiatedRestore) {
                if (_isPlus.value) {
                    _statusMessage.value = "Purchases restored."
                } else {
                    _errorMessage.value = "No Plus subscription found for this Google account."
                }
            }
        }
    }

    private fun handlePurchases(purchases: List<Purchase>, notifyActivated: Boolean) {
        val activeIds = mutableListOf<String>()
        var hasPending = false
        for (purchase in purchases) {
            val matched = purchase.products.filter { it in PRODUCT_IDS }
            if (matched.isEmpty()) continue
            when (purchase.purchaseState) {
                Purchase.PurchaseState.PURCHASED -> {
                    activeIds += matched
                    if (!purchase.isAcknowledged) {
                        acknowledge(purchase)
                    }
                }
                Purchase.PurchaseState.PENDING -> hasPending = true
            }
        }
        val resolved = resolveActiveProduct(activeIds)
        playProductId = resolved
        playEntitled = resolved != null
        refreshLocalState()
        if (notifyActivated) {
            if (playEntitled) {
                _statusMessage.value = "Lelvo Plus is active."
            } else if (hasPending) {
                _statusMessage.value = "Purchase is pending approval."
            }
        }
    }

    private fun acknowledge(purchase: Purchase, attempt: Int = 1) {
        scope.launch {
            val params = AcknowledgePurchaseParams.newBuilder()
                .setPurchaseToken(purchase.purchaseToken)
                .build()
            billingClient.acknowledgePurchase(params) { result ->
                if (result.responseCode == BillingClient.BillingResponseCode.OK) return@acknowledgePurchase
                AppLog.warn("Plus: acknowledgePurchase failed (code=${result.responseCode}, attempt=$attempt)")
                val transient = result.responseCode == BillingClient.BillingResponseCode.SERVICE_DISCONNECTED ||
                    result.responseCode == BillingClient.BillingResponseCode.SERVICE_UNAVAILABLE ||
                    result.responseCode == BillingClient.BillingResponseCode.NETWORK_ERROR
                if (transient && attempt < 2) {
                    scope.launch {
                        delay(1500)
                        acknowledge(purchase, attempt = attempt + 1)
                    }
                }
            }
        }
    }

    private fun computeEntitled(): Boolean = playEntitled || debugUnlocked

    private fun refreshLocalState() {
        _activeProductId.value = playProductId
        _isPlus.value = computeEntitled()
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

        /** Parses Google Play ISO-8601 billing periods (P7D, P1W, P1M) into approximate day counts. */
        fun parseTrialDays(isoPeriod: String): Int? {
            val trimmed = isoPeriod.trim().uppercase()
            if (!trimmed.startsWith("P") || trimmed.length < 3) return null
            val unit = trimmed.last()
            val value = trimmed.substring(1, trimmed.length - 1).toIntOrNull() ?: return null
            if (value <= 0) return null
            return when (unit) {
                'D' -> value
                'W' -> value * 7
                'M' -> value * 30
                else -> null
            }
        }

        fun manageSubscriptionUrl(packageName: String, productId: String?): String =
            if (productId != null) {
                "https://play.google.com/store/account/subscriptions?sku=$productId&package=$packageName"
            } else {
                "https://play.google.com/store/account/subscriptions"
            }
    }
}
