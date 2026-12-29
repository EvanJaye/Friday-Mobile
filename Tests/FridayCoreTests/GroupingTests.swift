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

@Test func prependingEarlierToolsPreservesProcessIdentity() throws {
  let user = try makeMessage(["id": "u", "role": "user", "text": "检查", "seq": 1])
  let tools = try [2, 3].map { seq in
    try makeMessage([
      "id": "t\(seq)", "role": "assistant", "seq": seq,
      "blocks": [["type": "tool-call", "callId": "c\(seq)", "name": "read", "state": "ok"]],
    ])
  }
  let answer = try makeMessage(["id": "a", "role": "assistant", "text": "完成", "seq": 4])
  let before = TranscriptGrouping.group([tools[1], answer])
  let after = TranscriptGrouping.group([user] + tools + [answer])
  #expect(before.map(\.id) == after.suffix(2).map(\.id))
  guard case .processGroup(let group) = after[1] else {
    Issue.record("Expected merged tool group")
    return
  }
  #expect(group.toolCount == 2)
  #expect(!group.defaultExpanded)
}

@Test func historyBatchStopsAtNewQuestionAndPreservesLiveTail() throws {
  let tool = try makeMessage(["id": "t", "role": "assistant", "blocks": [
    ["type": "tool-call", "callId": "c", "name": "read"]
  ]])
  let reply = try makeMessage(["id": "a", "role": "assistant", "text": "完成"])
  let user = try makeMessage(["id": "u", "role": "user", "text": "检查"])
  var history = History()
  history.prepend(MessagePage(lastSeq: nil, items: [tool, reply], oldestSeq: 300, hasMore: true))
  guard case .processGroup(let partial) = TranscriptGrouping.group(
    history.messages, hasEarlier: true)[0] else { Issue.record("Missing process group"); return }
  #expect(partial.headerText == "查看执行过程")
  #expect(partial.compactSummaryText == "查看执行过程")
  var batch = HistoryBatch(history)
  batch.append(MessagePage(lastSeq: nil, items: [tool], oldestSeq: 200, hasMore: true))
  #expect(batch.shouldContinue(elapsed: .seconds(1)))
  #expect(!batch.shouldContinue(elapsed: .seconds(3)))
  #expect(history.cursor == 300)
  batch.append(MessagePage(lastSeq: nil, items: [user], oldestSeq: 100, hasMore: true))
  #expect(!batch.shouldContinue(elapsed: .zero))
  history.refresh(MessagePage(lastSeq: nil, items: [try makeMessage(["id": "new", "role": "user"])],
                              oldestSeq: nil, hasMore: false))
  history.prepend(batch)
  #expect(history.messages.map(\.id) == ["u", "t", "a", "new"])
  #expect(history.cursor == 100)
  guard case .processGroup(let full) = TranscriptGrouping.group(
    history.messages, hasEarlier: true)[1] else { Issue.record("Missing full group"); return }
  #expect(full.id == partial.id)
  #expect(full.headerText.contains("调用 1 次工具"))
}

@Test func historyBatchLimitsEmptyPagesAndStopsOnStalledCursor() {
  var history = History()
  history.prepend(MessagePage(lastSeq: nil, items: [], oldestSeq: 600, hasMore: true))
  var batch = HistoryBatch(history)
  for index in 1...5 {
    batch.append(MessagePage(lastSeq: nil, items: [], oldestSeq: 600 - index, hasMore: true))
    #expect(batch.shouldContinue(elapsed: .zero) == (index < 5))
  }
  var stalled = HistoryBatch(history)
  stalled.append(MessagePage(lastSeq: nil, items: [], oldestSeq: 600, hasMore: true))
  #expect(!stalled.shouldContinue(elapsed: .zero))
}

@Test func longToolTurnPublishesOnlyTheCompletedCount() throws {
  let tools = try (1...36).map { i in
    try makeMessage([
      "id": "t\(i)", "seq": i, "role": "assistant",
      "blocks": [["type": "tool-call", "callId": "c\(i)", "name": "read"]],
    ])
  }
  let reply = try makeMessage(["id": "a", "role": "assistant", "text": "完成", "seq": 37])
  let question = try makeMessage(["id": "u", "role": "user", "text": "检查"])
  var history = History()
  history.prepend(MessagePage(
    lastSeq: nil, items: Array(tools.suffix(10)) + [reply], oldestSeq: 27, hasMore: true))
  var batch = HistoryBatch(history)
  for range in [17..<26, 8..<17, 0..<8] {
    batch.append(MessagePage(
      lastSeq: nil, items: Array(tools[range]), oldestSeq: range.lowerBound + 1, hasMore: true))
    #expect(batch.shouldContinue(elapsed: .seconds(1)))
    #expect(history.messages.count == 11)
  }
  batch.append(MessagePage(lastSeq: nil, items: [question], oldestSeq: 0, hasMore: false))
  #expect(!batch.shouldContinue(elapsed: .seconds(1)))
  history.prepend(batch)
  let entries = TranscriptGrouping.group(history.messages)
  #expect(entries.count == 3)
  guard case .processGroup(let group) = entries[1] else {
    Issue.record("Expected one merged process group")
    return
  }
  #expect(group.headerText == "调用 36 次工具")
  #expect(history.cursor == nil)
}

@Test func longConsecutiveThinkingAndToolsFoldDuringLiveTurn() throws {
  let messages = [
    try makeMessage([
      "id": "u1",
      "role": "user",
      "text": "查看 antigravity 状态",
      "seq": 1,
      "turnProcess": [
        "count": 4,
        "steps": [
          ["kind": "think", "seq": 11, "index": 0, "summary": "Check server log"],
          ["kind": "think", "seq": 13, "index": 0, "summary": "Inspect gemini dir"],
          ["kind": "think", "seq": 15, "index": 0, "summary": "Inspect conv dirs"],
          ["kind": "think", "seq": 17, "index": 0, "summary": "List brain dir"],
        ],
      ],
    ]),
    try makeMessage(["id": "n1", "role": "assistant", "seq": 2, "text": "我先看下运行状态。"]),
    try makeMessage([
      "id": "t1", "role": "assistant", "seq": 3,
      "blocks": [["type": "tool-call", "callId": "c1", "name": "skill", "state": "error"]],
    ]),
    try makeMessage(["id": "n2", "role": "assistant", "seq": 4, "text": "桌面已锁定，改用进程方式查看。"]),
    try makeMessage([
      "id": "t2", "role": "assistant", "seq": 5,
      "blocks": [
        ["type": "tool-call", "callId": "c2", "name": "bash", "state": "ok"],
        ["type": "tool-call", "callId": "c3", "name": "bash", "state": "ok"],
      ],
    ]),
    try makeMessage([
      "id": "t3", "role": "assistant", "seq": 12,
      "blocks": [["type": "tool-call", "callId": "c4", "name": "bash", "state": "ok"]],
    ]),
    try makeMessage([
      "id": "t4", "role": "assistant", "seq": 14,
      "blocks": [["type": "tool-call", "callId": "c5", "name": "bash", "state": "ok"]],
    ]),
    try makeMessage([
      "id": "t5", "role": "assistant", "seq": 16,
      "blocks": [["type": "tool-call", "callId": "c6", "name": "bash", "state": "error"]],
    ]),
    try makeMessage([
      "id": "t6", "role": "assistant", "seq": 18,
      "blocks": [["type": "tool-call", "callId": "c7", "name": "bash", "state": "running"]],
    ]),
  ]

  let liveEntries = TranscriptGrouping.group(messages, isLiveRunning: true)
  guard case .processGroup(let group) = liveEntries[1] else {
    Issue.record("Expected process group")
    return
  }
  #expect(group.isLive == true)
  #expect(group.defaultExpanded == true)
  #expect(group.hasTrailingActiveFold == true)

  let display = group.displayItems()
  // note1, tools([c1]), note2, foldedActivity(tools2 + 4x(think + tool))
  #expect(display.count == 4)
  guard case .entry(.note(_, let firstNote, _)) = display[0],
    case .entry(.tools) = display[1],
    case .entry(.note(_, let secondNote, _)) = display[2],
    case .foldedActivity(let fold) = display[3]
  else {
    Issue.record("Expected two notes preserved and trailing run folded")
    return
  }
  #expect(firstNote.contains("运行状态"))
  #expect(secondNote.contains("桌面已锁定"))
  #expect(fold.isActive == true)
  #expect(fold.titleText == "正在思考中…")
  #expect(fold.thinkCount == 4)
  #expect(fold.toolCount == 6)
  #expect(fold.hasError == true)
  #expect(fold.entries.count == 9)

  // Finished turn marks the fold inactive so UI stops showing a spinner.
  let finished = messages + [
    try makeMessage(["id": "final", "role": "assistant", "seq": 30, "text": "查完了。"])
  ]
  guard case .processGroup(let doneGroup) = TranscriptGrouping.group(finished, isLiveRunning: false)[1]
  else {
    Issue.record("Expected finished process group")
    return
  }
  #expect(doneGroup.isLive == false)
  #expect(doneGroup.hasTrailingActiveFold == false)
  if case .foldedActivity(let doneFold) = doneGroup.displayItems().last {
    #expect(doneFold.isActive == false)
    #expect(doneFold.titleText == "已思考并执行")
  } else {
    Issue.record("Expected inactive folded activity in finished group")
  }
}

@Test func shortActivityRunBelowThresholdStaysExpanded() throws {
  let messages = [
    try makeMessage([
      "id": "u1", "role": "user", "text": "查一下", "seq": 1,
      "turnProcess": [
        "count": 2,
        "steps": [
          ["kind": "think", "seq": 2, "index": 0, "summary": "分析"],
          ["kind": "think", "seq": 4, "index": 0, "summary": "核实"],
        ],
      ],
    ]),
    try makeMessage([
      "id": "t1", "role": "assistant", "seq": 3,
      "blocks": [["type": "tool-call", "callId": "c1", "name": "read", "state": "ok"]],
    ]),
  ]
  guard case .processGroup(let group) = TranscriptGrouping.group(messages, isLiveRunning: true)[1]
  else {
    Issue.record("Expected process group")
    return
  }
  // 3 entries (think, tool, think) < default threshold (4)
  #expect(group.entries.count == 3)
  #expect(group.hasTrailingActiveFold == false)
  let display = group.displayItems()
  #expect(display.count == 3)
  #expect(display.allSatisfy { if case .entry = $0 { return true } else { return false } })
}
