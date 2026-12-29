import Foundation

public struct Conversation: Decodable, Sendable, Identifiable {
  public struct Preview: Decodable, Sendable { public let text: String? }
  public let sessionId: String
  public let origin, parentSessionId: String?
  public let title, cwd: String?
  public let updatedAt: Double?
  public let running: Bool?
  public let lastMessage: Preview?
  public var id: String { sessionId }
  public var isSubagent: Bool { origin == "subagent" }
  public var label: String { title?.isEmpty == false ? title! : "未命名会话" }
  public var shortID: String { String(sessionId.suffix(6)) }
}

public struct ConversationGroups: Sendable {
  public let main: [Conversation]
  public let childrenByParent: [String: [Conversation]]
  public let orphanSubagents: [Conversation]
}

public func partitionConversations(_ items: [Conversation]) -> ConversationGroups {
  var main: [Conversation] = []
  var subagents: [Conversation] = []
  for item in items {
    if item.isSubagent {
      subagents.append(item)
    } else {
      main.append(item)
    }
  }
  let mainIDs = Set(main.map(\.id))
  var childrenByParent: [String: [Conversation]] = [:]
  var orphanSubagents: [Conversation] = []
  for child in subagents {
    if let parent = child.parentSessionId, mainIDs.contains(parent) {
      childrenByParent[parent, default: []].append(child)
    } else {
      orphanSubagents.append(child)
    }
  }
  return ConversationGroups(
    main: main,
    childrenByParent: childrenByParent,
    orphanSubagents: orphanSubagents)
}

public struct TurnProcess: Decodable, Sendable, Equatable {
  public struct Step: Decodable, Sendable, Equatable {
    public let kind: String
    public let seq: Int?
    public let index: Int?
    public let callId: String?
    public let name: String?
    public let summary: String?
    public let state: String?
    public let resultSeq: Int?
    public init(
      kind: String, seq: Int? = nil, index: Int? = nil, callId: String? = nil, name: String? = nil,
      summary: String? = nil, state: String? = nil, resultSeq: Int? = nil
    ) {
      self.kind = kind
      self.seq = seq
      self.index = index
      self.callId = callId
      self.name = name
      self.summary = summary
      self.state = state
      self.resultSeq = resultSeq
    }
  }
  public let count: Int?
  public let steps: [Step]?
  public let startSeq: Int?
  public let stepsTruncated: Bool?
}

public struct StepDetail: Decodable, Sendable, Equatable {
  public let kind: String?
  public let name: String?
  public let state: String?
  public let text: String?
  public let argsRaw: String?
  public let output: String?
  public let truncated: Bool?
}

public struct ChatMessage: Decodable, Sendable, Identifiable {
  public struct Block: Decodable, Sendable, Equatable {
    public let type, callId, name, text, state, output: String?
  }
  public let id: String
  public let seq: Int?
  public let turn: Int?
  public let role, kind, text: String?
  public let state, status, summary, message, name: String?
  public let blocks: [Block]?
  public let images: [MessageImage]?
  public let unavailableImages: [UnavailableImage]?
  public let turnProcess: TurnProcess?
  public let time: Double?
  public var content: String {
    if let text, !text.isEmpty { return text }
    return blocks?.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n") ?? ""
  }
  public var tools: [String] { blocks?.filter { $0.type == "tool-call" }.compactMap(\.name) ?? [] }
  public var toolCalls: [Block] {
    blocks?.filter { $0.type == "tool-call" && $0.name?.isEmpty == false } ?? []
  }
}

public struct MessagePage: Decodable, Sendable {
  public let lastSeq: Int?
  public let items: [ChatMessage]
  public let oldestSeq: Int?
  public let hasMore: Bool
}

/// Accumulate older rows separately so live refreshes can continue during a pull.
public struct HistoryBatch {
  public private(set) var cursor: Int?
  fileprivate var items: [ChatMessage] = []
  private var seen: Set<String>
  private var pages = 0

  public init(_ history: History) {
    cursor = history.cursor
    seen = Set(history.messages.map(\.id))
  }

  public mutating func append(_ page: MessagePage) {
    let older = page.items.filter { seen.insert($0.id).inserted }
    items.insert(contentsOf: older, at: 0)
    pages += 1
    cursor = page.nextCursor(before: cursor)
  }

  public func shouldContinue(elapsed: Duration) -> Bool {
    cursor != nil && pages < 5 && elapsed < .seconds(3)
      && !items.contains { $0.role == "user" }
  }
}

private extension MessagePage {
  func nextCursor(before current: Int?) -> Int? {
    guard hasMore, let oldestSeq, oldestSeq > 0, oldestSeq < (current ?? Int.max) else { return nil }
    return oldestSeq
  }
}

public struct History: Sendable {
  public private(set) var messages: [ChatMessage] = []
  public private(set) var cursor: Int?
  public init() {}
  public mutating func refresh(_ page: MessagePage) {
    let ids = Set(page.items.map(\.id))
    messages.removeAll { ids.contains($0.id) }
    messages.append(contentsOf: page.items)
  }
  public mutating func prepend(_ page: MessagePage) {
    var seen = Set(messages.map(\.id))
    messages.insert(contentsOf: page.items.filter { seen.insert($0.id).inserted }, at: 0)
    cursor = page.nextCursor(before: cursor)
  }

  public mutating func prepend(_ batch: HistoryBatch) {
    let existing = Set(messages.map(\.id))
    messages.insert(contentsOf: batch.items.filter { !existing.contains($0.id) }, at: 0)
    cursor = batch.cursor
  }
}

public func filterSessions(_ items: [Conversation], in workspace: Workspace, known: [Workspace])
  -> [Conversation]
{
  let own = Set(workspace.sessionIds ?? [])
  let assigned = Set(known.flatMap { $0.sessionIds ?? [] })
  return items.filter {
    own.contains($0.id) || (!assigned.contains($0.id) && $0.cwd == workspace.path)
  }
  .sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
}

/// Controls incremental batch expansion of conversations within a workspace.
/// Views keep expansion counts in memory only and reset them on refresh so
/// restarting the app or refreshing the list restores `initialLimit`.
public enum WorkspaceSessionPaging {
  public static let initialLimit = 5
  public static let batchSize = 5

  public static func visibleSlice<T>(
    of items: [T], expandedCount: Int?, bypass: Bool = false,
    initialLimit: Int = initialLimit
  ) -> (visible: ArraySlice<T>, remaining: Int) {
    if bypass || items.count <= initialLimit {
      return (items[...], 0)
    }
    let limit = max(initialLimit, expandedCount ?? initialLimit)
    if limit >= items.count {
      return (items[...], 0)
    }
    return (items.prefix(limit), items.count - limit)
  }

  public static func nextExpandedCount(
    current: Int?, total: Int,
    initialLimit: Int = initialLimit, batchSize: Int = batchSize
  ) -> Int {
    let base = max(initialLimit, current ?? initialLimit)
    return min(total, base + max(1, batchSize))
  }
}

/// Formats a millisecond timestamp into compact Chinese relative duration (e.g. `54分钟`, `16小时`, `3天`).
public func compactRelativeTime(_ ms: Double, now: Date = Date()) -> String {
  let seconds = max(0, Int(now.timeIntervalSince1970 - ms / 1000))
  if seconds < 60 { return "刚刚" }
  let minutes = seconds / 60
  if minutes < 60 { return "\(minutes)分钟" }
  let hours = minutes / 60
  if hours < 24 { return "\(hours)小时" }
  let days = hours / 24
  if days < 30 { return "\(days)天" }
  let months = days / 30
  if months < 12 { return "\(months)个月" }
  return "\(days / 365)年"
}

extension MobileClient {
  public func allSessions() async throws -> [Conversation] {
    struct Response: Decodable { let items: [Conversation] }
    let list = try await request(
      "sessions", query: [.init(name: "fresh", value: "1")], as: Response.self)
    return list.items.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
  }
  public func sessions(in workspace: Workspace, known: [Workspace]) async throws -> [Conversation] {
    let items = try await allSessions()
    return filterSessions(items, in: workspace, known: known)
  }
  public func messages(_ chat: Conversation, before: Int? = nil) async throws -> MessagePage {
    var q = [URLQueryItem(name: "sessionId", value: chat.id), .init(name: "limit", value: before == nil ? "40" : "100")]
    if chat.origin == "subagent", let parent = chat.parentSessionId {
      struct Directory: Decodable {
        struct Entry: Decodable { let id, mode: String }
        let entries: [Entry]
      }
      let directory = try await request(
        "subagents", query: [.init(name: "sessionId", value: parent)], as: Directory.self)
      guard let entry = directory.entries.first(where: { $0.id == chat.id }) else {
        throw RelayError.invalidEnvelope
      }
      q.append(.init(name: "parentSessionId", value: parent))
      q.append(.init(name: "mode", value: entry.mode))
    }
    if let before { q.append(.init(name: "beforeSeq", value: String(before))) }
    return try await request("session/messages", query: q, as: MessagePage.self)
  }
  public func stepDetail(in chat: Conversation, step: TurnProcess.Step) async throws -> StepDetail?
  {
    var q = [
      URLQueryItem(name: "sessionId", value: chat.id),
      .init(name: "kind", value: step.kind),
    ]
    if let seq = step.seq { q.append(.init(name: "seq", value: String(seq))) }
    if step.kind == "think", let index = step.index {
      q.append(.init(name: "index", value: String(index)))
    }
    if step.kind == "tool" {
      if let callId = step.callId { q.append(.init(name: "callId", value: callId)) }
      if let resultSeq = step.resultSeq {
        q.append(.init(name: "resultSeq", value: String(resultSeq)))
      }
    }
    if chat.origin == "subagent", let parent = chat.parentSessionId {
      struct Directory: Decodable {
        struct Entry: Decodable { let id, mode: String }
        let entries: [Entry]
      }
      let directory = try await request(
        "subagents", query: [.init(name: "sessionId", value: parent)], as: Directory.self)
      guard let entry = directory.entries.first(where: { $0.id == chat.id }) else {
        return nil
      }
      q.append(.init(name: "parentSessionId", value: parent))
      q.append(.init(name: "mode", value: entry.mode))
    }
    struct Response: Decodable { let step: StepDetail? }
    return try await request("session/step", query: q, as: Response.self).step
  }
}
