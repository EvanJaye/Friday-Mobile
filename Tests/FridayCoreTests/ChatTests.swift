import Foundation
import Testing

@testable import FridayCore

@Test func approvalIdentity() throws {
  let data = Data(
    #"{"type":"approval/requested","sessionId":"a","rpcId":"r","approvalId":"x","command":"pwd"}"#
      .utf8)
  #expect(try ChatEvent(data: data, sessionID: "b") == .other)
  guard case .approval(let card) = try ChatEvent(data: data, sessionID: "a") else {
    Issue.record("Missing card")
    return
  }
  #expect(card.rpcId == "r" && card.approvalId == "x" && card.command == "pwd")
  let stale = Data(#"{"type":"approval/asked","sessionId":"a","approvalId":"x"}"#.utf8)
  #expect(try ChatEvent(data: stale, sessionID: "a") == .other)
  let resolved = Data(#"{"type":"approval/resolved","sessionId":"a","approvalId":"x"}"#.utf8)
  #expect(try ChatEvent(data: resolved, sessionID: "a") == .resolved("x", outcome: nil, reason: nil))
  let rejected = Data(
    #"{"type":"approval/resolved","sessionId":"a","approvalId":"x","outcome":"rejected","reason":"已取消"}"#
      .utf8)
  #expect(
    try ChatEvent(data: rejected, sessionID: "a")
      == .resolved("x", outcome: "rejected", reason: "已取消"))
  let decided = Data(
    #"{"type":"approval/decided","sessionId":"a","data":{"id":"y","outcome":"allowed-once"}}"#
      .utf8)
  #expect(
    try ChatEvent(data: decided, sessionID: "a")
      == .resolved("y", outcome: "allowed-once", reason: nil))
}

#if os(macOS)
  private actor Probe {
    var sent = false, stopped = false
    var chunks = 0
    func accept(_ data: Data, client: MobileClient, id: String, stop: Bool) async throws -> Bool {
      if !sent {
        sent = true
        try await client.send(
          stop
            ? "不调用工具。依次列出 1 到 200 的平方，每行一个。"
            : "不使用工具。请用 Markdown 标题 Friday 测试开头，再给出一个 Swift 围栏代码块，内容为 print(\"P3_OK\")，最后用三句话描述春天。",
          to: id)
      }
      switch try ChatEvent(data: data, sessionID: id) {
      case .delta: chunks += 1
      case .start where stop && !stopped:
        try await client.stop(id)
        stopped = true
      case .finished:
        print("Received", chunks, "text deltas; stop accepted:", stopped)
        if stop { #expect(stopped) } else { #expect(chunks > 0) }
        return false
      default: break
      }
      return true
    }
  }

  func exerciseChat(_ client: MobileClient, path: String) async throws {
    let spaces = try await client.workspaces()
    let space = try #require(spaces.first { $0.path == path })
    let chat = try await client.create(in: space)
    for stop in [false, true] {
      let probe = Probe()
      let page = try await client.messages(chat)
      try await client.stream(sessionID: chat.id, lastSeq: page.lastSeq) { data in
        try await probe.accept(data, client: client, id: chat.id, stop: stop)
      }
      if !stop {
        let after = try await client.messages(chat)
        #expect(after.items.contains { $0.role == "assistant" && $0.content.contains("P3_OK") })
      }
    }
  }
#endif
