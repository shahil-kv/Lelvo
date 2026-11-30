package app.lelvo.core.support

import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Mirrors ParsingTests.redactsSecrets in Packages/LelvoCore/Tests, plus one case per rule.
class RedactorTest {
    @Test fun redactsSecrets() {
        val line = "POST https://api.telegram.org/bot123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawQ/sendDocument chat -1001234567890"
        val out = Redactor.redact(line)
        assertFalse(out.contains("AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawQ"))
        assertFalse(out.contains("1234567890"))
        assertTrue(out.contains("<bot-token>"))
        assertEquals("my <redacted>", Redactor.redact("my secret passphrase", listOf("secret passphrase")))
    }

    @Test fun chatIds() = assertEquals("chat <chat-id> ok", Redactor.redact("chat -1009876543 ok"))

    @Test fun phoneNumbers() {
        assertEquals("sent to <phone>", Redactor.redact("sent to +44 7700 900123"))
        assertEquals("sent to <phone>", Redactor.redact("sent to +919876543210"))
    }

    @Test fun apiHash() = assertEquals("hash <api-hash>", Redactor.redact("hash 0123456789abcdef0123456789ABCDEF"))

    @Test fun fileIds() {
        val id = "BQACAgIAAxkBAAIBY2Z" + "a".repeat(50)
        assertEquals("file <file-id>", Redactor.redact("file $id"))
    }

    @Test fun googleOAuthTokens() {
        val access = "ya29.a0AfH6SMB_test-token." + "x".repeat(60)
        val refresh = "1//04dX_refresh-token_" + "y".repeat(40)
        val redacted = Redactor.redact("Authorization: Bearer $access refresh=$refresh")
        assertEquals("Authorization: Bearer <oauth-token> refresh=<oauth-token>", redacted)
        assertFalse(redacted.contains("ya29."))
        assertFalse(redacted.contains("1//"))
        assertFalse(redacted.contains("a0AfH6SMB"))
        assertFalse(redacted.contains("04dX_refresh"))

        val code = "4/0AfJohXn_authCode1234567890"
        val sessionUrl = "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=ABPtcPq12345_secret"
        val redacted2 = Redactor.redact("code=$code url=$sessionUrl")
        assertFalse(redacted2.contains("0AfJohXn"), redacted2)
        assertFalse(redacted2.contains("ABPtcPq12345"), redacted2)
        assertTrue(redacted2.contains("<oauth-code>"), redacted2)
        assertTrue(redacted2.contains("upload_id=<session>"), redacted2)
    }

    @Test fun appLogRedactsGoogleTokens() {
        val dir = Files.createTempDirectory("applog-google").toFile()
        try {
            AppLog.install(dir, secrets = { emptyList() })
            AppLog.clear()
            val access = "ya29.a0ARrdaM9_liveAccessToken1234567890"
            val refresh = "1//0gRefreshTokenExample1234567890"
            AppLog.warn("Drive auth failed with $access and $refresh")
            val text = AppLog.contents()
            assertFalse(text.contains("ya29."), text)
            assertFalse(text.contains("1//"), text)
            assertFalse(text.contains("liveAccessToken"), text)
            assertFalse(text.contains("RefreshTokenExample"), text)
            assertTrue(text.contains("[WARN] Drive auth failed with <oauth-token> and <oauth-token>"), text)
            AppLog.clear()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test fun shortSecretsAreLeftAlone() = assertEquals("the cat", Redactor.redact("the cat", listOf("cat")))

    @Test fun ordinaryLinesStayReadable() {
        val line = "Library scan (full): 2918 messages, 1124 items, 1 incomplete, 0 duplicates"
        assertEquals(line, Redactor.redact(line))
    }

    @Test fun logFileIsRedactedRotatedAndCleared() {
        val dir = Files.createTempDirectory("applog").toFile()
        AppLog.install(dir, secrets = { listOf("hunter22") })
        AppLog.clear()
        AppLog.warn("password hunter22 for +44 7700 900123")
        val text = AppLog.contents()
        assertTrue(text.contains("[WARN] password <redacted> for <phone>"), text)
        assertFalse(text.contains("hunter22"))
        AppLog.clear()
        assertEquals("", AppLog.contents())
        dir.deleteRecursively()
    }
}
