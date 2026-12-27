import JavaScriptCore
@testable import Nekox
import XCTest

/// align.js without a page. Rather lost than somewhere else, and never done without a reason.
@MainActor
final class DocumentAlignTests: XCTestCase {
    private struct Found: Decodable, Equatable {
        var phase: String
        var isLost: Bool
        var text: String?
        var changes: [String]
    }

    private var context: JSContext!

    override func setUp() async throws {
        context = JSContext()
        context.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "") }
        try context.evaluateScript(ViewerFiles.script("align.js"))
        context.evaluateScript("""
        const { read, versionOf, capture, follow, rawOf, strip } = nekoxAlign;
        const documentOf = (lines) => {
          let raw = '';
          const units = lines.map((line) => { const from = raw.length; raw += line + '\\n'; return { from, to: from + line.length }; });
          return read(raw, units);
        };
        /// The note on the last place with this text. With `isKnown`, the version before is there to compare with.
        function run(before, after, quote, phase, isKnown) {
          const old = documentOf(before), next = documentOf(after);
          const from = old.text.lastIndexOf(strip(quote));
          const note = { phase, anchor: capture(old, from, from + strip(quote).length) };
          const { phase: now, isLost, from: a, to: b, changes } = follow(next, note, isKnown ? versionOf(old) : null);
          return JSON.stringify({ phase: now, isLost, text: a === null ? null : rawOf(next, a, b), changes: changes.map((c) => rawOf(next, c.from, c.to)) });
        }
        """)
    }

    /// `known`: whether the version before is there to compare with.
    private func check(_ before: [String], _ after: [String], _ quote: String, _ expected: Found, phase: String = "sent", known: [Bool] = [false, true], line: UInt = #line) throws {
        for isKnown in known {
            XCTAssertEqual(try result(before, after, quote, phase, isKnown), expected, "known: \(isKnown)", line: line)
        }
    }

    private func result(_ before: [String], _ after: [String], _ quote: String, _ phase: String, _ isKnown: Bool) throws -> Found {
        let text = try XCTUnwrap(context.objectForKeyedSubscript("run")?.call(withArguments: [before, after, quote, phase, isKnown])?.toString())
        return try JSONDecoder().decode(Found.self, from: Data(text.utf8))
    }

    private let lost = Found(phase: "sent", isLost: true, text: nil, changes: [])
    private func open(_ text: String) -> Found { Found(phase: "sent", isLost: false, text: text, changes: []) }
    private func done(_ text: String, _ changes: String...) -> Found { Found(phase: "done", isLost: false, text: text, changes: changes) }

    func testAnUnchangedParagraphIsNeverDone() throws {
        let before = ["A", "参数", "参数说明 A", "返回值", "B", "参数", "参数说明 B", "返回值"]
        // Only what is around it has changed, and the same is around another one.
        try check(before, ["A", "参数", "参数说明 A", "返回值", "B", "入参", "参数说明 B", "结果"], "参数说明 B", open("参数说明 B"))
        try check(before, ["A", "参数", "参数说明 A", "返回值", "B", "参数", "新的", "参数说明 B", "返回值"], "参数说明 B", open("参数说明 B"))
        try check(["一", "目标段落", "三", "四"], ["一", "三", "四", "目标段落"], "目标段落", open("目标段落"))
        // Two paragraphs, with a new one between them, or far apart by now.
        try check(["头", "甲段落的内容", "乙段落的内容", "尾"], ["头", "甲段落的内容", "新的", "乙段落的内容", "尾"], "甲段落的内容乙段落的", open("甲段落的内容\n新的\n乙段落的"))
        try check(["头", "甲段落的内容", "乙段落的内容", "尾"], ["头", "乙段落的内容", "尾", "甲段落的内容"], "甲段落的内容乙段落的", lost)
        try check(before, ["A", "参数", "参数说明 A", "返回值", "B", "参数", "参数说明 B，补充", "返回值"], "参数说明 B", done("参数说明 B，补充", "补充"))
    }

    func testOneOfTwoWithTheSameText() throws {
        let before = ["A", "参数", "无", "返回值", "B", "参数", "无", "返回值"]
        try check(before, ["A", "参数", "无", "返回值", "B2", "参数", "无", "返回值", "尾"], "无", open("无"))
        // Nobody can say which one is left.
        try check(before, ["A", "参数", "无", "返回值", "B", "参数", "x：数字", "返回值"], "无", lost)
    }

    func testADeletedParagraphIsNotItsNeighbour() throws {
        let gone = "如果请求超时，直接返回错误并记录日志。", other = "如果鉴权失败，直接返回错误并记录日志。"
        try check(["列表", gone, other, "尾"], ["列表", other, "尾"], "请求超时", lost)
        try check(["列表", gone, other, "尾"], ["清单", other, "尾巴"], "请求超时", lost)
        // A few of its words in a long paragraph about something else.
        let long = "这是另一段很长的文字，里面顺带提到重试一次就停这几个字，但讲的完全是别的事情，和原来那一段没有任何关系。"
        try check([long, "甲", "重试一次就停", "乙"], ["丙", long, "丁"], "重试一次", lost)
        try check(["甲", "重试一次就停", "乙"], ["丙", long, "丁"], "重试一次", lost, known: [false])
    }

    /// The same words are somewhere else too, but what is around these is nowhere else.
    func testACopyWithItsOwnNeighbours() throws {
        let before = ["安装", "待补充", "升级", "卸载", "待补充", "常见问题"]
        try check(before, ["安装", "待补充", "升级", "卸载", "运行 brew uninstall nekox。", "常见问题"], "待补充", done("运行 brew uninstall nekox。", "运行 brew uninstall nekox"))
        try check(before, ["安装", "待补充", "升级", "卸载", "常见问题"], "待补充", lost)
        // This one is still there, and the other one is not.
        try check(before, ["安装", "用 brew 安装。", "升级", "卸载", "先退出应用。", "待补充", "常见问题"], "待补充", open("待补充"))
        try check(before, ["安装", "用 brew 安装。", "升级", "卸载", "待补充", "常见问题"], "待补充", open("待补充"))
        // Two lines, one of which is elsewhere as well.
        let code = ["func a() {", "return nil", "}", "func b() {", "let x = 1", "return nil", "}"]
        try check(code, ["func a() {", "return nil", "}", "func b() {", "let x = 1", "return x", "}"], "let x = 1\nreturn nil", done("let x = 1\nreturn x", "x"))
    }

    func testLinesThatRepeatInOneNote() throws {
        let before = ["start", "alpha", "beta", "beta", "end"]
        try check(before, ["start", "alpha", "inserted", "beta", "end"], "alphabetabeta", done("alpha\ninserted\nbeta", "inserted"))
        try check(before, ["start", "alpha", "beta", "end"], "alphabetabeta", done("alpha\nbeta"))
        try check(before, ["start", "alpha", "beta", "inserted", "beta", "end"], "alphabetabeta", open("alpha\nbeta\ninserted\nbeta"))
    }

    /// "Say more" is what most notes ask for.
    func testAShortParagraphThatGrows() throws {
        let short = "断开后立即重试一次。", long = "断开后先立即重试一次；如果还是失败，就按 1、2、4 秒的间隔继续重试，最多五次，之后停下来并提示用户检查网络连接是否正常。"
        func grown(_ before: [String], _ after: [String], _ quote: String, _ text: String, line: UInt = #line) throws {
            let reply = try result(before, after, quote, "sent", true)
            XCTAssertEqual(reply.phase, "done", line: line)
            XCTAssertEqual(reply.text, text, line: line)
        }
        try grown(["一", "二", short], ["一", "二", long], "立即重试", long)
        try grown([short, "二", "三"], [long, "二", "三"], "立即重试", long)
        try grown(["一", "二", short], ["一", "二", long, "具体数字见附录。"], "立即重试", long)
        // With the one next to it.
        let other = "记住上次的地址。", more = "把上次连接成功的地址记住并写进本地设置，下次启动时先试这个地址，三秒内连不上再回到依次尝试全部地址的老办法。"
        for (first, second, a, b) in [(short, other, long, more), (other, short, more, long)] {
            try grown(["一", first, second, "尾"], ["一", a, b, "尾"], String(first.prefix(4)), a)
            try grown(["一", first, second, "尾"], ["一", a, b, "尾"], String(second.prefix(4)), b)
            try grown(["一", first, second], ["一", a, b], String(second.prefix(4)), b)
        }
        let english = "Retry once.", said = "Retry the request once right after the connection was lost, and then wait for one, two and four seconds before the next attempts are made."
        try grown(["One", english], ["One", said], english, said)
    }

    func testWhatGrowsIsNotTheOneThatWasDeleted() throws {
        let gone = "如果请求超时，直接返回错误并记录日志。", other = "如果鉴权失败，直接返回错误并记录日志。"
        let more = "如果鉴权失败，直接返回错误并记录日志，同时提示用户重新登录；连续失败三次以后锁定账号十分钟。"
        try check(["列表", gone, other], ["列表", more], "请求超时", lost, known: [true])
        try check(["列表", gone, other, "尾"], ["清单", more, "尾巴"], "请求超时", lost, known: [true])
        XCTAssertEqual(try result(["列表", gone, other], ["列表", more], "鉴权失败", "sent", true).phase, "done")
        // It has more words of the one that is gone, and the one that is left is in there as a whole.
        let all = "发送失败时等待网络恢复，然后重新发送队列里的消息和文件。"
        try check(["列表", all, "发送失败时提示用户。", "尾"], ["列表", "发送失败时提示用户，并等待网络恢复，然后重新发送消息。", "尾"], "队列里", lost, known: [true])
        // The last one is gone, and what is new there is about something else.
        try check(["一", "断开后立即重试一次。"], ["一", "附录：本文由值班同学维护，有问题请直接在群里联系，工作日当天回复。"], "立即重试", lost)
        // A few words in a long paragraph that was there before.
        let long = "这段文字以前就有，里面也提到断开后立即重试一次，不过讲的是旧版本。"
        try check(["一", long, "二", "断开后立即重试一次。"], ["一", "二", long], "立即重试", lost)
    }

    func testTheStartAndTheEndAreNoNeighbours() throws {
        let sections = ["## 风险", "风险一：网络抖动", "风险二：耗电增加", "## 时间表", "周五上线"]
        try check(["一", "二", "最后一段在这里结束"], ["一", "二"] + sections, "最后一段", lost)
        try check(["开头一段在这里", "二", "三"], sections + ["二", "三"], "开头一段", lost)
        try check(["一", "二", "最后一段在这里结束"], ["一", "二", "最后一段在这里结束，补一句"], "最后一段", done("最后一段在这里结束，补一句", "补一句"))
    }

    func testADraftStaysInItsParagraph() throws {
        let other = "备注：历史上我们也考虑过同时尝试所有地址，但当时没做。"
        let lost = Found(phase: "draft", isLost: true, text: nil, changes: [])
        try check(["一", "我们同时尝试所有地址，取最快的。", "二", other], ["一", "我们依次试每个地址，取第一个。", "二", other], "我们同时尝试所有地址", lost, phase: "draft")
        context.evaluateScript("function own(before, after) { const old = documentOf(before), from = old.text.indexOf('同时尝试所有地址'); return follow(documentOf(after), { phase: 'draft', anchor: capture(old, from, from + 8) }).isLost; }")
        let isLost = context.objectForKeyedSubscript("own")?.call(withArguments: [["一", "我们同时尝试所有地址，取最快的。", "二", other], ["一", "我们依次试每个地址，取第一个。", "二", other]])?.toBool()
        XCTAssertEqual(isLost, true, "the same words elsewhere are not the note's")
    }

    func testALostOneDoesNotTurnUpElsewhere() throws {
        // Sections change places: the paragraph is gone, and another old one is where it was.
        let result = context.evaluateScript("""
        (() => {
          const first = documentOf(['头', '目标段落写的是重连', '中', '另一段无关文字', '尾']), from = first.text.indexOf('目标');
          const second = documentOf(['头', '另一段无关文字', '中', '尾']);
          const note = { phase: 'sent', anchor: capture(first, from, from + 4) };
          const lost = follow(second, note, versionOf(first));
          // Later, and also after the app has started again.
          const later = follow(second, { ...note, ...lost }), third = follow(first, { ...note, ...lost });
          return [lost.phase, lost.isLost, later.phase, later.isLost, third.phase, third.isLost].join();
        })()
        """)?.toString()
        XCTAssertEqual(result, "sent,true,sent,true,sent,false")
    }

    /// With the square of the size this takes many seconds.
    func testManyNotesBetweenTheSameLines() {
        let start = ContinuousClock.now
        let count = context.evaluateScript("""
        (() => {
          const lines = [...Array(8000)].map((_, i) => i % 2 ? '}' : `let value${i} = compute(${i * 7919 % 10007})`);
          const old = documentOf(lines), next = documentOf(lines.map((line, i) => i % 5 ? line : line + ' // changed'));
          const notes = old.units.filter((_, i) => i % 10 === 0).map(({ from, to }) => ({ phase: 'sent', anchor: capture(old, from, to) }));
          return notes.filter((note) => follow(next, note).phase === 'done').length;
        })()
        """)?.toInt32()
        XCTAssertEqual(count, 800)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }
}
