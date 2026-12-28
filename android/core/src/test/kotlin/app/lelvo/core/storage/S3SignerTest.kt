package app.lelvo.core.storage

import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class S3SignerTest {
    @Test
    fun presetsSelectExpectedDefaultsAndBuildValidUrls() {
        val r2 = S3Config(S3Preset.CloudflareR2, "https://acct.r2.cloudflarestorage.com/", "", "photos")
        assertEquals("auto", r2.cleanRegion)
        assertTrue(r2.usePathStyle)
        assertTrue(r2.isHttps)
        assertEquals("https://acct.r2.cloudflarestorage.com/photos/lelvo/abc.cg", r2.objectUrl("lelvo/abc.cg"))

        val aws = S3Config(S3Preset.AwsS3, "https://s3.us-east-1.amazonaws.com", "us-east-1", "my-vault")
        assertFalse(aws.usePathStyle)
        assertEquals("https://my-vault.s3.us-east-1.amazonaws.com/lelvo/abc.cg", aws.objectUrl("lelvo/abc.cg"))

        val minio = S3Config(S3Preset.Custom, "http://localhost:9000", "us-east-1", "photos", prefix = "")
        assertTrue(minio.isValid)
        assertFalse(minio.isHttps)
        assertEquals("", minio.cleanPrefix)
        assertEquals("http://localhost:9000/photos/my%20photo%20%281%29.cg", minio.objectUrl("my photo (1).cg"))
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

    @Test
    fun sigV4DoesNotDoubleEncodePrefixOrContinuationTokenAndTrimsCredentials() {
        val cfg = S3Config(
            preset = S3Preset.CloudflareR2,
            endpoint = "http://localhost:9000",
            region = "auto",
            bucket = "photos",
            prefix = "lelvo/",
        )
        val url = cfg.objectUrl(
            key = "",
            query = listOf(
                "list-type" to "2",
                "max-keys" to "100",
                "prefix" to "lelvo/",
                "continuation-token" to "1ueG+cxL/PRx=1",
            ),
        )!!
        assertTrue(url.contains("prefix=lelvo%2F"))
        assertTrue(url.contains("continuation-token=1ueG%2BcxL%2FPRx%3D1"))

        val now = Instant.parse("2026-12-27T12:00:00Z")
        val creds = S3Credentials("  AKIAIOSFODNN7EXAMPLE \n", " wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY  ")
        val headers = S3Signer.sign(method = "GET", rawUrl = url, region = "auto", credentials = creds, now = now)
        assertEquals("localhost:9000", headers["Host"])

        // Must match signing an un-encoded query string identically (proving %2F / %2B / %3D are decoded before re-encoding).
        assertEquals("lelvo/", S3Signer.percentDecode("lelvo%2F"))
        assertEquals("1ueG+cxL/PRx=1", S3Signer.percentDecode("1ueG%2BcxL%2FPRx%3D1"))

        val rawUnencoded = "http://localhost:9000/photos?continuation-token=1ueG%2BcxL%2FPRx%3D1&list-type=2&max-keys=100&prefix=lelvo%2F"
        val headers2 = S3Signer.sign(method = "GET", rawUrl = rawUnencoded, region = "auto", credentials = creds, now = now)
        assertEquals(headers["Authorization"], headers2["Authorization"])
    }

    @Test
    fun parseListObjectsV2RespectsIsTruncated() {
        val finalXml = """
            <ListBucketResult>
              <IsTruncated>false</IsTruncated>
              <Contents><Key>lelvo/a.cg</Key><Size>12</Size></Contents>
              <NextContinuationToken>stale-token</NextContinuationToken>
            </ListBucketResult>
        """.trimIndent()
        val page = S3Signer.parseListObjectsV2(finalXml)
        assertFalse(page.isTruncated)
        assertNull(page.nextContinuationToken)
        assertEquals(1, page.objects.size)
    }
}
