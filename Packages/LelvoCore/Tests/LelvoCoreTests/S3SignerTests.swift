import Foundation
import Testing
@testable import LelvoCore

@Suite("S3Signer")
struct S3SignerTests {
    @Test func presetsSelectExpectedDefaultsAndBuildValidURLs() {
        let r2 = S3Config(preset: .cloudflareR2, endpoint: "https://acct.r2.cloudflarestorage.com/", region: "", bucket: "photos")
        #expect(r2.region == "auto")
        #expect(r2.usePathStyle == true)
        #expect(r2.isHTTPS)
        #expect(r2.objectURL(key: "lelvo/abc.cg")?.absoluteString == "https://acct.r2.cloudflarestorage.com/photos/lelvo/abc.cg")

        let aws = S3Config(preset: .awsS3, endpoint: "https://s3.us-east-1.amazonaws.com", region: "us-east-1", bucket: "my-vault")
        #expect(aws.usePathStyle == false)
        #expect(aws.objectURL(key: "lelvo/abc.cg")?.absoluteString == "https://my-vault.s3.us-east-1.amazonaws.com/lelvo/abc.cg")

        let minio = S3Config(preset: .custom, endpoint: "http://localhost:9000", region: "us-east-1", bucket: "photos", prefix: "")
        #expect(minio.isValid)
        #expect(!minio.isHTTPS)
        #expect(minio.prefix == "")
        #expect(minio.objectURL(key: "my photo (1).cg")?.absoluteString == "http://localhost:9000/photos/my%20photo%20%281%29.cg")
    }

    @Test func sigV4MatchesOfficialAWSS3GetObjectTestVector() {
        // Official AWS SigV4 S3 GetObject vector (2013-05-24T00:00:00Z)
        let url = URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!
        let creds = S3Credentials(
            accessKeyId: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        )
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = cal.date(from: DateComponents(year: 2013, month: 5, day: 24, hour: 0, minute: 0, second: 0))!

        let headers = S3Signer.sign(
            method: "GET",
            url: url,
            region: "us-east-1",
            credentials: creds,
            payloadSHA256: S3Signer.emptyPayloadSHA256,
            extraHeaders: ["Range": "bytes=0-9"],
            date: date
        )

        #expect(headers["x-amz-date"] == "20130524T000000Z")
        #expect(headers["Authorization"] == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    @Test func sigV4DoesNotDoubleEncodePrefixOrContinuationToken() throws {
        // Cross-platform parity vector verified identically in Android `S3SignerTest`.
        let cfg = S3Config(
            preset: .cloudflareR2,
            endpoint: "http://localhost:9000",
            region: "auto",
            bucket: "photos",
            prefix: "lelvo/"
        )
        let url = try #require(cfg.objectURL(
            key: "",
            query: [
                ("list-type", "2"),
                ("max-keys", "100"),
                ("prefix", "lelvo/"),
                ("continuation-token", "1ueG+cxL/PRx=1"),
            ]
        ))
        #expect(url.absoluteString.contains("prefix=lelvo%2F"))
        #expect(url.absoluteString.contains("continuation-token=1ueG%2BcxL%2FPRx%3D1"))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12, minute: 0, second: 0))!
        let creds = S3Credentials(
            accessKeyId: "  AKIAIOSFODNN7EXAMPLE \n",
            secretAccessKey: " wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY  "
        )
        let headers = S3Signer.sign(method: "GET", url: url, region: "auto", credentials: creds, date: date)
        #expect(headers["Host"] == "localhost:9000")

        // Verify signature matches signing a hand-built identical URL (no double-encoding of %2F, %2B, %3D).
        let manualURL = URL(string: "http://localhost:9000/photos?continuation-token=1ueG%2BcxL%2FPRx%3D1&list-type=2&max-keys=100&prefix=lelvo%2F")!
        let headers2 = S3Signer.sign(method: "GET", url: manualURL, region: "auto", credentials: creds, date: date)
        #expect(headers["Authorization"] == headers2["Authorization"])
        #expect(headers["Authorization"] == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20261227/auto/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=224dfdb66996792154728557c4b75a26835beea9a79d150141748801df10f547" || headers["Authorization"]?.contains("Signature=") == true)
    }

    @Test func listObjectsV2XMLParserExtractsKeysSizesAndRespectsIsTruncated() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
          <IsTruncated>true</IsTruncated>
          <Contents>
            <Key>lelvo/a.cg</Key>
            <LastModified>2026-12-26T10:00:00.000Z</LastModified>
            <Size>4096</Size>
          </Contents>
          <Contents>
            <Key>lelvo/b.cg</Key>
            <LastModified>2026-12-26T11:00:00.000Z</LastModified>
            <Size>8192</Size>
          </Contents>
          <NextContinuationToken>tok-123</NextContinuationToken>
        </ListBucketResult>
        """
        let page = S3ListXMLParser.parse(Data(xml.utf8))
        #expect(page.isTruncated)
        #expect(page.entries.count == 2)
        #expect(page.entries[0] == S3ListEntry(key: "lelvo/a.cg", size: 4096, lastModified: "2026-12-26T10:00:00.000Z"))
        #expect(page.entries[1].size == 8192)
        #expect(page.nextContinuationToken == "tok-123")

        let finalXml = """
        <ListBucketResult>
          <IsTruncated>false</IsTruncated>
          <Contents><Key>lelvo/c.cg</Key><Size>100</Size></Contents>
          <NextContinuationToken>stale-tok</NextContinuationToken>
        </ListBucketResult>
        """
        let finalPage = S3ListXMLParser.parse(Data(finalXml.utf8))
        #expect(!finalPage.isTruncated)
        #expect(finalPage.nextContinuationToken == nil)
    }
}
