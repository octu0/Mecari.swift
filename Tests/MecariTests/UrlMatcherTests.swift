import Testing
@testable import Mecari

@Suite
struct UrlMatcherTests {
    private static func formatUrls(_ input: String) -> [String] {
        let text = MecariText(input)
        return UrlMatcher.findUrls(
            scalars: text.scalars,
            properties: text.properties
        ).map { $0.debugString(in: text) }
    }

    // Verifies URL detection with and without scheme, user credentials, confident TLDs, ports, paths, and trailing-dot exclusion.
    @Test
    func detectsUrlsWithAndWithoutSchemesAndTldFiltering() {
        #expect(
            Self.formatUrls("https://google.com/") == [
                "URL_SCHEME(https://)",
                "URL_DOMAIN(google.com)",
                "URL_PATH_QUERY_FRAGMENT(/)"
            ]
        )
        #expect(
            Self.formatUrls("https://google.unk/") == [
                "URL_SCHEME(https://)",
                "URL_DOMAIN(google.unk)",
                "URL_PATH_QUERY_FRAGMENT(/)"
            ]
        )
        #expect(Self.formatUrls("google.com") == ["URL_DOMAIN(google.com)"])
        #expect(Self.formatUrls("GOOGLE.COM") == ["URL_DOMAIN(GOOGLE.COM)"])
        #expect(Self.formatUrls("google.com.") == ["URL_DOMAIN(google.com)"])
        #expect(
            Self.formatUrls("google.com/ncr.") == [
                "URL_DOMAIN(google.com)",
                "URL_PATH_QUERY_FRAGMENT(/ncr)"
            ]
        )
        #expect(Self.formatUrls("google.unk").isEmpty)
        #expect(
            Self.formatUrls("user+alias@example.com:443/?a=1#top") == [
                "URL_USER(user+alias@)",
                "URL_DOMAIN(example.com)",
                "URL_PORT(:443)",
                "URL_PATH_QUERY_FRAGMENT(/?a=1#top)"
            ]
        )
        #expect(Self.formatUrls("google.com:100000") == ["URL_DOMAIN(google.com)"])
    }

    // Verifies IPv4, full/shorthand IPv6, MAC address matching, and per-code-point `urlTypes` indexing on `MecariText`.
    @Test
    func detectsIpV4IpV6AndMacAddresses() {
        #expect(Self.formatUrls("192.168.0.1") == ["URL_IP(192.168.0.1)"])
        #expect(Self.formatUrls("192.168.0.1.100").isEmpty)
        #expect(
            Self.formatUrls("2001:0db8:85a3:0000:0000:8a2e:0370:7334") == [
                "URL_IP(2001:0db8:85a3:0000:0000:8a2e:0370:7334)"
            ]
        )
        #expect(Self.formatUrls("::1") == ["URL_IP(::1)"])
        #expect(
            Self.formatUrls("2a01:0fb8:3c4d:0015::122f:1a2b") == [
                "URL_IP(2a01:0fb8:3c4d:0015::122f:1a2b)"
            ]
        )
        #expect(Self.formatUrls("2a01:0fb8:3c4d:0015::122f:1a2b:1a2b:1a2b").isEmpty)
        #expect(Self.formatUrls("00:0a:85:9a:63:16") == ["URL_MAC(00:0a:85:9a:63:16)"])

        let plainText = MecariText("東京")
        #expect(plainText.urlTypes.isEmpty)

        let urlText = MecariText("URL: google.co.jp/x")
        #expect(urlText.urlTypes.count == urlText.count())
        #expect(urlText.urlTypes[0] == .none)
        #expect(urlText.urlTypes[5] == .urlDomain)
        #expect(urlText.urlTypes[17] == .urlPathQueryFragment)
    }
}
