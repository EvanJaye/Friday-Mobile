import Foundation

public enum TranscriptEntry: Identifiable, Sendable {
  case user(ChatMessage)
  case processGroup(ProcessGroup)
  case assistant(ChatMessage)
  case standalone(ChatMessage)

  public var id: String {
    switch self {
    case .user(let msg): return msg.id
    case .processGroup(let group): return group.id
    case .assistant(let msg): return msg.id
    case .standalone(let msg): return msg.id
    }
  }

  public var isUser: Bool {
    if case .user = self { return true }
    return false
  }
}

public enum ProcessEntry: Identifiable, Sendable {
  case thinking(id: String, steps: [TurnProcess.Step])
  case tools(id: String, calls: [ToolInvocation])
  case note(id: String, text: String, time: Double?)
  case record(id: String, message: ChatMessage)

  public var id: String {
    switch self {
    case .thinking(let id, _): return id
    case .tools(let id, _): return id
    case .note(let id, _, _): return id
    case .record(let id, _): return id
    }
  }
}

public enum ToolCategory: Sendable, Hashable {
  case command
  case read
  case write
  case search
  case media
  case other

  public static func classify(name: String) -> ToolCategory {
    let lower = name.lowercased()
    if lower == "bash" || lower == "shell" || lower == "exec" || lower == "run_command"
      || lower == "terminal" || lower.contains("command") || lower.hasPrefix("sh")
    {
      return .command
    }
    if lower.contains("read_image") || lower.contains("screenshot") || lower.contains("image")
      || lower.contains("vision")
    {
      return .media
    }
    if lower.contains("grep") || lower.contains("glob") || lower.contains("search")
      || lower.contains("find") || lower.contains("list") || lower.contains("rg")
    {
      return .search
    }
    if lower == "write" || lower == "edit" || lower == "patch" || lower == "create"
      || lower == "update" || lower.contains("write") || lower.contains("edit")
      || lower.contains("replace") || lower.contains("delete") || lower.contains("apply")
    {
      return .write
    }
    if lower == "read" || lower == "cat" || lower == "view" || lower == "open"
      || lower.contains("read") || lower.contains("view") || lower.contains("fetch")
      || lower.contains("inspect")
    {
      return .read
    }
    return .other
  }

  public var symbolName: String {
    switch self {
    case .command: "terminal"
    case .read: "book"
    case .write: "square.and.pencil"
    case .search: "magnifyingglass"
    case .media: "photo"
    case .other: "wrench"
    }
  }
}

public struct ToolInvocation: Identifiable, Sendable, Equatable {
  public let id: String
  public let block: ChatMessage.Block
  public let seq: Int?
  public let resultSeq: Int?
  public let summary: String?
  public let time: Double?

  public var name: String { block.name ?? "工具" }
  public var state: String? { block.state }
  public var category: ToolCategory { ToolCategory.classify(name: name) }

  /// Concise GPT-style single-line label for expanded tool rows.
  public var rowLabel: String {
    let detail = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanDetail = (detail?.isEmpty == false && detail != name) ? detail! : nil
    switch category {
    case .command:
      return cleanDetail.map { "已运行 \($0)" } ?? "已运行 \(name)"
    case .read:
      return cleanDetail.map { "已读取 \($0)" } ?? "已读取 \(name)"
    case .write:
      return cleanDetail.map { "已写入 \($0)" } ?? "已写入 \(name)"
    case .search:
      return cleanDetail.map { "已搜索 \($0)" } ?? "已搜索 \(name)"
    case .media:
      return cleanDetail.map { "已查看 \($0)" } ?? "已查看 \(name)"
    case .other:
      return cleanDetail.map { "\(name) · \($0)" } ?? name
    }
  }
}

public enum ToolRunSummary {
  /// Builds a concise borderless summary line matching GPT-style inline activity rows.
  public static func describe(_ calls: [ToolInvocation]) -> String {
    guard !calls.isEmpty else { return "已调用工具" }
    if calls.count == 1, let single = calls.first {
      return single.rowLabel
    }
    var counts: [ToolCategory: Int] = [:]
    var order: [ToolCategory] = []
    for call in calls {
      if counts[call.category] == nil { order.append(call.category) }
      counts[call.category, default: 0] += 1
    }
    let uniqueNames = Set(calls.map(\.name))
    if order.count == 1, let only = order.first {
      let n = counts[only] ?? calls.count
      switch only {
      case .command: return "已运行 \(n) 条命令"
      case .read: return "已读取 \(n) 个文件"
      case .write: return "已写入 \(n) 个文件"
      case .search: return "已执行 \(n) 次搜索"
      case .media: return "已查看 \(n) 张图片"
      case .other:
        if uniqueNames.count == 1, let tool = uniqueNames.first {
          return "已调用 \(tool) ×\(n)"
        }
        return "已调用 \(n) 次工具 · \(calls.first?.name ?? "工具") 等"
      }
    }
    let phrases: [String] = order.prefix(3).compactMap { cat in
      guard let n = counts[cat] else { return nil }
      switch cat {
      case .read: return "已浏览 \(n) 个文件"
      case .search: return "执行了 \(n) 次搜索"
      case .command: return "运行了 \(n) 条命令"
      case .write: return "写入了 \(n) 个文件"
      case .media: return "查看了 \(n) 张图片"
      case .other: return "调用了 \(n) 次工具"
      }
    }
    return phrases.joined(separator: "，")
  }
}

public func formatDurationChinese(_ seconds: Int) -> String {
  let clamped = max(0, seconds)
  let hours = clamped / 3600
  let minutes = (clamped % 3600) / 60
  let secs = clamped % 60
  if hours > 0 {
    return minutes > 0 ? "\(hours) 小时 \(minutes) 分钟" : "\(hours) 小时"
  }
  if minutes > 0 {
    return secs > 0 ? "\(minutes) 分钟 \(secs) 秒" : "\(minutes) 分钟"
  }
  return "\(secs) 秒"
}

public enum ProcessDisplayItem: Identifiable, Sendable {
  case entry(ProcessEntry)
  case foldedActivity(ActivityFold)

  public var id: String {
    switch self {
    case .entry(let entry): return entry.id
    case .foldedActivity(let fold): return fold.id
    }
  }
}

public struct ActivityFold: Identifiable, Sendable {
  public let id: String
  public let entries: [ProcessEntry]
  public let thinkCount: Int
  public let toolCount: Int
  public let hasError: Bool
  public let isActive: Bool
  public let latestPreview: String?

  public var stepCount: Int { thinkCount + toolCount }

  /// Primary label shown on the collapsed header row.
  public var titleText: String {
    isActive ? "正在思考中…" : "已思考并执行"
  }

  /// Compact breakdown shown alongside the title on the collapsed header row.
  public var summaryText: String {
    var parts: [String] = []
    if thinkCount > 0 { parts.append("思考 \(thinkCount) 次") }
    if toolCount > 0 { parts.append("执行 \(toolCount) 次操作") }
    return parts.isEmpty ? "\(entries.count) 步" : parts.joined(separator: "，")
  }
}

public struct ProcessGroup: Identifiable, Sendable {
  /// Default threshold for consecutive thinking/tool entries without text output
  /// before folding them into a compact thinking-style row.
  public static let defaultActivityFoldThreshold = 4

  public let id: String
  public let entries: [ProcessEntry]
  public let thinkCount: Int
  public let toolCount: Int
  public let outputCount: Int
  public let recordCount: Int
  public let hasError: Bool
  public let singleToolName: String?
  public let singleToolState: String?
  public let durationSeconds: Int?
  public let time: Double?
  public let defaultExpanded: Bool
  public let isPartial: Bool
  public let isLive: Bool

  public init(
    id: String,
    entries: [ProcessEntry],
    thinkCount: Int,
    toolCount: Int,
    outputCount: Int,
    recordCount: Int,
    hasError: Bool,
    singleToolName: String?,
    singleToolState: String?,
    durationSeconds: Int?,
    time: Double?,
    defaultExpanded: Bool,
    isPartial: Bool,
    isLive: Bool = false
  ) {
    self.id = id
    self.entries = entries
    self.thinkCount = thinkCount
    self.toolCount = toolCount
    self.outputCount = outputCount
    self.recordCount = recordCount
    self.hasError = hasError
    self.singleToolName = singleToolName
    self.singleToolState = singleToolState
    self.durationSeconds = durationSeconds
    self.time = time
    self.defaultExpanded = defaultExpanded
    self.isPartial = isPartial
    self.isLive = isLive
  }

  /// Groups contiguous thinking/tool runs (uninterrupted by text notes or records)
  /// into a compact `ActivityFold` once the run reaches `threshold` entries.
  public func displayItems(threshold: Int = ProcessGroup.defaultActivityFoldThreshold)
    -> [ProcessDisplayItem]
  {
    let effectiveThreshold = max(2, threshold)
    var items: [ProcessDisplayItem] = []
    var buffer: [ProcessEntry] = []

    func flushBuffer(isTrailing: Bool) {
      guard !buffer.isEmpty else { return }
      if buffer.count >= effectiveThreshold {
        var thinks = 0
        var tools = 0
        var error = false
        var latest: String?
        for entry in buffer {
          switch entry {
          case .thinking(_, let steps):
            thinks += steps.count
            if let s = steps.last?.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty
            {
              latest = s
            }
          case .tools(_, let calls):
            tools += calls.count
            if calls.contains(where: { $0.state == "error" }) { error = true }
            if let last = calls.last {
              latest = last.rowLabel
            }
          case .note, .record:
            break
          }
        }
        let foldID = "\(id):fold:\(buffer.first?.id ?? "\(items.count)")"
        items.append(
          .foldedActivity(
            ActivityFold(
              id: foldID,
              entries: buffer,
              thinkCount: thinks,
              toolCount: tools,
              hasError: error,
              isActive: isLive && isTrailing,
              latestPreview: latest)))
      } else {
        items.append(contentsOf: buffer.map(ProcessDisplayItem.entry))
      }
      buffer = []
    }

    for entry in entries {
      switch entry {
      case .thinking, .tools:
        buffer.append(entry)
      case .note, .record:
        flushBuffer(isTrailing: false)
        items.append(.entry(entry))
      }
    }
    flushBuffer(isTrailing: true)
    return items
  }

  /// True when the group ends with an actively running folded thinking/execution row.
  public var hasTrailingActiveFold: Bool {
    guard isLive, defaultExpanded,
      case .foldedActivity(let fold) = displayItems().last
    else { return false }
    return fold.isActive
  }

  /// Turn-level GPT-style duration label when timestamps span at least 1 second.
  public var durationLabel: String? {
    guard let durationSeconds, durationSeconds >= 1 else { return nil }
    return "用时 \(formatDurationChinese(durationSeconds))"
  }

  /// Primary outer header label: duration first when known, otherwise concise summary.
  public var headerText: String {
    if isPartial { return "查看执行过程" }
    if let durationLabel { return durationLabel }
    return summaryText
  }

  /// Claude-Style summary line matching dsh-claude-style chat-fold.copy.json wording.
  public var summaryText: String {
    if toolCount == 1, thinkCount == 0, outputCount == 0, recordCount == 0, let singleToolName {
      return "调用 1 次工具 · \(singleToolName)"
    }
    var parts: [String] = []
    if thinkCount > 0 { parts.append("执行 \(thinkCount) 次思考") }
    if toolCount > 0 { parts.append("调用 \(toolCount) 次工具") }
    if outputCount > 0 { parts.append("输出 \(outputCount) 段文字") }
    if recordCount > 0 { parts.append("记录 \(recordCount) 条") }
    return parts.isEmpty ? "执行过程" : parts.joined(separator: "，")
  }

  public var compactSummaryText: String {
    if isPartial { return "查看执行过程" }
    var parts: [String] = []
    if thinkCount > 0 { parts.append("思考×\(thinkCount)") }
    if toolCount > 0 { parts.append("工具×\(toolCount)") }
    if outputCount > 0 { parts.append("输出×\(outputCount)") }
    if recordCount > 0 { parts.append("记录×\(recordCount)") }
    return parts.isEmpty ? "执行过程" : parts.joined(separator: " · ")
  }
}

public enum TranscriptGrouping {
  public static func group(_ messages: [ChatMessage], isLiveRunning: Bool = false, hasEarlier: Bool = false)
    -> [TranscriptEntry]
  {
    var result: [TranscriptEntry] = []
    var currentTurnItems: [ChatMessage] = []
    var currentOpener: ChatMessage?

    func flushTurn(hasSubsequentUser: Bool) {
      guard !currentTurnItems.isEmpty || currentOpener?.turnProcess != nil else { return }
      let turnEntries = buildTurn(
        items: currentTurnItems,
        opener: currentOpener,
        isLatestOpenTurn: !hasSubsequentUser && isLiveRunning,
        isPartial: hasEarlier && currentOpener == nil)
      result.append(contentsOf: turnEntries)
      currentTurnItems = []
      currentOpener = nil
    }

    for msg in messages {
      if msg.role == "user" {
        flushTurn(hasSubsequentUser: true)
        result.append(.user(msg))
        currentOpener = msg
      } else {
        currentTurnItems.append(msg)
      }
    }
    flushTurn(hasSubsequentUser: false)
    return result
  }

  private static func isStandaloneKind(_ kind: String?) -> Bool {
    guard let kind else { return false }
    return kind == "turn-aborted" || kind == "turn-error" || kind == "max-tokens"
  }

  private static func isProcessRecord(_ msg: ChatMessage) -> Bool {
    guard let kind = msg.kind else { return false }
    return kind == "compaction" || kind == "retry" || kind == "command"
  }

  private static func buildTurn(
    items: [ChatMessage], opener: ChatMessage?, isLatestOpenTurn: Bool, isPartial: Bool
  ) -> [TranscriptEntry] {
    var trailingStandalone: [ChatMessage] = []
    var body = items
    while let last = body.last, isStandaloneKind(last.kind) {
      trailingStandalone.insert(body.removeLast(), at: 0)
    }

    // Final assistant reply: last assistant message with text and no tool calls (when not live-only).
    let finalAssistantIndex = body.lastIndex { msg in
      msg.role == "assistant"
        && msg.kind == nil
        && !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && msg.toolCalls.isEmpty
    }

    // Gather think steps and tool summary metadata from opener.turnProcess (if present).
    let processSteps = opener?.turnProcess?.steps ?? []
    let thinkSteps = processSteps.filter { $0.kind == "think" }
    let toolMetaByCallID: [String: TurnProcess.Step] = Dictionary(
      processSteps.compactMap { step -> (String, TurnProcess.Step)? in
        guard step.kind == "tool", let id = step.callId, !id.isEmpty else { return nil }
        return (id, step)
      },
      uniquingKeysWith: { first, _ in first })

    let processMessages: [ChatMessage]
    let finalAnswer: ChatMessage?
    if let idx = finalAssistantIndex, idx == body.count - 1 {
      processMessages = Array(body.prefix(idx))
      finalAnswer = body[idx]
    } else if let idx = finalAssistantIndex,
      body[(idx + 1)...].allSatisfy({ isProcessRecord($0) || isStandaloneKind($0.kind) })
    {
      processMessages = Array(body.prefix(idx))
      finalAnswer = body[idx]
      trailingStandalone.insert(contentsOf: body[(idx + 1)...], at: 0)
    } else {
      processMessages = body
      finalAnswer = nil
    }

    // Build chronological raw process events so think steps interleave at their seq position.
    enum RawItem {
      case think(seq: Int, step: TurnProcess.Step)
      case tool(seq: Int, invocation: ToolInvocation)
      case note(seq: Int, id: String, text: String, time: Double?)
      case record(seq: Int, msg: ChatMessage)

      var seq: Int {
        switch self {
        case .think(let seq, _): return seq
        case .tool(let seq, _): return seq
        case .note(let seq, _, _, _): return seq
        case .record(let seq, _): return seq
        }
      }
    }

    var rawItems: [RawItem] = []
    var toolCounter = 0
    for msg in processMessages {
      let msgSeq = msg.seq ?? Int.max / 2
      if msg.role == "assistant" {
        let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          rawItems.append(.note(seq: msgSeq, id: msg.id + ":text", text: msg.content, time: msg.time))
        }
        for (i, call) in msg.toolCalls.enumerated() {
          toolCounter += 1
          let meta = call.callId.flatMap { toolMetaByCallID[$0] }
          let inv = ToolInvocation(
            id: call.callId ?? "\(msg.id):tool:\(i)",
            block: call,
            seq: meta?.seq ?? msg.seq,
            resultSeq: meta?.resultSeq,
            summary: meta?.summary,
            time: msg.time)
          rawItems.append(.tool(seq: msgSeq, invocation: inv))
        }
        if trimmed.isEmpty && msg.toolCalls.isEmpty {
          rawItems.append(.record(seq: msgSeq, msg: msg))
        }
      } else if isProcessRecord(msg) {
        rawItems.append(.record(seq: msgSeq, msg: msg))
      } else {
        rawItems.append(.record(seq: msgSeq, msg: msg))
      }
    }

    for step in thinkSteps {
      let s = step.seq ?? (opener?.seq ?? 0)
      rawItems.append(.think(seq: s, step: step))
    }

    // Stable sort by seq keeps original order for items sharing the same seq.
    let sortedRaw = rawItems.enumerated().sorted { lhs, rhs in
      if lhs.element.seq != rhs.element.seq { return lhs.element.seq < rhs.element.seq }
      return lhs.offset < rhs.offset
    }.map(\.element)

    var entries: [ProcessEntry] = []
    var pendingTools: [ToolInvocation] = []
    var pendingThinks: [TurnProcess.Step] = []
    var thinkCount = 0
    var outputCount = 0
    var recordCount = 0
    var hasError = false
    var firstSingleTool: ToolInvocation?
    // Prepending a page can reveal the opener, but the end of the turn stays put.
    guard let turnID = items.last?.id ?? opener?.id else { return [] }
    let groupID = "proc:" + turnID

    func flushTools() {
      guard !pendingTools.isEmpty else { return }
      let id = "\(groupID):tools:\(entries.count)"
      entries.append(.tools(id: id, calls: pendingTools))
      pendingTools = []
    }

    func flushThinks() {
      guard !pendingThinks.isEmpty else { return }
      let id = "\(groupID):think:\(entries.count)"
      entries.append(.thinking(id: id, steps: pendingThinks))
      pendingThinks = []
    }

    for raw in sortedRaw {
      switch raw {
      case .think(_, let step):
        flushTools()
        thinkCount += 1
        pendingThinks.append(step)
      case .tool(_, let inv):
        flushThinks()
        if inv.state == "error" { hasError = true }
        if firstSingleTool == nil { firstSingleTool = inv }
        pendingTools.append(inv)
      case .note(_, let id, let text, let time):
        flushTools()
        flushThinks()
        outputCount += 1
        entries.append(.note(id: id, text: text, time: time))
      case .record(_, let msg):
        flushTools()
        flushThinks()
        recordCount += 1
        entries.append(.record(id: msg.id, message: msg))
      }
    }
    flushTools()
    flushThinks()

    var out: [TranscriptEntry] = []
    if !entries.isEmpty {
      let hasAbortedOrError = trailingStandalone.contains {
        $0.kind == "turn-aborted" || $0.kind == "turn-error"
      }
      // Match dsh-claude-style process-fold.ts: collapse once answered (or closed);
      // keep open when live-running with no final answer or stopped/errored without final answer.
      let defaultExpanded = finalAnswer == nil && (isLatestOpenTurn || hasAbortedOrError)
      let groupTime = processMessages.last?.time ?? finalAnswer?.time ?? opener?.time
      let endTime = finalAnswer?.time ?? trailingStandalone.last?.time ?? processMessages.last?.time
      let durationSeconds: Int? = {
        guard let start = opener?.time, let end = endTime, end > start else { return nil }
        let secs = Int(((end - start) / 1000).rounded())
        // Ignore implausible gaps (> 6h) that would misrepresent an idle/resumed turn.
        guard secs >= 1 && secs <= 21600 else { return nil }
        return secs
      }()
      out.append(
        .processGroup(
          ProcessGroup(
            id: groupID,
            entries: entries,
            thinkCount: thinkCount,
            toolCount: toolCounter,
            outputCount: outputCount,
            recordCount: recordCount,
            hasError: hasError,
            singleToolName: toolCounter == 1 ? firstSingleTool?.name : nil,
            singleToolState: toolCounter == 1 ? firstSingleTool?.state : nil,
            durationSeconds: durationSeconds,
            time: groupTime,
            defaultExpanded: defaultExpanded,
            isPartial: isPartial,
            isLive: finalAnswer == nil && isLatestOpenTurn)))
    }

    if let finalAnswer {
      out.append(.assistant(finalAnswer))
    }
    for item in trailingStandalone {
      out.append(.standalone(item))
    }
    return out
  }
}
