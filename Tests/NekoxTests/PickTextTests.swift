@testable import Nekox
import XCTest

/// What is found in the text of a terminal. Everything here is the newest first, as the user sees it.
final class PickTextTests: XCTestCase {
    private func items(_ string: String, part: Int = .max / 2) -> [(kind: PickKind, text: String, isRepeated: Bool)] {
        let text = PickText(string)
        var parser = PickParser(text), items: [PickItem] = []
        while !parser.isDone { items += parser.next(part) }
        return items.map { ($0.kind, text[$0], $0.isRepeated) }
    }

    private func found(_ kind: PickKind, _ string: String) -> [String] { items(string).filter { $0.kind == kind }.map(\.text) }

    private func check(_ kind: PickKind, _ cases: [(String, [String])], line: UInt = #line) {
        for (string, wanted) in cases { XCTAssertEqual(found(kind, string), wanted, string, line: line) }
    }

    // MARK: Addresses

    func testAddresses() {
        check(.url, [
            ("remote:   https://github.com/a/b/compare/main...perf/heap-return?expand=1", ["https://github.com/a/b/compare/main...perf/heap-return?expand=1"]),
            ("http://localhost:5173/login", ["http://localhost:5173/login"]),
            ("open https://a.dev/x?q=1&r=[2]#part-3, then", ["https://a.dev/x?q=1&r=[2]#part-3"]),
            ("ssh://git@host:22/repo.git file:///tmp/a.txt", ["file:///tmp/a.txt", "ssh://git@host:22/repo.git"]),
            ("postgres://user@db:5432/main ws://[::1]:80/live", ["ws://[::1]:80/live", "postgres://user@db:5432/main"]),
            ("git clone git@github.com:owner/repo.git", ["git@github.com:owner/repo.git"]),
            ("origin\tgit@github.com:owner/repo.git (fetch)", ["git@github.com:owner/repo.git"]),
            ("https:// http://. x:// a://b", []),
            ("https://a.dev/1,https://a.dev/2;https://a.dev/3", ["https://a.dev/3", "https://a.dev/2", "https://a.dev/1"]),
            ("https://web.archive.org/web/2020/https://a.dev/", ["https://web.archive.org/web/2020/https://a.dev/"]),
        ])
    }

    func testAnAddressKeepsItsOwnBracketsAndLeavesThoseAroundIt() {
        let page = "https://en.wikipedia.org/wiki/Swift_(bird)"
        check(.url, [
            (page, [page]),
            ("(\(page))", [page]),
            ("[a bird](\(page)).", [page]),
            ("see (\(page)), or not", [page]),
            ("<\(page)>", [page]),
            ("\"\(page)\", '\(page)?a=1' `\(page)?b=1`", ["\(page)?b=1", "\(page)?a=1", page]),
            ("{\"url\":\"https://a.dev/x\"}", ["https://a.dev/x"]),
            ("[https://a.dev/x]", ["https://a.dev/x"]),
            ("**https://a.dev/x**", ["https://a.dev/x"]),
            ("https://a.dev/{id}/x", ["https://a.dev/{id}/x"]),
            ("href='https://a.dev/x'>", ["https://a.dev/x"]),
            ("https://a.dev/it's", ["https://a.dev/it's"]),
        ])
    }

    func testAnAddressEndsWithTheSentenceAndAtChinese() {
        check(.url, [
            ("Look at https://a.dev/x.", ["https://a.dev/x"]),
            ("https://a.dev/x! https://a.dev/y?", ["https://a.dev/y", "https://a.dev/x"]),
            ("请看https://a.dev/x。然后", ["https://a.dev/x"]),
            ("地址是：https://a.dev/x，另外（https://a.dev/y）", ["https://a.dev/y", "https://a.dev/x"]),
            ("打开https://a.dev/x就可以了", ["https://a.dev/x"]),
            ("「https://a.dev/x」、https://a.dev/y；", ["https://a.dev/y", "https://a.dev/x"]),
            ("│ https://a.dev/x │", ["https://a.dev/x"]),
            ("https://a.dev/x│https://a.dev/y", ["https://a.dev/y", "https://a.dev/x"]),
            // Cut off by the program that shows it.
            ("https://a.dev/some/long…", []),
        ])
    }

    // MARK: Paths

    func testPaths() {
        check(.path, [
            ("/home/me/code/runtime.rs:72", ["/home/me/code/runtime.rs:72"]),
            ("  --> src/components/LoginForm.tsx:12:5", ["src/components/LoginForm.tsx:12:5"]),
            ("~/notes ./run.sh ../lib/a ~/.ssh/config", ["~/.ssh/config", "../lib/a", "./run.sh", "~/notes"]),
            ("cd .. && ls ../ ./", ["./", "../"]),
            ("Compiling LoginForm.swift and main.rs:7", ["main.rs:7", "LoginForm.swift"]),
            ("error: src/main.rs:12:5: expected", ["src/main.rs:12:5"]),
            ("src/a.ts(12,5): error", ["src/a.ts"]),
            ("PATH=/usr/bin:/opt/bin --config=./a.toml -I/usr/include", ["/usr/include", "./a.toml", "/opt/bin", "/usr/bin"]),
            ("ffl:/home/me/x", ["/home/me/x"]),
            ("app/[id]/page.tsx app/(auth)/login/page.tsx app/[...slug]/x.ts", ["app/[...slug]/x.ts", "app/(auth)/login/page.tsx", "app/[id]/page.tsx"]),
            ("node_modules/@scope/pkg/index.js @src/main.ts", ["src/main.ts", "node_modules/@scope/pkg/index.js"]),
            ("a.test.ts archive.tar.gz", ["archive.tar.gz", "a.test.ts"]),
            ("feat/pick-text /tmp /tmp/", ["/tmp/", "/tmp", "feat/pick-text"]),
            ("+src/new.rs", ["src/new.rs"]),
            ("src/über/café.md", ["src/über/café.md"]),
        ])
    }

    func testAPathLeavesWhatIsAroundIt() {
        check(.path, [
            ("\"/tmp/a.txt\" '/tmp/b.txt' `/tmp/c.txt`", ["/tmp/c.txt", "/tmp/b.txt", "/tmp/a.txt"]),
            ("(see /tmp/a.txt), [src/b.rs]; {src/c.rs}", ["src/c.rs", "src/b.rs", "/tmp/a.txt"]),
            ("It is in src/main.rs. And in /tmp/x/.", ["/tmp/x/", "src/main.rs"]),
            ("修改了src/main.rs，还有（/tmp/a.txt）。", ["/tmp/a.txt", "src/main.rs"]),
            ("文件/tmp/a.txt已保存", ["/tmp/a.txt"]),
            ("│ src/a.rs │ src/b.rs │", ["src/b.rs", "src/a.rs"]),
            ("src/a.rs:12。", ["src/a.rs:12"]),
            ("src/a.rs:", ["src/a.rs"]),
        ])
    }

    func testAPathWithChineseInIt() {
        check(.path, [
            ("/Users/me/文档/设计稿.png", ["/Users/me/文档/设计稿.png"]),
            ("~/文档/a.md:12:3 ./设计/稿 ../图片/一.png", ["../图片/一.png", "./设计/稿", "~/文档/a.md:12:3"]),
            ("已保存到/Users/me/文档/设计稿.png，请查看", ["/Users/me/文档/设计稿.png"]),
            ("已保存到~/文档/设计稿.png。", ["~/文档/设计稿.png"]),
            ("见（/Users/me/文档/第2版说明/a.txt）。", ["/Users/me/文档/第2版说明/a.txt"]),
            ("/Users/me/文档/设计稿.png已保存", ["/Users/me/文档/设计稿.png"]),
            ("把/tmp/甲.txt和/tmp/乙.txt合并", ["/tmp/乙.txt", "/tmp/甲.txt"]),
            ("从/tmp/foo到/tmp/bar", ["/tmp/bar", "/tmp/foo"]),
            ("从/Users/me/文档到/tmp/bar", ["/tmp/bar", "/Users/me/文档"]),
            ("/Users/me/报告（终稿）.pdf", ["/Users/me/报告（终稿）.pdf"]),
            ("src/文件/0.rs:7 docs/设计/", ["docs/设计/", "src/文件/0.rs:7"]),
            ("modified: 文档/设计稿.md 图.png", ["图.png", "文档/设计稿.md"]),
            ("--out=/Users/me/文档/a.txt", ["/Users/me/文档/a.txt"]),
            ("│ /Users/me/文档/a.txt │", ["/Users/me/文档/a.txt"]),
            // In a sentence what follows belongs to it. By itself nobody can tell, so there are both.
            ("请打开/tmp/foo目录", ["/tmp/foo"]),
            ("/data/v2备份", ["/data/v2备份", "/data/v2"]),
            // Cut off by the program that shows it.
            ("/Users/me/文档…", []),
        ])
    }

    func testAPathWithSpacesInIt() {
        check(.path, [
            ("open \"/Users/me/My File.txt\"", ["/Users/me/My File.txt"]),
            ("'~/My Docs/a b.md' `./My Dir/x`", ["./My Dir/x", "~/My Docs/a b.md"]),
            ("File \"/Users/me/My App/main.py\", line 3", ["/Users/me/My App/main.py"]),
            ("“/Users/me/我的 文件.txt” 「/Users/me/另 一个」", ["/Users/me/另 一个", "/Users/me/我的 文件.txt"]),
            ("--out=\"/Users/me/报告，终稿 2.pdf\"", ["/Users/me/报告，终稿 2.pdf"]),
            ("cat /Users/me/My\\ File\\ \\(1\\).txt /tmp/b.txt", ["/tmp/b.txt", "/Users/me/My\\ File\\ \\(1\\).txt"]),
            // Not a path but a command, or a sentence.
            ("\"/bin/ls -l /tmp\"", ["/tmp", "/bin/ls"]),
            ("'/tmp/a.txt is missing'", ["/tmp/a.txt"]),
            ("\"/tmp/a.txt\" and \"/tmp/b.txt\"", ["/tmp/b.txt", "/tmp/a.txt"]),
            ("don't /tmp/a it's", ["/tmp/a"]),
        ])
    }

    /// Worse than none: it looks right, and there is no such file.
    func testNoPathStartsInTheMiddleOfAnother() {
        for string in ["src/文件/0.rs:0", "/Users/me/文档/稿/b.txt", "文档/稿/b.txt", "v2说明/b.txt", "https://a.dev/文档/b.txt", "\"/Users/me/My Dir/b.txt\"", "/Users/me/My\\ Dir/b.txt", "前端/后端", "读/write"] {
            for path in found(.path, string) where path.hasPrefix("/") { XCTAssertTrue(path.hasPrefix("/Users/me/") && path.hasSuffix("/b.txt"), "\(path) in \(string)") }
        }
    }

    func testWhatOnlyLooksLikeAPath() {
        for string in [
            "and/or", "1/2 24/7 2026/12/27", "10.5MB/s", "// a comment", "</div>", "console.log(x)", "v1.2.3 3.14", "e.g. this", "me@example.com",
            "example.com/page", "localhost:5173/login", "--foo/bar", "…/src/main.rs", ".../src/main.rs", "src/very/long…", "I/O", "foo.map(x)", "https://a.dev/x/y.html", "/",
        ] {
            XCTAssertEqual(found(.path, string), [], string)
        }
    }

    // MARK: Words and lines

    func testWordsAndHashes() {
        check(.word, [
            ("ffl:p-6d77c574d9264186 is here", ["here", "ffl:p-6d77c574d9264186"]),
            ("(hello), \"world\"; name=value", ["value", "name", "world", "hello"]),
            ("修复了LoginForm的登录过期问题", ["的登录过期问题", "LoginForm"]),
            ("a bc def ghij ---- ....", ["ghij"]),
        ])
        check(.hash, [
            ("commit ada94f710ce278458df0db8f1e5708fd10a23e99", ["ada94f710ce278458df0db8f1e5708fd10a23e99"]),
            ("ada94f7 deadbeef 1234567 abc12", ["ada94f7"]),
        ])
    }

    func testLines() {
        check(.line, [
            ("  Executed 866 tests   \n│ in a frame │\n──────────\nabc\n", ["in a frame", "Executed 866 tests"]),
            ("one line\none line", ["one line"]),
        ])
    }

    func testTheNewestComesFirstAndNothingTwice() {
        let all = items("https://a.dev/1 src/a.rs\nhttps://a.dev/2\nhttps://a.dev/1\n")
        XCTAssertEqual(all.filter { !$0.isRepeated }.map(\.text), ["https://a.dev/1", "https://a.dev/2", "src/a.rs", "https://a.dev/1 src/a.rs"])
        // Among the lines there are also those that are nothing but an address.
        XCTAssertEqual(all.filter { $0.kind == .line }.map(\.text), ["https://a.dev/1", "https://a.dev/2", "https://a.dev/1 src/a.rs"])
        XCTAssertEqual(found(.word, "see src/main.rs there"), ["there", "src/main.rs"])
    }

    func testItDoesNotMatterHowMuchIsReadAtOnce() {
        let string = (0 ..< 300).map { "line \($0) https://a.dev/\($0 % 7) src/文件/\($0).rs:\($0)" }.joined(separator: "\n") + "\n\n"
        let whole = items(string)
        XCTAssertGreaterThan(whole.count, 900)
        for part in [1, 50, 4096] {
            let parts = items(string, part: part)
            XCTAssertEqual(parts.map(\.text), whole.map(\.text), "\(part)")
            XCTAssertEqual(parts.map(\.isRepeated), whole.map(\.isRepeated), "\(part)")
        }
    }

    func testNothingThatCouldDoSomethingInATerminal() {
        let text = PickText("a\u{1B}[31mred\rtail\u{7F}x\u{85}y\u{202E}z\u{200B}q\tend\nnext")
        XCTAssertEqual(String(decoding: text.bytes, as: UTF8.self), "a [31mred tail x  y   z   q end\nnext")
        for item in items("one\u{7}two\rthree \u{1B}]0;title\u{7} https://a.dev/\u{8}x\u{9B}31m four\u{0}five") {
            XCTAssertTrue(item.text.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }, item.text.debugDescription)
        }
    }

    func testAVeryLongLine() {
        let address = "https://a.dev/" + String(repeating: "abc(d)/", count: 40000) + "end"
        let string = String(repeating: "word ", count: 60000) + address + String(repeating: " 中文字", count: 20000) + String(repeating: "([{", count: 20000)
        let start = ContinuousClock.now
        XCTAssertEqual(found(.url, string), [address])
        // A step back for every step ahead would take minutes.
        XCTAssertLessThan(start.duration(to: .now), .seconds(20))
        let odd = ["/a中", "中/", "'/a ", "/a（", "/a\\ ", "中a/中", "/中文字"].map { String(repeating: $0, count: 30000) }.joined(separator: " ")
        let again = ContinuousClock.now
        _ = items(odd)
        XCTAssertLessThan(again.duration(to: .now), .seconds(20))
        let text = PickText(string)
        var parser = PickParser(text)
        let line = parser.next(1).last
        XCTAssertEqual(line.map { text.short($0).count }, 401)
        // The end of an address says what it is.
        let long = PickText("/Users/me/" + String(repeating: "中文/", count: 200) + "end.png")
        var other = PickParser(long)
        let short = other.next(1).first { $0.kind == .path }.map { long.short($0) } ?? ""
        XCTAssertTrue(short.hasPrefix("/Users/me/中文/") && short.hasSuffix("中文/end.png"), short)
        XCTAssertFalse(short.contains("\u{FFFD}"))
        XCTAssertLessThanOrEqual(short.utf8.count, 406)
    }

    /// A letter in the middle goes as a whole, and never stays with a "…" in it that stands for nothing.
    func testAnAddressThatIsOnlyJustTooLong() {
        for (letter, start, end) in [("中", 199, 199), ("中", 198, 200), ("中", 200, 198), ("😀", 199, 198), ("😀", 198, 200), ("é", 199, 200)] {
            let head = String(repeating: "a", count: start), tail = String(repeating: "b", count: end), whole = head + letter + tail
            let short = PickText(whole).short(PickItem(start: 0, length: UInt32(whole.utf8.count), kind: .path, isRepeated: false))
            XCTAssertEqual(short, head.prefix(200) + "…" + tail.suffix(200), "\(letter) \(start)")
        }
    }

    // MARK: Search

    func testEveryWordHasToBeThere() {
        let text = PickText("Fix LoginForm in src/Login.swift\nÉtat des lieux\n修复登录过期")
        var parser = PickParser(text)
        let items = parser.next(.max / 2)
        func lines(_ query: String) -> [String] {
            (PickQuery(query).filter(items[...], of: .line, in: text) ?? []).map { text[items[Int($0)]] }
        }
        XCTAssertEqual(lines("login"), ["Fix LoginForm in src/Login.swift"])
        XCTAssertEqual(lines("SWIFT fix"), ["Fix LoginForm in src/Login.swift"])
        XCTAssertEqual(lines("swift nothing"), [])
        XCTAssertEqual(lines("état"), ["État des lieux"])
        XCTAssertEqual(lines("登录"), ["修复登录过期"])
        XCTAssertEqual(lines("  ").count, 3)
        // Not a part of what stands beside it.
        XCTAssertEqual(PickQuery("swift état").filter(items[...], of: .all, in: text), [])
    }
}
