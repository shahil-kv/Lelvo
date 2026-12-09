package app.lelvo.data

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PlusStoreTest {
    @Test
    fun productIdsMatchContract() {
        assertEquals("lelvo_plus_monthly", PlusStore.MONTHLY_ID)
        assertEquals("lelvo_plus_yearly", PlusStore.YEARLY_ID)
        assertEquals("lelvo_plus_lifetime", PlusStore.LIFETIME_ID)
        assertEquals(setOf("lelvo_plus_monthly", "lelvo_plus_yearly", "lelvo_plus_lifetime"), PlusStore.PRODUCT_IDS)
        assertTrue(PlusStore.OFFERED)
    }

    @Test
    fun resolveActiveProductPrefersLifetimeOverYearlyOverMonthly() {
        assertNull(PlusStore.resolveActiveProduct(emptyList()))
        assertNull(PlusStore.resolveActiveProduct(listOf("unknown_sku")))
        assertEquals(PlusStore.MONTHLY_ID, PlusStore.resolveActiveProduct(listOf(PlusStore.MONTHLY_ID)))
        assertEquals(
            PlusStore.YEARLY_ID,
            PlusStore.resolveActiveProduct(listOf(PlusStore.MONTHLY_ID, PlusStore.YEARLY_ID)),
        )
        assertEquals(
            PlusStore.LIFETIME_ID,
            PlusStore.resolveActiveProduct(listOf(PlusStore.MONTHLY_ID, PlusStore.YEARLY_ID, PlusStore.LIFETIME_ID)),
        )
    }

    @Test
    fun planLabelMapsIdsAndDebug() {
        assertEquals("Lifetime", PlusStore.planLabel(PlusStore.LIFETIME_ID, debugUnlocked = false))
        assertEquals("Yearly", PlusStore.planLabel(PlusStore.YEARLY_ID, debugUnlocked = false))
        assertEquals("Monthly", PlusStore.planLabel(PlusStore.MONTHLY_ID, debugUnlocked = false))
        assertEquals("Debug", PlusStore.planLabel(null, debugUnlocked = true))
        assertNull(PlusStore.planLabel(null, debugUnlocked = false))
    }

    @Test
    fun offerSortOrderIsYearlyMonthlyLifetime() {
        val sorted = listOf(PlusStore.LIFETIME_ID, PlusStore.MONTHLY_ID, PlusStore.YEARLY_ID)
            .sortedBy { PlusStore.offerSortOrder(it) }
        assertEquals(listOf(PlusStore.YEARLY_ID, PlusStore.MONTHLY_ID, PlusStore.LIFETIME_ID), sorted)
    }
}
