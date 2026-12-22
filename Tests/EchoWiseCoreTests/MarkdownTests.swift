import XCTest
@testable import EchoWiseCore

final class MarkdownTests: XCTestCase {
    func testBlocks() {
        let md = """
        # 会议纪要精要｜测试
        - 日期：2026-10-16

        ## 关键要点
        1. 第一条 **重点**
        2. 第二条
          - 子项
        - [ ] 待办 A
        - [x] 已完成 B

        > 引用一行
        > 引用二行

        | 负责人 | 事项 | 时间 |
        |---|:---:|---|
        | 张三 | 跟进 SKU | 周五 |
        | 李四 | 校对 |

        ---
        ```
        code line
        ```
        普通段落
        第二行
        """
        let b = MarkdownBlocks.parse(md)
        XCTAssertEqual(b[0], .heading(level: 1, text: "会议纪要精要｜测试"))
        XCTAssertEqual(b[1], .bullet(indent: 0, text: "日期：2026-10-16", checked: nil))
        XCTAssertEqual(b[2], .heading(level: 2, text: "关键要点"))
        XCTAssertEqual(b[3], .numbered(indent: 0, number: "1.", text: "第一条 **重点**"))
        XCTAssertEqual(b[5], .bullet(indent: 1, text: "子项", checked: nil))
        XCTAssertEqual(b[6], .bullet(indent: 0, text: "待办 A", checked: false))
        XCTAssertEqual(b[7], .bullet(indent: 0, text: "已完成 B", checked: true))
        XCTAssertEqual(b[8], .quote("引用一行\n引用二行"))
        XCTAssertEqual(b[9], .table(header: ["负责人", "事项", "时间"], rows: [["张三", "跟进 SKU", "周五"], ["李四", "校对", ""]]))
        XCTAssertEqual(b[10], .rule)
        XCTAssertEqual(b[11], .code("code line"))
        XCTAssertEqual(b[12], .paragraph("普通段落\n第二行"))
        XCTAssertEqual(b.count, 13)
    }

    func testPlainTextIsParagraphs() {
        let b = MarkdownBlocks.parse("你说你是\n这个玩具很好玩\n\n第二段")
        XCTAssertEqual(b, [.paragraph("你说你是\n这个玩具很好玩"), .paragraph("第二段")])
    }
}
