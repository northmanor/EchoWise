import XCTest
@testable import EchoWiseCore

final class NoteHTMLTests: XCTestCase {
    let md = """
    <span style="color:#8a8a8a;font-size:12px">由 DeepSeek 整理于 2026-10-19 13:00</span>

    # 会议纪要精要｜季度复盘
    > [!结论] 电池方案 **按 B 推进**
    ## 决议
    - {{新增}} 增加 <span style="color:#d32f2f">风险评审</span>
      - 子项 ==重点==
    1. 第一
    | 事项 | 负责人 |
    |---|---|
    | 报价 | 张三 |
    行内 `<script>` 代码 和 <script>alert(1)</script>
    """

    func testRendersStructureWithInlineStylesOnly() {
        let h = NoteHTML.fragment(md)
        XCTAssertFalse(h.contains("<style"), "clipboard HTML must not rely on <style> blocks")
        XCTAssertTrue(h.contains("color:#6e7781;font-size:12px;\">由 DeepSeek"), "provenance is small grey text")
        XCTAssertTrue(h.contains("💡 结论") && h.contains("<b>按 B 推进</b>"), "callout card with its title")
        XCTAssertTrue(h.contains("background:#dafbe1;") && h.contains("color:#1a7f37;") && h.contains("新增"), "badge is a green pill")
        XCTAssertTrue(h.contains("color:#d32f2f;") && h.contains("风险评审"))
        XCTAssertTrue(h.contains("<ul") && h.contains("<ol") && h.contains("<table") && h.contains("<th "))
        XCTAssertTrue(h.contains("&lt;script&gt;"), "raw tags are escaped, never passed through")
        XCTAssertFalse(h.contains("<script"))
    }

    func testPlainTextHasNoMarkup() {
        let t = NoteHTML.plainText(md)
        XCTAssertTrue(t.contains("会议纪要精要｜季度复盘") && t.contains("• 【新增】 增加 风险评审") && t.contains("报价\t张三"))
        for bad in ["<span", "**", "{{", "[!结论]", "|---"] { XCTAssertFalse(t.contains(bad), bad) }
    }

    func testDarkThemeKeepsDarkTextReadable() {
        let h = NoteHTML.fragment(#"<span style="color:#000000">黑字</span>"#, theme: .dark)
        XCTAssertFalse(h.contains("color:#000000;"))
    }
}
