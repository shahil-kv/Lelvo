package app.lelvo.core.storage

import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class S3SignerTest {
    @Test
    fun presetsSelectExpectedDefaultsAndBuildValidUrls() {
        val r2 = S3Config(S3Preset.CloudflareR2, "https://acct.r2.cloudflarestorage.com/", "", "photos")
        assertEquals("auto", r2.cleanRegion)
        assertTrue(r2.usePathStyle)
        assertEquals("https://acct.r2.cloudflarestorage.com/photos/lelvo/abc.cg", r2.objectUrl("lelvo/abc.cg"))

        val aws = S3Config(S3Preset.AwsS3, "https://s3.us-east-1.amazonaws.com", "us-east-1", "my-vault")
        assertFalse(aws.usePathStyle)
        assertEquals("https://my-vault.s3.us-east-1.amazonaws.com/lelvo/abc.cg", aws.objectUrl("lelvo/abc.cg"))
    }

    @Test
    fun sigV4MatchesOfficialAwsS3GetObjectTestVector() {
        val headers = S3Signer.sign(
            method = "GET",
            rawUrl = "https://examplebucket.s3.amazonaws.com/test.txt",
            region = "us-east-1",
            credentials = S3Credentials("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
            payloadSha256 = S3Signer.EMPTY_PAYLOAD_SHA256,
            extraHeaders = mapOf("Range" to "bytes=0-9"),
            now = Instant.parse("2013-05-24T00:00:00Z"),
        )
        assertEquals("20130524T000000Z", headers["x-amz-date"])
        assertEquals(
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41",
            headers["Authorization"],
        )
    }
}
