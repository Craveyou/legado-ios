import Foundation
import Testing
@testable import LegadoCore

struct SampledRequestRegressionTests {
    @Test func lenientSeparatorsDoNotRewriteQuotedCookieOrURLValues() throws {
        let value = try LegadoURLBuilder.decodeLenientJSON(#"{type=>app, 'Cookie':'token=a=b; mode=pc', referer:'https://fixture.invalid/?a=b', retry:2, enabled:false, empty:null}"#)
        #expect(value["type"] == .string("app"))
        #expect(value["Cookie"] == .string("token=a=b; mode=pc"))
        #expect(value["referer"] == .string("https://fixture.invalid/?a=b"))
        #expect(value["retry"] == .number(2))
        #expect(value["enabled"] == .bool(false))
        #expect(value["empty"] == .null)
    }

    @Test func unquotedWebViewFlagUsedByAudioSourceParses() throws {
        let request = try LegadoURLBuilder().prepare("https://request.fixture.invalid/audio,{webView:“true”}")
        #expect(request.useWebView)
    }

    @Test func lenientValuesKeepCommentsAndPutRuleExpressionsWorking() throws {
        let options = try LegadoURLBuilder.decodeLenientJSON("{retry: 2 /* comment */, enabled: FALSE, word: 小说}")
        #expect(options["retry"] == .number(2))
        #expect(options["enabled"] == .bool(false))
        #expect(options["word"] == .string("小说"))
        let put = try LegadoURLBuilder.decodeLenientJSON("{id:$.books[0].id, name:name}", quoteUnquotedValues: true)
        #expect(put["id"] == .string("$.books[0].id"))
        #expect(put["name"] == .string("name"))
        #expect(throws: (any Error).self) { try LegadoURLBuilder.decodeLenientJSON("{broken:}") }
    }
}
