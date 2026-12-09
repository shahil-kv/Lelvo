package app.lelvo.data

import android.app.Activity
import android.content.Context
import android.content.SharedPreferences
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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** Contextual pain-moment copy for the Lelvo Plus paywall sheet. */
enum class PlusFeature(val headline: String, val subtitle: String) {
    MultiCopy(
        headline = "Keep two independent cloud copies",
        subtitle = "Back up each photo to two providers, verify every part and repair missing copies automatically.",
    ),
    MultipleLibraries(
        headline = "Keep libraries cleanly separated",
        subtitle = "Create separate Personal, Work or Family libraries on any supported provider and switch in one tap.",
    ),
    LockedFolder(
        headline = "Keep private photos out of sight",
        subtitle = "Hide sensitive photos behind your phone lock, synced encrypted across your devices.",
    ),
    SmartSearch(
        headline = "Find receipts, text and scenes",
        subtitle = "Search text inside screenshots, documents and objects — indexed privately on this phone.",
    ),
    SmartCleanup(
        headline = "Reclaim space in minutes",
        subtitle = "Review similar bursts, old screenshots and large videos while your cloud library stays untouched.",
    ),
    MemoriesThemes(
        headline = "Theme memories",
        subtitle = "Automatic stories for pets, beaches, food and more, built privately on this phone.",
    ),
    FolderBackup(
        headline = "Keep a local second copy",
        subtitle = "Mirror your decrypted library into Year/Month folders on a drive you own.",
    ),
}

/** A purchasable Lelvo Plus plan returned by Google Play Billing. */
data class PlusOffer(
    val productId: String,
    val formattedPrice: String,
    val hasFreeTrial: Boolean,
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
    val lifetimeOffer: PlusOffer? get() = _offers.value.firstOrNull { it.productId == LIFETIME_ID }

    fun activePlanLabel(): String? = planLabel(_activeProductId.value, debugUnlocked)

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
                }
            }

            override fun onBillingServiceDisconnected() {
                // Auto-reconnection is enabled on the BillingClient builder; next call reconnects.
            }
        })
    }

    fun queryProducts() {
        if (!OFFERED) return
        val collected = mutableListOf<PlusOffer>()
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
                for (details in subsResponse.productDetailsList) {
                    val offer = details.subscriptionOfferDetails?.firstOrNull() ?: continue
                    val phases = offer.pricingPhases.pricingPhaseList
                    val hasTrial = phases.any { it.priceAmountMicros == 0L }
                    val recurringPhase = phases.lastOrNull { it.priceAmountMicros > 0L } ?: phases.lastOrNull()
                    val price = recurringPhase?.formattedPrice ?: continue
                    collected += PlusOffer(
                        productId = details.productId,
                        formattedPrice = price,
                        hasFreeTrial = hasTrial,
                        productDetails = details,
                        offerToken = offer.offerToken,
                    )
                }
            }
            val inAppParams = QueryProductDetailsParams.newBuilder()
                .setProductList(
                    listOf(
                        QueryProductDetailsParams.Product.newBuilder()
                            .setProductId(LIFETIME_ID)
                            .setProductType(BillingClient.ProductType.INAPP)
                            .build(),
                    ),
                )
                .build()
            billingClient.queryProductDetailsAsync(inAppParams) { inAppResult, inAppResponse ->
                if (inAppResult.responseCode == BillingClient.BillingResponseCode.OK) {
                    for (details in inAppResponse.productDetailsList) {
                        val price = details.oneTimePurchaseOfferDetails?.formattedPrice ?: continue
                        collected += PlusOffer(
                            productId = details.productId,
                            formattedPrice = price,
                            hasFreeTrial = false,
                            productDetails = details,
                            offerToken = null,
                        )
                    }
                }
                _offers.value = collected.sortedBy { offerSortOrder(it.productId) }
            }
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
        if (OFFERED && billingClient.isReady) {
            queryActivePurchases(userInitiatedRestore = false)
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
            }
        }
    }

    private fun queryActivePurchases(userInitiatedRestore: Boolean) {
        val all = mutableListOf<Purchase>()
        val subsParams = QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.SUBS)
            .build()
        billingClient.queryPurchasesAsync(subsParams) { subsResult, subsPurchases ->
            if (subsResult.responseCode == BillingClient.BillingResponseCode.OK) {
                all += subsPurchases
            }
            val inAppParams = QueryPurchasesParams.newBuilder()
                .setProductType(BillingClient.ProductType.INAPP)
                .build()
            billingClient.queryPurchasesAsync(inAppParams) { inAppResult, inAppPurchases ->
                if (inAppResult.responseCode == BillingClient.BillingResponseCode.OK) {
                    all += inAppPurchases
                }
                handlePurchases(all, notifyActivated = false)
                _busy.value = false
                if (userInitiatedRestore) {
                    if (_isPlus.value) {
                        _statusMessage.value = "Purchases restored."
                    } else {
                        _errorMessage.value = "No Plus purchase found for this Google account."
                    }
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

    private fun acknowledge(purchase: Purchase) {
        scope.launch {
            val params = AcknowledgePurchaseParams.newBuilder()
                .setPurchaseToken(purchase.purchaseToken)
                .build()
            billingClient.acknowledgePurchase(params) { }
        }
    }

    private fun computeEntitled(): Boolean = playEntitled || debugUnlocked

    private fun refreshLocalState() {
        _activeProductId.value = playProductId
        _isPlus.value = computeEntitled()
    }

    companion object {
        /** Plus is enabled on `phase2_plus` (Wave 1). Free backup, restore and Free Up Space never depend on it. */
        const val OFFERED = true

        const val MONTHLY_ID = "lelvo_plus_monthly"
        const val YEARLY_ID = "lelvo_plus_yearly"
        const val LIFETIME_ID = "lelvo_plus_lifetime"
        val PRODUCT_IDS: Set<String> = setOf(YEARLY_ID, MONTHLY_ID, LIFETIME_ID)

        /** Google Play code redemption URL (supports promo codes such as LELVOFOUNDERS). */
        const val REDEEM_CODE_URL = "https://play.google.com/redeem"

        private const val KEY_DEBUG = "plusDebugUnlocked"

        internal fun offerSortOrder(productId: String): Int = when (productId) {
            YEARLY_ID -> 0
            MONTHLY_ID -> 1
            LIFETIME_ID -> 2
            else -> 3
        }

        /** Prefer Lifetime > Yearly > Monthly if multiple entitlements are ever present. */
        internal fun resolveActiveProduct(productIds: Collection<String>): String? {
            val valid = productIds.filter { it in PRODUCT_IDS }
            if (LIFETIME_ID in valid) return LIFETIME_ID
            if (YEARLY_ID in valid) return YEARLY_ID
            if (MONTHLY_ID in valid) return MONTHLY_ID
            return null
        }

        internal fun planLabel(productId: String?, debugUnlocked: Boolean): String? = when (productId) {
            LIFETIME_ID -> "Lifetime"
            YEARLY_ID -> "Yearly"
            MONTHLY_ID -> "Monthly"
            else -> if (debugUnlocked) "Debug" else null
        }
    }
}
