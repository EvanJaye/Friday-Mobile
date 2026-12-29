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
      .heading(1, "标题"), .quote(" 引用"), .line("• **列表**"), .code("swift", code),
    ])
  #expect(Syntax.tokens(code).map(\.1) == [.keyword, .string, .comment, .keyword, .number])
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
