import Foundation
import Testing
@testable import LelvoCore

@Suite("S3Signer")
struct S3SignerTests {
    @Test func presetsSelectExpectedDefaultsAndBuildValidURLs() {
        let r2 = S3Config(preset: .cloudflareR2, endpoint: "https://acct.r2.cloudflarestorage.com/", region: "", bucket: "photos")
        #expect(r2.region == "auto")
        #expect(r2.usePathStyle == true)
        #expect(r2.objectURL(key: "lelvo/abc.cg")?.absoluteString == "https://acct.r2.cloudflarestorage.com/photos/lelvo/abc.cg")

        let aws = S3Config(preset: .awsS3, endpoint: "https://s3.us-east-1.amazonaws.com", region: "us-east-1", bucket: "my-vault")
        #expect(aws.usePathStyle == false)
        #expect(aws.objectURL(key: "lelvo/abc.cg")?.absoluteString == "https://my-vault.s3.us-east-1.amazonaws.com/lelvo/abc.cg")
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

    @Test func listObjectsV2XMLParserExtractsKeysSizesAndContinuationToken() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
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
        #expect(page.entries.count == 2)
        #expect(page.entries[0] == S3ListEntry(key: "lelvo/a.cg", size: 4096, lastModified: "2026-12-26T10:00:00.000Z"))
        #expect(page.entries[1].size == 8192)
        #expect(page.nextContinuationToken == "tok-123")
    }
}
