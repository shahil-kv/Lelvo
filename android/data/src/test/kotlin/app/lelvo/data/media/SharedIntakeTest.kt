package app.lelvo.data.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SharedIntakeTest {
    private val pkg = "app.lelvo.android"

    @Test
    fun allowsExternalContentUrisOnly() {
        assertTrue(SharedIntake.isAllowedUri("content", "media", null, pkg))
        assertTrue(SharedIntake.isAllowedUri("content", "com.google.android.apps.photos.contentprovider", null, pkg))
        assertTrue(SharedIntake.isAllowedUri("CONTENT", "com.example.provider", null, pkg))
    }

    @Test
    fun rejectsNonContentSchemesAndOwnProviders() {
        assertFalse(SharedIntake.isAllowedUri("file", "", null, pkg))
        assertFalse(SharedIntake.isAllowedUri("file", null, null, pkg))
        assertFalse(SharedIntake.isAllowedUri("android.resource", "com.example.app", null, pkg))
        assertFalse(SharedIntake.isAllowedUri("https", "example.com", null, pkg))
        assertFalse(SharedIntake.isAllowedUri("content", "$pkg.fileprovider", null, pkg))
        assertFalse(SharedIntake.isAllowedUri("content", pkg, null, pkg))
        assertFalse(SharedIntake.isAllowedUri("content", "media", "attacker", pkg))
        assertFalse(SharedIntake.isAllowedUri("content", "", null, pkg))
        assertFalse(SharedIntake.isAllowedUri("content", null, null, pkg))
    }

    @Test
    fun sanitizesDisplayNames() {
        assertEquals("IMG_001.jpg", SharedIntake.sanitizeDisplayName("IMG_001.jpg"))
        assertEquals("secret.jpg", SharedIntake.sanitizeDisplayName("../../data/secret.jpg"))
        assertEquals("photo.png", SharedIntake.sanitizeDisplayName("C:\\temp\\photo.png"))
        assertEquals("clean.jpg", SharedIntake.sanitizeDisplayName("clean\u0000\n.jpg"))
        assertNull(SharedIntake.sanitizeDisplayName(".."))
        assertNull(SharedIntake.sanitizeDisplayName("."))
        assertNull(SharedIntake.sanitizeDisplayName("   "))
        assertNull(SharedIntake.sanitizeDisplayName(null))
    }
}
