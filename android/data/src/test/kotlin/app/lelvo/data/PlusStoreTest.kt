package app.lelvo.data

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PlusStoreTest {
    @Test
    fun productIdsMatchContract() {
        assertEquals("lelvo_plus_monthly", PlusStore.MONTHLY_ID)
        assertEquals("lelvo_plus_yearly", PlusStore.YEARLY_ID)
        assertEquals(setOf("lelvo_plus_monthly", "lelvo_plus_yearly"), PlusStore.PRODUCT_IDS)
        assertTrue(PlusStore.OFFERED)
    }

    @Test
    fun resolveActiveProductPrefersYearlyOverMonthly() {
        assertNull(PlusStore.resolveActiveProduct(emptyList()))
        assertNull(PlusStore.resolveActiveProduct(listOf("unknown_sku")))
        assertEquals(PlusStore.MONTHLY_ID, PlusStore.resolveActiveProduct(listOf(PlusStore.MONTHLY_ID)))
        assertEquals(
            PlusStore.YEARLY_ID,
            PlusStore.resolveActiveProduct(listOf(PlusStore.MONTHLY_ID, PlusStore.YEARLY_ID)),
        )
    }

    @Test
    fun planLabelMapsIdsAndDebug() {
        assertEquals("Yearly", PlusStore.planLabel(PlusStore.YEARLY_ID, debugUnlocked = false))
        assertEquals("Monthly", PlusStore.planLabel(PlusStore.MONTHLY_ID, debugUnlocked = false))
        assertEquals("Debug", PlusStore.planLabel(null, debugUnlocked = true))
        assertNull(PlusStore.planLabel(null, debugUnlocked = false))
        assertEquals("Yearly", PlusStore.planLabel(PlusStore.YEARLY_ID, debugUnlocked = true))
    }

    @Test
    fun offerSortOrderIsYearlyThenMonthly() {
        val sorted = listOf(PlusStore.MONTHLY_ID, PlusStore.YEARLY_ID)
            .sortedBy { PlusStore.offerSortOrder(it) }
        assertEquals(listOf(PlusStore.YEARLY_ID, PlusStore.MONTHLY_ID), sorted)
    }

    @Test
    fun savingsPercentComputesDynamicallyAndRejectsInvalidInputs() {
        // $19.99/yr vs $2.99/mo ($35.88/yr) -> 44%
        assertEquals(44, PlusStore.savingsPercent(19_990_000L, 2_990_000L))
        // INR 1499/yr vs 199/mo (2388/yr) -> 37%
        assertEquals(37, PlusStore.savingsPercent(1_499_000_000L, 199_000_000L))
        // Savings under 5% or inverted prices return null
        assertNull(PlusStore.savingsPercent(35_000_000L, 3_000_000L))
        assertNull(PlusStore.savingsPercent(40_000_000L, 2_990_000L))
        assertNull(PlusStore.savingsPercent(0L, 2_990_000L))
    }

    @Test
    fun formatTrialPeriodsHandleIsoUnitsAndGrammar() {
        assertEquals("1 day", PlusStore.formatTrialDuration("P1D"))
        assertEquals("7 days", PlusStore.formatTrialDuration("P1W"))
        assertEquals("7 days", PlusStore.formatTrialDuration("P7D"))
        assertEquals("14 days", PlusStore.formatTrialDuration("P2W"))
        assertEquals("1 month", PlusStore.formatTrialDuration("P1M"))
        assertEquals("3 months", PlusStore.formatTrialDuration("P3M"))
        assertEquals("1 year", PlusStore.formatTrialDuration("P1Y"))
        assertNull(PlusStore.formatTrialDuration(""))
        assertNull(PlusStore.formatTrialDuration("P0D"))
        assertNull(PlusStore.formatTrialDuration("invalid"))

        assertEquals("1-day", PlusStore.formatTrialCtaLabel("P1D"))
        assertEquals("7-day", PlusStore.formatTrialCtaLabel("P1W"))
        assertEquals("14-day", PlusStore.formatTrialCtaLabel("P2W"))
        assertEquals("1-month", PlusStore.formatTrialCtaLabel("P1M"))
        assertEquals("1-year", PlusStore.formatTrialCtaLabel("P1Y"))
        assertNull(PlusStore.formatTrialCtaLabel("P0W"))
    }

    @Test
    fun reconciledSelectionNeverMismatchesAvailableOffers() {
        assertEquals(PlusStore.YEARLY_ID, PlusStore.reconciledSelection(PlusStore.YEARLY_ID, emptyList()))
        assertEquals(
            PlusStore.MONTHLY_ID,
            PlusStore.reconciledSelection(PlusStore.MONTHLY_ID, listOf(PlusStore.YEARLY_ID, PlusStore.MONTHLY_ID)),
        )
        assertEquals(
            PlusStore.MONTHLY_ID,
            PlusStore.reconciledSelection(PlusStore.YEARLY_ID, listOf(PlusStore.MONTHLY_ID)),
        )
        assertEquals(
            PlusStore.YEARLY_ID,
            PlusStore.reconciledSelection(PlusStore.MONTHLY_ID, listOf(PlusStore.YEARLY_ID)),
        )
    }

    @Test
    fun formatMonthlyEquivalentUsesOfferCurrency() {
        val formatted = PlusStore.formatMonthlyEquivalent(19_990_000L, "USD")
        assertNotNull(formatted)
        assertTrue(formatted.contains("1.67") || formatted.contains("1,67"))
        assertNull(PlusStore.formatMonthlyEquivalent(0L, "USD"))
        assertNull(PlusStore.formatMonthlyEquivalent(19_990_000L, ""))
    }

    @Test
    fun manageSubscriptionUrlIncludesPackageAndSkuWhenPresent() {
        assertEquals(
            "https://play.google.com/store/account/subscriptions?sku=lelvo_plus_yearly&package=app.lelvo.android",
            PlusStore.manageSubscriptionUrl("app.lelvo.android", PlusStore.YEARLY_ID),
        )
        assertEquals(
            "https://play.google.com/store/account/subscriptions",
            PlusStore.manageSubscriptionUrl("app.lelvo.android", null),
        )
    }
}
