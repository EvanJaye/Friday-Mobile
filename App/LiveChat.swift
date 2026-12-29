import FridayCore
import SwiftUI

struct ChatNotice: Equatable {
  enum Kind { case info, success, warning }
  let kind: Kind
  let text: String
  var icon: String {
    switch kind {
    case .info: "info.circle.fill"
    case .success: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    }
  }
  var color: Color {
    switch kind {
    case .info: .secondary
    case .success: .green
    case .warning: .orange
    }
  }
}

@Observable @MainActor
final class LiveChat {
  private let baseClient: MobileClient
  let connection: HostConnection?
  let chat: Conversation
  var client: MobileClient { connection?.client ?? baseClient }
  var draft = ""
  var pending = ""
  var answer = ""
  var running: Bool
  var connected = false
  var writing = false
  var stopping = false
  var notice: ChatNotice?
  var cards: [Approval] = []
  var history = History()
  var cursor: Int?
  private var handledApprovalID: String?
  init(client: MobileClient, chat: Conversation, connection: HostConnection? = nil) {
    self.baseClient = client
    self.connection = connection
    self.chat = chat
    running = chat.running == true
  }
  func listen() async {
    guard chat.origin != "subagent" else { return }
    while !Task.isCancelled {
      let attemptEndpoint = connection?.activeEndpoint
      do {
        if !connected {
          let page: MessagePage
          let list: SessionList
          if let connection {
            page = try await connection.performRead { try await $0.messages(chat) }
            try Task.checkCancellation()
            list = try await connection.performRead {
              try await $0.request(
                "sessions", query: [.init(name: "fresh", value: "1")], as: SessionList.self)
            }
          } else {
            page = try await baseClient.messages(chat)
            try Task.checkCancellation()
            list = try await baseClient.request(
              "sessions", query: [.init(name: "fresh", value: "1")], as: SessionList.self)
          }
          history.refresh(page)
          cursor = page.lastSeq
          running = list.items.first { $0.id == chat.id }?.running == true
          if !running {
            pending = ""
            answer = ""
            stopping = false
          }
        }
        let streamClient = connection?.client ?? baseClient
        let activeStreamEndpoint = connection?.activeEndpoint ?? attemptEndpoint
        try await streamClient.stream(sessionID: chat.id, lastSeq: cursor) { [self] data in
          try Task.checkCancellation()
          let event = try ChatEvent(data: data, sessionID: chat.id)
          try await consume(event)
          return true
        }
        _ = activeStreamEndpoint
      } catch {
        connected = false
        cards = []
        if Task.isCancelled { return }
        if let connection, let failed = connection.activeEndpoint as RouteEndpoint? {
          await connection.noteFailure(error, failedEndpoint: failed)
        }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
  }
  private struct SessionList: Decodable { let items: [Conversation] }
  private func consume(_ event: ChatEvent) async throws {
    connected = true
    switch event {
    case .start:
      running = true
      answer = ""
    case .delta(let text):
      running = true
      answer += text
    case .message: break
    case .finished:
      running = false
      stopping = false
      cards = []
      let page = try await client.messages(chat)
      history.refresh(page)
      pending = ""
      answer = ""
    case .resync: throw RelayError.disconnected
    case .approval(let card):
      cards.removeAll { $0.id == card.id }
      cards.append(card)
    case .resolved(let id, let outcome, let reason):
      let matched = cards.first { $0.approvalId == id }
      cards.removeAll { $0.approvalId == id }
      if id != handledApprovalID, matched != nil || outcome != nil {
        let tool = matched?.toolName.map { " · \($0)" } ?? ""
        let detail = reason.flatMap { $0.isEmpty ? nil : "：\($0)" } ?? ""
        switch outcome {
        case "allowed-once":
          notice = .init(kind: .success, text: "已允许一次\(tool)\(detail)")
        case "rejected":
          notice = .init(kind: .info, text: "已拒绝\(tool)\(detail)")
        default:
          notice = .init(kind: .info, text: "审批已在其他设备处理或已失效\(tool)\(detail)")
        }
      }
    case .other: return
    }
  }
  func send() async {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !writing, !running, connected else { return }
    writing = true
    notice = nil
    pending = text
    draft = ""
    running = true
    defer { writing = false }
    let attemptEndpoint = connection?.activeEndpoint
    do { try await client.send(text, to: chat.id) } catch {
      if let connection, let failed = attemptEndpoint {
        await connection.noteFailure(error, failedEndpoint: failed)
      }
      draft = text
      pending = ""
      running = false
      notice = .init(kind: .warning, text: "未确认发送结果，请核对会话后再试。")
    }
  }
  func stop() async {
    guard running, !writing, !stopping else { return }
    stopping = true
    notice = nil
    let attemptEndpoint = connection?.activeEndpoint
    do { try await client.stop(chat.id) } catch {
      if let connection, let failed = attemptEndpoint {
        await connection.noteFailure(error, failedEndpoint: failed)
      }
      stopping = false
      notice = .init(kind: .warning, text: "未确认停止结果，请检查电脑上的任务。")
    }
  }
  func decide(_ decision: Decision, card: Approval) async {
    guard !writing, connected, cards.contains(card), card.sessionId == chat.id else { return }
    writing = true
    notice = nil
    defer { writing = false }
    let tool = card.toolName.map { " · \($0)" } ?? ""
    do {
      try await client.respond(decision, to: card)
      handledApprovalID = card.approvalId
      cards.removeAll { $0.id == card.id }
      notice =
        decision == .allowOnce
        ? .init(kind: .success, text: "已允许一次\(tool)")
        : .init(kind: .info, text: "已拒绝\(tool)")
    } catch RelayError.http(409) {
      cards.removeAll { $0.id == card.id }
      notice = .init(kind: .warning, text: "该审批已处理或已失效，无需重复操作。")
    } catch { notice = .init(kind: .warning, text: "未确认审批结果，请在电脑上核对。") }
  }
}

struct Composer: View {
  @Bindable var model: LiveChat
  @State private var confirming: Approval?
  var body: some View {
    VStack(spacing: 10) {
      if let notice = model.notice {
        HStack(spacing: 8) {
          Image(systemName: notice.icon).foregroundStyle(notice.color)
          Text(notice.text).font(.footnote).foregroundStyle(.primary).frame(
            maxWidth: .infinity, alignment: .leading)
          Button("关闭提示", systemImage: "xmark") { model.notice = nil }
            .labelStyle(.iconOnly).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(notice.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      }
      if !model.connected {
        Label("正在连接会话，连接后可发送消息…", systemImage: "antenna.radiowaves.left.and.right")
          .font(.caption).foregroundStyle(.secondary)
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(.regularMaterial, in: Capsule())
      }
      if let card = model.cards.first {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 6) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            Text("请求审批").font(.headline)
            Text(card.toolName ?? "工具")
              .font(.caption.monospaced())
              .padding(.horizontal, 7).padding(.vertical, 2)
              .background(.orange.opacity(0.16), in: Capsule())
            Spacer()
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 6) {
              if let fact = card.fact {
                Text(fact).font(.subheadline)
              }
              if let reason = card.reason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
              }
              if let command = card.command {
                VStack(alignment: .leading, spacing: 3) {
                  Text("待执行命令").font(.caption2).foregroundStyle(.secondary)
                  Text(command).font(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
          }.frame(maxHeight: 155)
          if model.writing {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("正在提交审批决定…").font(.caption).foregroundStyle(.secondary)
            }
          } else {
            Text("仅本次生效；拒绝后不会执行该操作。").font(.caption2).foregroundStyle(.secondary)
          }
          HStack {
            Button("拒绝", role: .destructive) { Task { await model.decide(.reject, card: card) } }
              .buttonStyle(.bordered)
            Spacer()
            Button("允许一次") { confirming = card }.buttonStyle(.borderedProminent)
          }.disabled(model.writing)
        }
        .padding(12)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.orange.opacity(0.28), lineWidth: 1))
      }
      HStack(alignment: .bottom, spacing: 6) {
        TextField(
          model.connected ? "给 Friday 发消息" : "连接中，暂不可发送",
          text: $model.draft,
          axis: .vertical
        )
        .lineLimit(1...6)
        .padding(.leading, 16)
        .padding(.vertical, 11)
        .disabled(!model.connected || model.writing)
        if model.running {
          Button("停止任务", systemImage: "stop.circle.fill") { Task { await model.stop() } }
            .labelStyle(.iconOnly)
            .font(.title)
            .foregroundStyle(.red)
            .padding(.trailing, 6)
            .padding(.bottom, 5)
            .disabled(model.stopping || model.writing)
        } else {
          Button("发送", systemImage: "arrow.up.circle.fill") { Task { await model.send() } }
            .labelStyle(.iconOnly)
            .font(.title)
            .padding(.trailing, 6)
            .padding(.bottom, 5)
            .disabled(
              !model.connected || model.writing
                || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 24, style: .continuous)
          .stroke(Color(.separator).opacity(0.35), lineWidth: 0.75)
      )
      .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
    }
    .padding(.horizontal, 14)
    .padding(.top, 4)
    .padding(.bottom, 6)
    .confirmationDialog(
      "允许在此电脑执行一次？",
      isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
      titleVisibility: .visible, presenting: confirming
    ) { card in
      Button("允许一次") { Task { await model.decide(.allowOnce, card: card) } }
    } message: { card in
      Text(card.command ?? card.fact ?? card.reason ?? card.toolName ?? "请在电脑端核对操作详情")
    }
  }
}
