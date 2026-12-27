import Testing
@testable import Mecari

@Suite
struct URLMatcherTests {
    private static func formatURLs(_ input: String) -> [String] {
        let text = MecariText(input)
        return URLMatcher.findURLs(
            scalars: text.scalars,
            properties: text.properties
        ).map { $0.debugString(in: text) }
    }

    // Verifies URL detection with and without scheme, user credentials, confident TLDs, ports, paths, and trailing-dot exclusion.
    @Test
    func detectsURLsWithAndWithoutSchemesAndTLDFiltering() {
        #expect(
            Self.formatURLs("https://google.com/") == [
                "URL_SCHEME(https://)",
                "URL_DOMAIN(google.com)",
                "URL_PATH_QUERY_FRAGMENT(/)"
            ]
        )
        #expect(
            Self.formatURLs("https://google.unk/") == [
                "URL_SCHEME(https://)",
                "URL_DOMAIN(google.unk)",
                "URL_PATH_QUERY_FRAGMENT(/)"
            ]
        )
        #expect(Self.formatURLs("google.com") == ["URL_DOMAIN(google.com)"])
        #expect(Self.formatURLs("GOOGLE.COM") == ["URL_DOMAIN(GOOGLE.COM)"])
        #expect(Self.formatURLs("google.com.") == ["URL_DOMAIN(google.com)"])
        #expect(
            Self.formatURLs("google.com/ncr.") == [
                "URL_DOMAIN(google.com)",
                "URL_PATH_QUERY_FRAGMENT(/ncr)"
            ]
        )
        #expect(Self.formatURLs("google.unk").isEmpty)
        #expect(
            Self.formatURLs("user+alias@example.com:443/?a=1#top") == [
                "URL_USER(user+alias@)",
                "URL_DOMAIN(example.com)",
                "URL_PORT(:443)",
                "URL_PATH_QUERY_FRAGMENT(/?a=1#top)"
            ]
        )
        #expect(Self.formatURLs("google.com:100000") == ["URL_DOMAIN(google.com)"])
    }

    // Verifies IPv4, full/shorthand IPv6, MAC address matching, and per-code-point `urlTypes` indexing on `MecariText`.
    @Test
    func detectsIPv4IPv6AndMACAddresses() {
        #expect(Self.formatURLs("192.168.0.1") == ["URL_IP(192.168.0.1)"])
        #expect(Self.formatURLs("192.168.0.1.100").isEmpty)
        #expect(
            Self.formatURLs("2001:0db8:85a3:0000:0000:8a2e:0370:7334") == [
                "URL_IP(2001:0db8:85a3:0000:0000:8a2e:0370:7334)"
            ]
        )
        #expect(Self.formatURLs("::1") == ["URL_IP(::1)"])
        #expect(
            Self.formatURLs("2a01:0fb8:3c4d:0015::122f:1a2b") == [
                "URL_IP(2a01:0fb8:3c4d:0015::122f:1a2b)"
            ]
        )
        #expect(Self.formatURLs("2a01:0fb8:3c4d:0015::122f:1a2b:1a2b:1a2b").isEmpty)
        #expect(Self.formatURLs("00:0a:85:9a:63:16") == ["URL_MAC(00:0a:85:9a:63:16)"])

        let plainText = MecariText("東京")
        #expect(plainText.urlTypes.isEmpty)

        let urlText = MecariText("URL: google.co.jp/x")
        #expect(urlText.urlTypes.count == urlText.count())
        #expect(urlText.urlTypes[0] == .none)
        #expect(urlText.urlTypes[5] == .urlDomain)
        #expect(urlText.urlTypes[17] == .urlPathQueryFragment)
    }

    // Protects 16-byte SIMD trigger pre-filtering across vector/tail boundaries and zero-allocation uniform-case TLD binary search.
    @Test
    func prefiltersURLTriggersAndMatchesPackedConfidentTLDs() {
        #expect(URLMatcher.hasPotentialURLTrigger([]) != true)
        #expect(URLMatcher.hasPotentialURLTrigger(Array("東京都千代田区永田町一丁目七番一号".utf8)) != true)
        #expect(URLMatcher.hasPotentialURLTrigger(Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)) != true)
        #expect(URLMatcher.hasPotentialURLTrigger(Array(".abcdefghijklmno".utf8)))
        #expect(URLMatcher.hasPotentialURLTrigger(Array("abcdefghijklmno:".utf8)))
        #expect(URLMatcher.hasPotentialURLTrigger(Array("abcdefghijklmnop-q".utf8)))

        let lowerScalars = "example.museum".unicodeScalars.map(\.value)
        #expect(URLMatcher.isConfidentTLDScalars(lowerScalars, from: 8, to: 14))
        let upperScalars = "EXAMPLE.GOOGLE".unicodeScalars.map(\.value)
        #expect(URLMatcher.isConfidentTLDScalars(upperScalars, from: 8, to: 14))
        let mixedScalars = "example.Com".unicodeScalars.map(\.value)
        #expect(URLMatcher.isConfidentTLDScalars(mixedScalars, from: 8, to: 11) != true)
        #expect(URLMatcher.isConfidentTLD("jp"))
        #expect(URLMatcher.isConfidentTLD("JP"))
        #expect(URLMatcher.isConfidentTLD("Jp") != true)
        #expect(URLMatcher.isConfidentTLD("a") != true)
        #expect(URLMatcher.isConfidentTLD("longtldname") != true)
    }
}
