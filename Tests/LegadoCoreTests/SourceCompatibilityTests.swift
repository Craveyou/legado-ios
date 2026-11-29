import Foundation
import Testing
@testable import LegadoCore

struct SourceCompatibilityTests {
    @Test func lossyFieldsAndUnknownRuleDataSurviveBookSourceRoundTrip() throws {
        let input = #"{"bookSourceUrl":"https://roundtrip.test","bookSourceName":"扩展源","enabled":"1","enabledExplore":0,"bookSourceType":"2","respondTime":"1200","futureOption":{"token":"keep"},"ruleSearch":"{\"bookList\":\"$.books\",\"name\":\"$.name\",\"bookUrl\":\"$.url\",\"futureRule\":{\"x\":true}}"}"#
        var source = try JSONDecoder().decode(BookSource.self, from: Data(input.utf8))
        #expect(source.enabled)
        #expect(!source.enabledExplore)
        #expect(source.bookSourceType == 2)
        #expect(source.respondTime == 1_200)

        source.bookSourceName = "已编辑"
        source.ruleSearch?.name = "$.title"
        let restored = try JSONDecoder().decode(BookSource.self, from: JSONEncoder().encode(source))
        #expect(restored == source)
        let json = try JSONValue.decode(data: JSONEncoder().encode(restored))
        #expect(json["futureOption"]?["token"] == .string("keep"))
        #expect(json["ruleSearch"]?["futureRule"]?["x"] == .bool(true))
        #expect(restored.ruleSearch?.name == "$.title")
        #expect(json["additionalFields"] == nil)
    }

    @Test func emptyRuleBlocksAndCookieJarDefaultsSurviveBookSourceRoundTrip() throws {
        let input = #"[{"bookSourceUrl":"https://default-cookie.test","bookSourceName":"默认"},{"bookSourceUrl":"https://null-cookie.test","bookSourceName":"空值","ruleExplore":{},"enabledCookieJar":null}]"#
        let sources = try JSONDecoder().decode([BookSource].self, from: Data(input.utf8))
        #expect(sources[0].enabledCookieJar == true)
        #expect(sources[1].enabledCookieJar == nil)
        #expect(sources[1].ruleExplore != nil)
        let restored = try JSONDecoder().decode([BookSource].self, from: JSONEncoder().encode(sources))
        #expect(restored == sources)
    }

    @Test func responseHonorsLegacyHTMLCharsetWithoutRequestOverride() throws {
        let encoding = try #require(HTTPTextDecoder.encoding(named: "gbk"))
        let html = "<meta http-equiv='Content-Type' content='text/html; charset=gbk'><h1>中文正文</h1>"
        let data = try #require(html.data(using: encoding))
        let response = HTTPResponse(data: data, statusCode: 200, headers: [:], finalURL: URL(string: "https://fixture.test")!)
        #expect(response.decodedText == html)
    }
}
