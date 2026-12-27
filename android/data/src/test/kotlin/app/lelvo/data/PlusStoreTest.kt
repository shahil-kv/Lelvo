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
    fun parseTrialDaysHandlesPlayIsoPeriods() {
        assertEquals(7, PlusStore.parseTrialDays("P1W"))
        assertEquals(7, PlusStore.parseTrialDays("P7D"))
        assertEquals(14, PlusStore.parseTrialDays("P2W"))
        assertEquals(30, PlusStore.parseTrialDays("P1M"))
        assertNull(PlusStore.parseTrialDays(""))
        assertNull(PlusStore.parseTrialDays("P0D"))
        assertNull(PlusStore.parseTrialDays("invalid"))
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
