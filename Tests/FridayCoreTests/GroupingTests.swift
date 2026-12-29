import Foundation
import Testing

@testable import FridayCore

private func makeMessage(_ dict: [String: Any]) throws -> ChatMessage {
  try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: dict))
}

private func makeConversation(_ dict: [String: Any]) throws -> Conversation {
  try JSONDecoder().decode(Conversation.self, from: JSONSerialization.data(withJSONObject: dict))
}

@Test func partitionSubagentsAndMain() throws {
  let items = [
    try makeConversation(["sessionId": "p1", "title": "主会话"]),
    try makeConversation([
      "sessionId": "c1", "origin": "subagent", "parentSessionId": "p1", "title": "子任务",
    ]),
    try makeConversation([
      "sessionId": "o1", "origin": "subagent", "parentSessionId": "missing",
      "title": "default-workspace",
    ]),
  ]
  let grouped = partitionConversations(items)
  #expect(grouped.main.map(\.id) == ["p1"])
  #expect(grouped.childrenByParent["p1"]?.map(\.id) == ["c1"])
  #expect(grouped.orphanSubagents.map(\.id) == ["o1"])
}

@Test func consecutiveWritesCollapseInsideProcessGroup() throws {
  var messages: [ChatMessage] = [
    try makeMessage(["id": "u1", "role": "user", "text": "生成 15 页 PPT", "seq": 1])
  ]
  for i in 1...12 {
    messages.append(
      try makeMessage([
        "id": "w\(i)",
        "role": "assistant",
        "seq": i + 1,
        "blocks": [
          ["type": "tool-call", "callId": "call\(i)", "name": "write", "state": "ok"]
        ],
      ]))
  }
  messages.append(
    try makeMessage([
      "id": "a1", "role": "assistant", "text": "全部完成", "seq": 20,
    ]))

  let entries = TranscriptGrouping.group(messages)
  #expect(entries.count == 3)
  guard case .user = entries[0],
    case .processGroup(let group) = entries[1],
    case .assistant(let finalReply) = entries[2]
  else {
    Issue.record("Unexpected entry sequence")
    return
  }
  #expect(finalReply.id == "a1")
  #expect(group.defaultExpanded == false)
  #expect(group.toolCount == 12)
  #expect(group.summaryText == "调用 12 次工具")
  #expect(group.entries.count == 1)
  if case .tools(_, let calls) = group.entries[0] {
    #expect(calls.count == 12)
    #expect(calls.allSatisfy { $0.name == "write" })
  } else {
    Issue.record("Expected single merged tools entry")
  }
}

@Test func interleavesThinkingAndIntermediateNotes() throws {
  let messages = [
    try makeMessage([
      "id": "u1",
      "role": "user",
      "text": "学习参考 PPT",
      "seq": 10,
      "turnProcess": [
        "count": 2,
        "steps": [
          ["kind": "think", "seq": 11, "index": 0, "summary": "分析配色与结构"],
          ["kind": "think", "seq": 15, "index": 0, "summary": "需要复制到工作区"],
        ],
      ],
    ]),
    try makeMessage([
      "id": "m1", "role": "assistant", "seq": 12,
      "blocks": [["type": "tool-call", "callId": "c1", "name": "univer_new", "state": "ok"]],
    ]),
    try makeMessage([
      "id": "m2", "role": "assistant", "seq": 13,
      "blocks": [["type": "tool-call", "callId": "c2", "name": "univer_import", "state": "error"]],
    ]),
    try makeMessage([
      "id": "m3", "role": "assistant", "seq": 14, "text": "导入失败，准备复制到工作区。",
    ]),
    try makeMessage([
      "id": "m4", "role": "assistant", "seq": 16,
      "blocks": [["type": "tool-call", "callId": "c3", "name": "bash", "state": "ok"]],
    ]),
    try makeMessage([
      "id": "final", "role": "assistant", "seq": 20, "text": "最终交付完成。",
    ]),
  ]

  let entries = TranscriptGrouping.group(messages)
  guard entries.count == 3,
    case .processGroup(let group) = entries[1]
  else {
    Issue.record("Expected user + processGroup + assistant")
    return
  }
  #expect(group.thinkCount == 2)
  #expect(group.toolCount == 3)
  #expect(group.outputCount == 1)
  #expect(group.hasError == true)
  #expect(group.defaultExpanded == false)
  #expect(group.summaryText == "执行 2 次思考，调用 3 次工具，输出 1 段文字")
  #expect(group.entries.count == 5)
  // Order: think(11), tools([c1,c2]), note(14), think(15), tools([c3])
  guard case .thinking = group.entries[0],
    case .tools(_, let firstBatch) = group.entries[1],
    case .note = group.entries[2],
    case .thinking = group.entries[3],
    case .tools(_, let secondBatch) = group.entries[4]
  else {
    Issue.record("Unexpected interleaved order")
    return
  }
  #expect(firstBatch.count == 2)
  #expect(secondBatch.count == 1)
}

@Test func openRunningAndAbortedTurnsStayExpanded() throws {
  let messages = [
    try makeMessage(["id": "u1", "role": "user", "text": "执行任务", "seq": 1]),
    try makeMessage([
      "id": "m1", "role": "assistant", "seq": 2,
      "blocks": [["type": "tool-call", "callId": "c1", "name": "bash", "state": "running"]],
    ]),
  ]
  let liveEntries = TranscriptGrouping.group(messages, isLiveRunning: true)
  if case .processGroup(let group) = liveEntries[1] {
    #expect(group.defaultExpanded == true)
  } else {
    Issue.record("Expected process group")
  }

  let abortedMessages = messages + [
    try makeMessage(["id": "ab1", "kind": "turn-aborted", "seq": 3])
  ]
  let abortedEntries = TranscriptGrouping.group(abortedMessages, isLiveRunning: false)
  #expect(abortedEntries.count == 3)
  if case .processGroup(let group) = abortedEntries[1] {
    #expect(group.defaultExpanded == true)
  } else {
    Issue.record("Expected process group")
  }
  if case .standalone(let row) = abortedEntries[2] {
    #expect(row.kind == "turn-aborted")
  } else {
    Issue.record("Expected standalone turn-aborted")
  }
}

@Test func singleToolSummaryIncludesToolName() throws {
  let messages = [
    try makeMessage(["id": "u1", "role": "user", "text": "测试审批", "seq": 1]),
    try makeMessage([
      "id": "m1", "role": "assistant", "seq": 2,
      "blocks": [
        ["type": "tool-call", "callId": "c1", "name": "friday_approval_probe", "state": "ok"]
      ],
    ]),
    try makeMessage(["id": "a1", "role": "assistant", "seq": 3, "text": "P3_EXECUTED"]),
  ]
  let entries = TranscriptGrouping.group(messages)
  if case .processGroup(let group) = entries[1] {
    #expect(group.summaryText == "调用 1 次工具 · friday_approval_probe")
    #expect(group.singleToolState == "ok")
  } else {
    Issue.record("Expected process group")
  }
}

@Test func compactionRecordFoldsWithoutNonTextPlaceholder() throws {
  let messages = [
    try makeMessage(["id": "u1", "role": "user", "text": "继续", "seq": 1]),
    try makeMessage(["id": "c1", "kind": "compaction", "state": "done", "seq": 2]),
    try makeMessage(["id": "a1", "role": "assistant", "text": "收到，继续。", "seq": 3]),
  ]
  let entries = TranscriptGrouping.group(messages)
  if case .processGroup(let group) = entries[1] {
    #expect(group.recordCount == 1)
    #expect(group.defaultExpanded == false)
  } else {
    Issue.record("Expected compaction folded into process group")
  }
}

@Test func durationHeaderAndGptStyleToolSummaries() throws {
  #expect(formatDurationChinese(263) == "4 分钟 23 秒")
  #expect(formatDurationChinese(42) == "42 秒")
  #expect(formatDurationChinese(3720) == "1 小时 2 分钟")

  let messages = [
    try makeMessage(["id": "u1", "role": "user", "text": "对比架构", "seq": 1, "time": 1_000_000]),
    try makeMessage([
      "id": "m1", "role": "assistant", "seq": 2, "time": 1_010_000,
      "blocks": [
        ["type": "tool-call", "callId": "c1", "name": "bash", "state": "ok"],
        ["type": "tool-call", "callId": "c2", "name": "bash", "state": "ok"],
        ["type": "tool-call", "callId": "c3", "name": "bash", "state": "ok"],
      ],
    ]),
    try makeMessage([
      "id": "a1", "role": "assistant", "seq": 3, "text": "对比完成。", "time": 1_263_000,
    ]),
  ]
  let entries = TranscriptGrouping.group(messages)
  guard case .processGroup(let group) = entries[1],
    case .tools(_, let calls) = group.entries[0]
  else {
    Issue.record("Expected process group with tools")
    return
  }
  #expect(group.durationSeconds == 263)
  #expect(group.headerText == "用时 4 分钟 23 秒")
  #expect(ToolRunSummary.describe(calls) == "已运行 3 条命令")
}

@Test func mixedToolRunCombinesCategories() throws {
  let messages = [
    try makeMessage(["id": "u1", "role": "user", "text": "查代码", "seq": 1]),
    try makeMessage([
      "id": "m1", "role": "assistant", "seq": 2,
      "blocks": [
        ["type": "tool-call", "callId": "c1", "name": "read", "state": "ok"],
        ["type": "tool-call", "callId": "c2", "name": "grep", "state": "ok"],
        ["type": "tool-call", "callId": "c3", "name": "grep", "state": "ok"],
      ],
    ]),
    try makeMessage(["id": "a1", "role": "assistant", "seq": 3, "text": "已查完。"]),
  ]
  let entries = TranscriptGrouping.group(messages)
  guard case .processGroup(let group) = entries[1],
    case .tools(_, let calls) = group.entries[0]
  else {
    Issue.record("Expected mixed tools")
    return
  }
  #expect(ToolRunSummary.describe(calls) == "已浏览 1 个文件，执行了 2 次搜索")
}
