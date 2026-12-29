import Foundation
import Testing

@testable import FridayCore

@Test func overlappingPages() throws {
  var history = History()
  func page(_ ids: [Int], _ before: Int) throws -> MessagePage {
    let rows = ids.map { ["id": String($0), "text": "hello"] }
    return try JSONDecoder().decode(
      MessagePage.self,
      from: JSONSerialization.data(withJSONObject: [
        "items": rows, "oldestSeq": before, "hasMore": true,
      ]))
  }
  history.prepend(try page([3, 4], 20))
  history.prepend(try page([1, 2, 3], 10))
  #expect(history.messages.map(\.id) == ["1", "2", "3", "4"])
  #expect(history.cursor == 10)
  history.prepend(try page([], 10))
  #expect(history.cursor == nil)
}

@Test func markdownAndSyntax() {
  let code = "let name = \"Friday\" // 你好\nprint(42)"
  let source = "# 标题\n> 引用\n- **列表**\n~~~swift\n" + code + "\n~~~"
  #expect(
    MarkdownBlock.parse(source) == [
      .heading(1, "标题"),
      .quote("引用"),
      .listItem(indent: 0, marker: .bullet, text: "**列表**"),
      .code("swift", code),
    ])
  #expect(Syntax.tokens(code).map(\.1) == [.keyword, .string, .comment, .keyword, .number])
}

@Test func markdownTableAndRichBlocks() {
  let source = """
    ### 一、类似的工具
    | 工具 | 形态 | 对多端的支持 | 适合你吗 |
    | :--- | :---: | ---: | --- |
    | **OpenViking** | 中心化 `a | b` 服务 | 天然多端 \\| 离线重试 | 最贴合（[概览](https://example.com/very/long/path)） |
    | memhub | 本地优先<br>同步 | Git/SSH | 值得借鉴 |

    第一行说明。
    第二行说明。

    > 引用一
    > 引用二

    1. 第一项
      - [x] 子任务已完成
      - [ ] 子任务未完成

    ---
    """
  let blocks = MarkdownBlock.parse(source)
  #expect(blocks.count == 8)
  guard case .heading(3, "一、类似的工具") = blocks[0],
    case .table(let table) = blocks[1],
    case .line("第一行说明。\n第二行说明。") = blocks[2],
    case .quote("引用一\n引用二") = blocks[3],
    case .listItem(indent: 0, marker: .ordered(1), text: "第一项") = blocks[4],
    case .listItem(indent: 1, marker: .task(checked: true), text: "子任务已完成") = blocks[5],
    case .listItem(indent: 1, marker: .task(checked: false), text: "子任务未完成") = blocks[6],
    case .divider = blocks[7]
  else {
    Issue.record("Unexpected blocks: \(blocks)")
    return
  }
  #expect(table.headers == ["工具", "形态", "对多端的支持", "适合你吗"])
  #expect(table.alignments == [.leading, .center, .trailing, .leading])
  #expect(table.rows.count == 2)
  #expect(table.rows[0] == [
    "**OpenViking**",
    "中心化 `a | b` 服务",
    "天然多端 | 离线重试",
    "最贴合（[概览](https://example.com/very/long/path)）",
  ])
  #expect(table.rows[1] == ["memhub", "本地优先\n同步", "Git/SSH", "值得借鉴"])

  // URL target must not inflate estimated column width.
  let widths = table.suggestedColumnWidths()
  #expect(widths.count == 4)
  #expect(widths[0] < widths[2])
  #expect(widths[3] < 216)
}

@Test func markdownRuleDoesNotTriggerTable() {
  let source = "普通文本\n---\n下一段"
  #expect(
    MarkdownBlock.parse(source) == [
      .line("普通文本"),
      .divider,
      .line("下一段"),
    ])
}

@Test func markdownTableHandlesShortAndExtraCells() {
  let source = """
    A | B
    --|--
    only-one |
    one | two | three
    表格后的总结文字。
    """
  let blocks = MarkdownBlock.parse(source)
  #expect(blocks.count == 2)
  guard case .table(let table) = blocks[0],
    case .line("表格后的总结文字。") = blocks[1]
  else {
    Issue.record("Expected table followed by summary paragraph, got: \(blocks)")
    return
  }
  #expect(table.rows == [
    ["only-one", ""],
    ["one", "two | three"],
  ])
}

@Test func toolCallStateDecoding() throws {
  let raw = Data(
    #"{"id":"m1","role":"assistant","blocks":[{"type":"tool-call","callId":"c1","name":"friday_approval_probe","state":"ok","output":"P3_EXECUTED_123"}]}"#
      .utf8)
  let msg = try JSONDecoder().decode(ChatMessage.self, from: raw)
  #expect(msg.tools == ["friday_approval_probe"])
  #expect(msg.toolCalls.count == 1)
  #expect(msg.toolCalls[0].callId == "c1")
  #expect(msg.toolCalls[0].state == "ok")
  #expect(msg.toolCalls[0].output == "P3_EXECUTED_123")
}

@Test func compactRelativeTimeAndWorkspaceFiltering() throws {
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  let nowMs = now.timeIntervalSince1970 * 1000
  #expect(compactRelativeTime(nowMs - 15_000, now: now) == "刚刚")
  #expect(compactRelativeTime(nowMs - 54 * 60_000, now: now) == "54分钟")
  #expect(compactRelativeTime(nowMs - 16 * 3_600_000, now: now) == "16小时")
  #expect(compactRelativeTime(nowMs - 3 * 86_400_000, now: now) == "3天")
  #expect(compactRelativeTime(nowMs - 65 * 86_400_000, now: now) == "2个月")

  let ws1 = try JSONDecoder().decode(
    Workspace.self,
    from: Data(#"{"workspaceId":"w1","path":"/repo/a","title":null,"sessionIds":["s1"]}"#.utf8))
  let ws2 = try JSONDecoder().decode(
    Workspace.self,
    from: Data(#"{"workspaceId":"w2","path":"/repo/b","title":"Project B","sessionIds":[]}"#.utf8))
  #expect(ws1.displayName == "a")
  #expect(ws2.displayName == "Project B")

  let s1 = try JSONDecoder().decode(
    Conversation.self,
    from: Data(#"{"sessionId":"s1","cwd":"/repo/b","updatedAt":100}"#.utf8))
  let s2 = try JSONDecoder().decode(
    Conversation.self,
    from: Data(#"{"sessionId":"s2","cwd":"/repo/b","updatedAt":200}"#.utf8))
  #expect(filterSessions([s1, s2], in: ws1, known: [ws1, ws2]).map(\.id) == ["s1"])
  #expect(filterSessions([s1, s2], in: ws2, known: [ws1, ws2]).map(\.id) == ["s2"])
}

@Test func workspaceSessionPagingExpandsInBatches() {
  let items = Array(1...13)

  let initial = WorkspaceSessionPaging.visibleSlice(of: items, expandedCount: nil)
  #expect(Array(initial.visible) == [1, 2, 3, 4, 5])
  #expect(initial.remaining == 8)

  let step1 = WorkspaceSessionPaging.nextExpandedCount(current: nil, total: items.count)
  #expect(step1 == 10)
  let after1 = WorkspaceSessionPaging.visibleSlice(of: items, expandedCount: step1)
  #expect(Array(after1.visible) == Array(1...10))
  #expect(after1.remaining == 3)

  let step2 = WorkspaceSessionPaging.nextExpandedCount(current: step1, total: items.count)
  #expect(step2 == 13)
  let after2 = WorkspaceSessionPaging.visibleSlice(of: items, expandedCount: step2)
  #expect(Array(after2.visible) == items)
  #expect(after2.remaining == 0)

  let bypassed = WorkspaceSessionPaging.visibleSlice(of: items, expandedCount: nil, bypass: true)
  #expect(Array(bypassed.visible) == items)
  #expect(bypassed.remaining == 0)

  let small = WorkspaceSessionPaging.visibleSlice(of: [1, 2, 3], expandedCount: nil)
  #expect(Array(small.visible) == [1, 2, 3])
  #expect(small.remaining == 0)
  let shrunk = WorkspaceSessionPaging.visibleSlice(of: [1, 2, 3, 4, 5, 6], expandedCount: 15)
  #expect(Array(shrunk.visible) == [1, 2, 3, 4, 5, 6])
  #expect(shrunk.remaining == 0)
}
