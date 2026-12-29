import FridayCore
import SwiftUI

struct ConversationList: View {
  let host: Host
  let workspace: Workspace
  let known: [Workspace]
  @State private var conversations: [Conversation] = []
  @State private var loading = true
  @State private var failed = false
  @State private var search = ""
  @State private var created: Conversation?
  @State private var creating = false
  @State private var createError = false
  @State private var expandedParents: Set<String> = []
  @State private var showOrphans = false

  private var workspaceName: String {
    workspace.title ?? URL(fileURLWithPath: workspace.path).lastPathComponent
  }

  private var filtered: [Conversation] {
    conversations.filter {
      search.isEmpty || $0.label.localizedCaseInsensitiveContains(search)
        || $0.lastMessage?.text?.localizedCaseInsensitiveContains(search) == true
    }
  }

  private var groups: ConversationGroups {
    partitionConversations(filtered)
  }

  var body: some View {
    let grouped = groups
    List {
      if !grouped.main.isEmpty {
        Section("\(host.name) · \(grouped.main.count) 个会话") {
          ForEach(grouped.main) { chat in
            let children = grouped.childrenByParent[chat.id] ?? []
            VStack(alignment: .leading, spacing: 6) {
              NavigationLink {
                Transcript(
                  client: host.client, chat: chat, hostName: host.name,
                  workspaceName: workspaceName)
              } label: {
                MainConversationRow(chat: chat)
              }
              if !children.isEmpty {
                let isExpanded = expandedParents.contains(chat.id) || !search.isEmpty
                Button {
                  withAnimation(.easeOut(duration: 0.18)) {
                    if expandedParents.contains(chat.id) {
                      expandedParents.remove(chat.id)
                    } else {
                      expandedParents.insert(chat.id)
                    }
                  }
                } label: {
                  HStack(spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                      .font(.caption2.weight(.semibold))
                    if children.contains(where: { $0.running == true }) {
                      Circle().fill(.green).frame(width: 6, height: 6)
                    }
                    Text("\(children.count) 个子代理")
                      .font(.caption.weight(.medium))
                  }
                  .foregroundStyle(.secondary)
                  .padding(.leading, 2)
                  .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                if isExpanded {
                  VStack(alignment: .leading, spacing: 0) {
                    ForEach(children) { child in
                      NavigationLink {
                        Transcript(
                          client: host.client, chat: child, hostName: host.name,
                          workspaceName: workspaceName)
                      } label: {
                        SubagentRow(chat: child)
                      }
                      .padding(.leading, 14)
                    }
                  }
                }
              }
            }
          }
        }
      }
      if !grouped.orphanSubagents.isEmpty {
        Section {
          DisclosureGroup(
            isExpanded: Binding(
              get: { showOrphans || !search.isEmpty },
              set: { showOrphans = $0 })
          ) {
            ForEach(grouped.orphanSubagents) { child in
              NavigationLink {
                Transcript(
                  client: host.client, chat: child, hostName: host.name,
                  workspaceName: workspaceName)
              } label: {
                SubagentRow(chat: child)
              }
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "arrow.triangle.branch")
                .font(.caption).foregroundStyle(.secondary)
              if grouped.orphanSubagents.contains(where: { $0.running == true }) {
                Circle().fill(.green).frame(width: 6, height: 6)
              }
              Text("子代理记录（\(grouped.orphanSubagents.count)）")
                .font(.subheadline).foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .navigationTitle(workspace.title ?? URL(fileURLWithPath: workspace.path).lastPathComponent)
    .toolbar {
      Button("新建会话", systemImage: "square.and.pencil") {
        guard !creating else { return }
        creating = true
        Task {
          defer { creating = false }
          do { created = try await host.client.create(in: workspace) } catch {
            createError = true
          }
        }
      }.disabled(creating)
    }
    .navigationDestination(
      isPresented: Binding(get: { created != nil }, set: { if !$0 { created = nil } })
    ) {
      if let created {
        Transcript(
          client: host.client, chat: created, hostName: host.name, workspaceName: workspaceName)
      }
    }
    .alert("无法确认会话是否创建，请先刷新列表", isPresented: $createError) { Button("好") {} }
    .searchable(text: $search, prompt: "搜索标题或最近消息")
    .overlay {
      if loading && conversations.isEmpty {
        ProgressView()
      } else if failed {
        ContentUnavailableView {
          Label("会话加载失败", systemImage: "wifi.exclamationmark")
        } actions: {
          Button("重试") { Task { await reload() } }
        }
      } else if conversations.isEmpty {
        ContentUnavailableView("暂无会话", systemImage: "bubble.left.and.bubble.right")
      } else if filtered.isEmpty {
        ContentUnavailableView.search(text: search)
      }
    }.task { await reload() }.refreshable { await reload() }
  }

  private func reload() async {
    guard !Task.isCancelled else { return }
    defer { loading = false }
    do {
      conversations = try await host.client.sessions(in: workspace, known: known)
      failed = false
    } catch { failed = true }
  }
}

private struct MainConversationRow: View {
  let chat: Conversation
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        if chat.running == true { Circle().fill(.green).frame(width: 8, height: 8) }
        Text(chat.label).font(.headline).lineLimit(2)
        Spacer()
        if let time = chat.updatedAt {
          Text(Date(timeIntervalSince1970: time / 1000), style: .relative).font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      if let snippet = chat.lastMessage?.text, !snippet.isEmpty {
        Text(snippet).lineLimit(2).foregroundStyle(.secondary).font(.subheadline)
      }
    }.padding(.vertical, 5)
  }
}

private struct SubagentRow: View {
  let chat: Conversation
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if chat.running == true { Circle().fill(.green).frame(width: 7, height: 7) }
        Text("子代理").font(.caption2.weight(.medium)).foregroundStyle(.indigo)
          .padding(.horizontal, 5).padding(.vertical, 1)
          .background(Color.indigo.opacity(0.1), in: Capsule())
          .fixedSize()
        Text(chat.label).font(.subheadline).lineLimit(1)
        Text(chat.shortID).font(.caption2.monospaced()).foregroundStyle(.tertiary)
        Spacer(minLength: 4)
        if let time = chat.updatedAt {
          Text(Date(timeIntervalSince1970: time / 1000), style: .relative).font(.caption2)
            .foregroundStyle(.tertiary)
        }
      }
      if let snippet = chat.lastMessage?.text, !snippet.isEmpty {
        Text(snippet).lineLimit(1).foregroundStyle(.secondary).font(.caption)
      }
    }
    .padding(.vertical, 4)
  }
}

struct Transcript: View {
  let client: MobileClient
  let connection: HostConnection?
  let chat: Conversation
  let hostName: String
  let workspaceName: String
  private var activeClient: MobileClient { connection?.client ?? client }
  @State private var live: LiveChat
  @Environment(\.scenePhase) private var phase
  init(
    client: MobileClient, chat: Conversation, hostName: String, workspaceName: String,
    connection: HostConnection? = nil
  ) {
    self.client = client
    self.connection = connection
    self.chat = chat
    self.hostName = hostName
    self.workspaceName = workspaceName
    _live = State(initialValue: LiveChat(client: client, chat: chat, connection: connection))
  }
  @State private var busy = false
  @State private var loaded = false
  @State private var didLoadOlder = false
  @State private var nearBottom = true
  @State private var nearHistory = false
  @State private var pullArmed = false
  @GestureState private var pullingHistory = false
  @State private var error: String?
  @State private var downloadingFileName: String?
  @State private var downloadTask: Task<Void, Never>?
  @State private var previewFile: DownloadedFile?
  @State private var lastPreviewDirectory: URL?
  @State private var previewError: String?

  var body: some View {
    let entries = TranscriptGrouping.group(
      live.history.messages, isLiveRunning: live.running, hasEarlier: live.history.cursor != nil)
    ScrollViewReader { proxy in
      VStack(spacing: 0) {
        GeometryReader { viewport in
          let top = viewport.safeAreaInsets.top
          let height = viewport.size.height + top
          // Keep the newest edge at offset zero. Older pages append beyond the
          // visible rows, so loading them never needs a corrective scroll.
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              Color.clear.frame(height: 16).id("bottom")
              if live.running || !live.answer.isEmpty {
                let topPadding: CGFloat =
                  (!live.pending.isEmpty || entries.last?.isUser == true)
                  ? 16
                  : (entries.isEmpty ? 0 : 12)
                VStack(alignment: .leading, spacing: 8) {
                  if live.answer.isEmpty || live.stopping {
                    if live.stopping {
                      ProgressView("正在请求停止任务…")
                        .font(.subheadline).foregroundStyle(.secondary)
                    } else if !live.cards.isEmpty {
                      Label("等待你在下方卡片中审批…", systemImage: "hand.raised.fill")
                        .font(.subheadline).foregroundStyle(.orange)
                    } else {
                      HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Friday 正在处理…").font(.subheadline).foregroundStyle(.secondary)
                      }
                    }
                  } else {
                    MarkdownText(source: live.answer)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, topPadding)
                .scaleEffect(x: 1, y: -1)
              }
              if !live.pending.isEmpty {
                UserBubble(text: live.pending, caption: "发送中…")
                  .padding(.top, entries.isEmpty ? 0 : 24)
                  .scaleEffect(x: 1, y: -1)
              }
              ForEach(Array(entries.enumerated().reversed()), id: \.element.id) { index, entry in
                let prevIsUser = index > 0 && entries[index - 1].isUser
                let topPadding: CGFloat =
                  index == 0
                  ? 0
                  : entry.isUser ? 24 : (prevIsUser ? 16 : 12)
                entryView(entry)
                  .padding(.top, topPadding)
                  .scaleEffect(x: 1, y: -1)
                  .id(entry.id)
              }
              if loaded && !live.running && entries.isEmpty {
                ContentUnavailableView("暂无消息", systemImage: "bubble.left").scaleEffect(x: 1, y: -1)
              }
              if error != nil || (loaded && (live.history.cursor != nil || didLoadOlder)) {
                ZStack {
                  Color.clear
                  if let error {
                    HStack(spacing: 8) {
                      Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                      Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                      Button("重试") {
                        Task { await load() }
                      }
                      .font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                  } else if busy {
                    HStack(spacing: 6) {
                      ProgressView().controlSize(.small)
                      Text("正在加载更早的消息…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                  } else if live.history.cursor != nil {
                    Button("加载更早的消息") { Task { await load() } }
                      .font(.caption)
                  } else if didLoadOlder {
                    Text("已显示全部消息")
                      .font(.caption2)
                      .foregroundStyle(.tertiary)
                  }
                }
                .frame(height: 36)

                .scaleEffect(x: 1, y: -1)
              }
            }
            .padding(.horizontal, 16).padding(.bottom, top + 12)
            .frame(minHeight: height, alignment: .bottom)
            .onGeometryChange(for: Bool.self) {
              $0.frame(in: .named("history")).minY >= -32
            } action: { nearBottom = $0 }
            .onGeometryChange(for: Bool.self) {
              $0.frame(in: .named("history")).maxY <= height * 2.5
            } action: { near in
              if #unavailable(iOS 18) { nearHistory = near }
            }
          }
          .modifier(HistoryEdges(nearHistory: $nearHistory))
          .coordinateSpace(name: "history")
          .scaleEffect(x: 1, y: -1)
          .scrollBounceBehavior(.always, axes: .vertical)
          .scrollDismissesKeyboard(.interactively)
          .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .global)
              .updating($pullingHistory) { drag, pulling, _ in
                if drag.translation.height > max(10, abs(drag.translation.width)) {
                  pulling = true
                }
              }
          )
          .onChange(of: pullingHistory) { _, pulling in
            guard pulling else { return }
            pullArmed = true
            loadHistoryIfNeeded()
          }
          .onChange(of: nearHistory) { _, _ in loadHistoryIfNeeded() }
          .frame(height: height)
          .offset(y: -top)
        }
        Group {
          if chat.origin == "subagent" {
            Label("子代理会话为只读，暂不支持直接发送消息", systemImage: "lock.fill")
              .font(.caption).foregroundStyle(.secondary)
              .padding(.horizontal, 16).padding(.vertical, 10)
              .background(.regularMaterial, in: Capsule())
              .overlay(Capsule().stroke(Color(.separator).opacity(0.35), lineWidth: 0.75))
              .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
              .padding(.horizontal, 14).padding(.bottom, 6)
          } else {
            Composer(model: live)
          }
        }
        .overlay(alignment: .top) {
          if loaded && !nearBottom {
            Button {
              withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("bottom", anchor: .top)
              }
            } label: {
              Image(systemName: "arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().stroke(Color(.separator).opacity(0.32), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("回到最新消息")
            .offset(y: -46)
          }
        }
      }
      .overlay {
        if !loaded && busy {
          ProgressView()
        } else if let downloadingFileName {
          FileDownloadOverlay(fileName: downloadingFileName) {
            downloadTask?.cancel()
            downloadTask = nil
            self.downloadingFileName = nil
          }
        }
      }
      .task { if !loaded { await load() } }
      .task(id: loaded && phase == .active) {
        if loaded && phase == .active { await live.listen() }
      }
      .onChange(of: live.pending) { _, pending in
        if !pending.isEmpty { proxy.scrollTo("bottom", anchor: .top) }
      }
    }
    .environment(\.openHostFile) { path in
      openFile(path)
    }
    .sheet(
      item: $previewFile,
      onDismiss: {
        if let dir = lastPreviewDirectory {
          try? FileManager.default.removeItem(at: dir)
          lastPreviewDirectory = nil
        }
      }
    ) { file in
      FilePreviewSheet(file: file)
    }
    .alert(
      "无法打开文件",
      isPresented: Binding(get: { previewError != nil }, set: { if !$0 { previewError = nil } })
    ) {
      Button("好") {}
    } message: {
      if let previewError { Text(previewError) }
    }
    .onDisappear {
      downloadTask?.cancel()
      downloadTask = nil
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.visible, for: .navigationBar)
    .toolbar {
      ToolbarItem(placement: .principal) {
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: 1) {
            Text(chat.label)
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
            HStack(spacing: 4) {
              if let connection {
                Image(systemName: connection.activeEndpoint.kind.systemImage)
                  .font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(connection.state == .online ? Color.secondary : Color.orange)
                  .accessibilityLabel(connection.routeBadgeSummary)
              }
              Text("\(hostName) · \(workspaceName)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .toolbarBackground(.hidden, for: .navigationBar)
    .overlay(alignment: .top) {
      GeometryReader { geometry in
        let top = geometry.safeAreaInsets.top
        Rectangle()
          .fill(.thinMaterial)
          .frame(height: top + 32)
          .mask {
            LinearGradient(
              stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(0.85), location: 0.45),
                .init(color: .black.opacity(0.45), location: 0.72),
                .init(color: .clear, location: 1),
              ], startPoint: .top, endPoint: .bottom)
          }
          .offset(y: -top)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  @ViewBuilder
  private func entryView(_ entry: TranscriptEntry) -> some View {
    switch entry {
    case .user(let item):
      UserBubble(text: item.content.isEmpty ? "非文本消息" : item.content, caption: nil)
    case .processGroup(let group):
      ProcessGroupView(group: group, client: activeClient, chat: chat)
    case .assistant(let item):
      MarkdownText(source: item.content)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .standalone(let item):
      StandaloneRecordRow(item: item)
    }
  }

  private func openFile(_ remotePath: String) {
    downloadTask?.cancel()
    let name = HostFileLink.sanitizeFilename(remotePath)
    downloadingFileName = name
    previewError = nil
    downloadTask = Task {
      defer {
        downloadingFileName = nil
        downloadTask = nil
      }
      do {
        let downloaded: DownloadedFile
        if let connection {
          downloaded = try await connection.performRead {
            try await $0.downloadFile(in: chat, path: remotePath)
          }
        } else {
          downloaded = try await client.downloadFile(in: chat, path: remotePath)
        }
        guard !Task.isCancelled else {
          try? FileManager.default.removeItem(at: downloaded.localURL.deletingLastPathComponent())
          return
        }
        if let old = lastPreviewDirectory {
          try? FileManager.default.removeItem(at: old)
        }
        lastPreviewDirectory = downloaded.localURL.deletingLastPathComponent()
        previewFile = downloaded
      } catch is CancellationError {
        return
      } catch let err as FilePreviewError {
        previewError = err.localizedDescription
      } catch RelayError.http(let code) {
        previewError = "文件下载失败（HTTP \(code)）"
      } catch {
        previewError = "无法下载文件，请检查连接后重试。"
      }
    }
  }

  // Consume one pull even if the next page still fits inside the preload zone.
  private func loadHistoryIfNeeded() {
    guard pullArmed, nearHistory else { return }
    pullArmed = false
    guard loaded, !busy, error == nil, live.history.cursor != nil else { return }
    Task { await load() }
  }

  private func fetchPage(before cursor: Int?) async throws -> MessagePage {
    if let connection {
      return try await connection.performRead {
        try await $0.messages(chat, before: cursor)
      }
    }
    return try await client.messages(chat, before: cursor)
  }

  private func load() async {
    guard !busy, !loaded || live.history.cursor != nil else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      if !loaded {
        let first = try await fetchPage(before: nil)
        live.history.prepend(first)
        loaded = true
        return
      }

      let start = ContinuousClock.now
      var batch = HistoryBatch(live.history)
      let first = try await fetchPage(before: batch.cursor)
      batch.append(first)
      // Commit successful pages once, even when a later request needs a retry.
      defer {
        live.history.prepend(batch)
        didLoadOlder = true
      }
      while batch.shouldContinue(elapsed: start.duration(to: .now)) {
        try Task.checkCancellation()
        let page = try await fetchPage(before: batch.cursor)
        batch.append(page)
      }
    } catch RelayError.http(let code) { error = "主机暂时无法读取这段历史（\(code)）" } catch {
      self.error = "无法加载消息，请检查连接。"
    }
  }
}

private struct HistoryEdges: ViewModifier {
  @Binding var nearHistory: Bool

  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      edges(content).onScrollGeometryChange(for: Bool.self) { geometry in
        // The inverted scroll view places the oldest messages at maxY.
        geometry.contentSize.height - geometry.visibleRect.maxY <= geometry.visibleRect.height * 1.5
      } action: { _, near in
        nearHistory = near
      }
    } else {
      content
    }
  }

  @ViewBuilder
  private func edges(_ content: Content) -> some View {
    if #available(iOS 26, *) {
      content.scrollEdgeEffectHidden()
    } else {
      content
    }
  }
}

private func formatMessageTime(_ ms: Double) -> String {
  let date = Date(timeIntervalSince1970: ms / 1000)
  let cal = Calendar.current
  let time = DateFormatter()
  time.locale = Locale(identifier: "zh_CN")
  time.dateFormat = "HH:mm"
  let clock = time.string(from: date)
  if cal.isDateInToday(date) { return "今天 \(clock)" }
  if cal.isDateInYesterday(date) { return "昨天 \(clock)" }
  let day = DateFormatter()
  day.locale = Locale(identifier: "zh_CN")
  day.dateFormat =
    cal.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm"
  return day.string(from: date)
}

private func recordDescription(_ item: ChatMessage) -> (text: String, color: Color) {
  switch item.kind {
  case "compaction":
    switch item.state {
    case "running": return ("正在压缩上下文…", .secondary)
    case "failed": return ("上下文压缩失败", .orange)
    default: return ("上下文已压缩", .secondary)
    }
  case "turn-aborted":
    return ("任务已停止", .orange)
  case "max-tokens":
    return ("已达到最大输出长度", .orange)
  case "turn-error":
    return (item.message?.isEmpty == false ? item.message! : "本轮执行出错", .red)
  case "retry":
    switch item.status {
    case "started": return ("正在重试…", .secondary)
    case "cancelled": return ("重试已取消", .secondary)
    default: return ("等待重试…", .secondary)
    }
  case "command":
    return (item.name.map { "命令 · \($0)" } ?? "命令执行", .secondary)
  default:
    if !item.content.isEmpty { return (item.content, .secondary) }
    return ("非文本消息", .secondary)
  }
}

private struct StandaloneRecordRow: View {
  let item: ChatMessage
  var body: some View {
    let info = recordDescription(item)
    HStack(spacing: 6) {
      if item.kind == "turn-aborted" {
        Image(systemName: "stop.circle.fill").font(.caption).foregroundStyle(info.color)
      } else if item.kind == "turn-error" || item.kind == "max-tokens" {
        Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(info.color)
      }
      Text(info.text).font(.caption).foregroundStyle(info.color)
      Spacer(minLength: 4)
      if let time = item.time {
        Text(formatMessageTime(time)).font(.caption2).foregroundStyle(.tertiary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 2)
  }
}

private struct UserBubble: View {
  let text: String
  let caption: String?
  var body: some View {
    HStack(alignment: .bottom, spacing: 0) {
      Spacer(minLength: 64)
      VStack(alignment: .trailing, spacing: 4) {
        MarkdownText(source: text)
          .padding(.horizontal, 14).padding(.vertical, 10)
          .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        if let caption {
          Text(caption)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.trailing, 4)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

/// Borderless turn process group modeled on GPT mobile layout while keeping Friday colors.
private struct ProcessGroupView: View {
  let group: ProcessGroup
  let client: MobileClient
  let chat: Conversation
  @State private var expanded: Bool

  init(group: ProcessGroup, client: MobileClient, chat: Conversation) {
    self.group = group
    self.client = client
    self.chat = chat
    _expanded = State(initialValue: group.defaultExpanded)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() }
      } label: {
        HStack(spacing: 5) {
          ViewThatFits(in: .horizontal) {
            Text(group.headerText).lineLimit(1)
            Text(group.compactSummaryText).lineLimit(1)
          }
          .font(.subheadline)
          .foregroundStyle(.secondary)
          if group.hasError {
            Image(systemName: "exclamationmark.circle.fill")
              .font(.caption2).foregroundStyle(.red)
          } else if !group.isPartial, group.toolCount == 1, group.thinkCount == 0, group.outputCount == 0,
            group.recordCount == 0, group.singleToolState == "ok"
          {
            Image(systemName: "checkmark.circle.fill")
              .font(.caption2).foregroundStyle(.green)
          }
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
      }
      .buttonStyle(.plain)

      if expanded {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(group.entries) { entry in
            processEntryRow(entry)
          }
        }
        .padding(.top, 10)
      } else {
        Divider()
          .overlay(Color(.separator).opacity(0.45))
          .padding(.top, 6)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func processEntryRow(_ entry: ProcessEntry) -> some View {
    switch entry {
    case .thinking(_, let steps):
      ThinkingRunRow(steps: steps, client: client, chat: chat)
    case .tools(_, let calls):
      if calls.count == 1, let single = calls.first {
        ToolStepRow(call: single, client: client, chat: chat, inlineChevron: true)
      } else {
        ToolRunRow(calls: calls, client: client, chat: chat)
      }
    case .note(_, let text, _):
      ProcessNoteRow(text: text)
    case .record(_, let message):
      let info = recordDescription(message)
      HStack(spacing: 6) {
        Image(systemName: "info.circle")
          .font(.caption)
          .foregroundStyle(info.color)
        Text(info.text)
          .font(.footnote)
          .foregroundStyle(info.color)
        Spacer(minLength: 0)
      }
    }
  }
}

/// Consecutive tool-call run rendered flat on the canvas with an inline summary and chevron.
private struct ToolRunRow: View {
  let calls: [ToolInvocation]
  let client: MobileClient
  let chat: Conversation
  @State private var expanded = false

  private var summary: String {
    ToolRunSummary.describe(calls)
  }

  private var leadingIcon: String {
    calls.first?.category.symbolName ?? "wrench"
  }

  private var statusInfo: (text: String, color: Color)? {
    let errors = calls.filter { $0.state == "error" }.count
    let stopped = calls.filter { $0.state == "stopped" }.count
    let running = calls.filter { $0.state == "running" }.count
    if errors > 0 { return ("\(errors) 失败", .red) }
    if running > 0 { return ("\(running) 执行中", .indigo) }
    if stopped > 0 { return ("\(stopped) 已停止", .orange) }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: leadingIcon)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(width: 18, alignment: .center)
          Text(summary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          if let statusInfo {
            Text(statusInfo.text)
              .font(.caption2.weight(.medium))
              .foregroundStyle(statusInfo.color)
              .fixedSize()
          }
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
      }
      .buttonStyle(.plain)

      if expanded {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(calls) { call in
            ToolStepRow(call: call, client: client, chat: chat, inlineChevron: false)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ToolStepRow: View {
  let call: ToolInvocation
  let client: MobileClient
  let chat: Conversation
  var inlineChevron = false
  @State private var expanded = false
  @State private var loadedDetail: StepDetail?
  @State private var loading = false
  @State private var loadFailed = false

  private var status: (text: String, color: Color)? {
    switch call.state {
    case "error": ("失败", .red)
    case "stopped": ("已停止", .orange)
    case "running": ("执行中", .indigo)
    default: nil
    }
  }

  private var hasInlineOutput: Bool {
    if let output = call.block.output, !output.isEmpty { return true }
    return false
  }

  private var canExpand: Bool {
    hasInlineOutput || (call.block.callId != nil && (call.seq != nil || call.resultSeq != nil))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        guard canExpand else { return }
        withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
        if expanded && !hasInlineOutput && loadedDetail == nil && !loading {
          Task { await fetchDetail() }
        }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: call.category.symbolName)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(width: 18, alignment: .center)
          Text(call.rowLabel)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
          if let status {
            Text(status.text)
              .font(.caption2.weight(.medium))
              .foregroundStyle(status.color)
              .fixedSize()
          }
          if inlineChevron {
            if canExpand {
              Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
          } else {
            Spacer(minLength: 6)
            if canExpand {
              Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
            }
          }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
      }
      .buttonStyle(.plain)

      if expanded {
        VStack(alignment: .leading, spacing: 6) {
          if let output = call.block.output, !output.isEmpty {
            codeDetailBox(label: "输出", content: output)
          } else if loading {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("正在读取详情…").font(.caption2).foregroundStyle(.secondary)
            }
          } else if loadFailed {
            Text("暂时无法读取这一步的详情").font(.caption2).foregroundStyle(.secondary)
          } else if let detail = loadedDetail {
            if let args = detail.argsRaw, !args.isEmpty {
              codeDetailBox(label: "参数", content: args)
            }
            if let output = detail.output, !output.isEmpty {
              codeDetailBox(label: "输出", content: output)
            }
            if (detail.argsRaw?.isEmpty ?? true) && (detail.output?.isEmpty ?? true) {
              Text("暂无更多详情").font(.caption2).foregroundStyle(.secondary)
            }
          }
        }
        .padding(.leading, 24)
        .padding(.bottom, 4)
      }
    }
  }

  private func codeDetailBox(label: String, content: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).font(.caption2).foregroundStyle(.tertiary)
      Text(content)
        .font(.caption2.monospaced())
        .foregroundStyle(.secondary)
        .lineLimit(12)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
          Color(.secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
  }

  private func fetchDetail() async {
    loading = true
    loadFailed = false
    defer { loading = false }
    let step = TurnProcess.Step(
      kind: "tool",
      seq: call.seq,
      index: nil,
      callId: call.block.callId,
      name: call.block.name,
      summary: call.summary,
      state: call.state,
      resultSeq: call.resultSeq)
    do {
      loadedDetail = try await client.stepDetail(in: chat, step: step)
    } catch {
      loadFailed = true
    }
  }
}

/// Consecutive thinking steps rendered flat on the canvas with an inline chevron.
private struct ThinkingRunRow: View {
  let steps: [TurnProcess.Step]
  let client: MobileClient
  let chat: Conversation
  @State private var expanded = false

  private var title: String {
    steps.count == 1 ? "已思考" : "已思考 \(steps.count) 次"
  }

  private var preview: String? {
    steps.first?.summary.flatMap { $0.isEmpty ? nil : $0 }
  }

  var body: some View {
    if steps.count == 1, let step = steps.first {
      SingleThinkingRow(step: step, client: client, chat: chat)
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Button {
          withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "lightbulb")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .frame(width: 18, alignment: .center)
            Text(title)
              .font(.subheadline)
              .foregroundStyle(.secondary)
            if let preview {
              Text("· \(preview)")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
          .padding(.vertical, 2)
        }
        .buttonStyle(.plain)

        if expanded {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
              SingleThinkingRow(step: step, client: client, chat: chat, indented: true)
            }
          }
        }
      }
    }
  }
}

private struct SingleThinkingRow: View {
  let step: TurnProcess.Step
  let client: MobileClient
  let chat: Conversation
  var indented = false
  @State private var expanded = false
  @State private var fullText: String?
  @State private var loading = false
  @State private var loadFailed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
        if expanded && fullText == nil && !loading && step.seq != nil && step.index != nil {
          Task { await fetchThinking() }
        }
      } label: {
        HStack(spacing: 6) {
          if !indented {
            Image(systemName: "lightbulb")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .frame(width: 18, alignment: .center)
          }
          Text(step.summary?.isEmpty == false ? "思考 · \(step.summary!)" : "已思考")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(expanded ? nil : 1)
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
          Spacer(minLength: 0)
        }
        .padding(.leading, indented ? 24 : 0)
        .contentShape(Rectangle())
        .padding(.vertical, 2)
      }
      .buttonStyle(.plain)

      if expanded {
        HStack(alignment: .top, spacing: 10) {
          RoundedRectangle(cornerRadius: 1)
            .fill(Color(.separator).opacity(0.6))
            .frame(width: 2)
          VStack(alignment: .leading, spacing: 4) {
            if loading {
              HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在读取思考内容…").font(.caption2).foregroundStyle(.secondary)
              }
            } else if let fullText, !fullText.isEmpty {
              Text(fullText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineSpacing(3)
            } else if loadFailed {
              Text("暂时无法读取完整思考内容").font(.caption2).foregroundStyle(.secondary)
            }
          }
        }
        .padding(.leading, indented ? 24 : 8)
        .padding(.bottom, 2)
      }
    }
  }

  private func fetchThinking() async {
    loading = true
    loadFailed = false
    defer { loading = false }
    do {
      fullText = try await client.stepDetail(in: chat, step: step)?.text
    } catch {
      loadFailed = true
    }
  }
}

private struct ProcessNoteRow: View {
  let text: String
  @State private var expanded = false
  private var isLong: Bool { text.count > 420 }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      MarkdownText(source: text)
        .lineLimit(expanded || !isLong ? nil : 8)
      if isLong {
        Button(expanded ? "收起" : "展开全文") {
          withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.indigo)
        .buttonStyle(.plain)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct MarkdownText: View {
  let source: String
  @Environment(\.openHostFile) private var openHostFile
  private func inline(_ value: String) -> Text {
    let text = try? AttributedString(
      markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    return Text(text ?? AttributedString(value))
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(MarkdownBlock.parse(source).enumerated()), id: \.offset) { _, block in
        switch block {
        case .line(let text): inline(text)
        case .heading(let n, let text):
          inline(text).font(n == 1 ? .title2 : n == 2 ? .title3 : .headline).bold().padding(.top, 5)
        case .quote(let text):
          HStack {
            RoundedRectangle(cornerRadius: 2).fill(.indigo).frame(width: 3)
            inline(text).foregroundStyle(.secondary)
          }.fixedSize(horizontal: false, vertical: true)
        case .divider: Divider()
        case .code(let language, let code): CodeBox(language: language, code: code)
        }
      }
    }.lineSpacing(4).textSelection(.enabled)
      .environment(
        \.openURL,
        OpenURLAction { url in
          if ["https", "http"].contains(url.scheme) {
            return .systemAction
          }
          if let path = HostFileLink.resolvePath(from: url), let openHostFile {
            openHostFile(path)
            return .handled
          }
          return .discarded
        }
      )
  }
}

private struct CodeBox: View {
  let language, code: String
  private var highlighted: AttributedString {
    var result = AttributedString(code)
    for (range, kind) in Syntax.tokens(code) {
      guard let slice = Range(range, in: result) else { continue }
      let color: Color =
        switch kind {
        case .keyword: .pink
        case .string: .mint
        case .number: .orange
        case .comment: .gray
        }
      result[slice].foregroundColor = color
    }
    return result
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(language.isEmpty ? "代码" : language).font(.caption.monospaced())
        Spacer()
        Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = code }.font(
          .caption)
      }.foregroundStyle(.white.opacity(0.85))
      ScrollView(.horizontal) {
        Text(highlighted).font(.system(.footnote, design: .monospaced)).foregroundStyle(.white)
          .fixedSize()
      }
    }.padding(12).background(
      Color(red: 0.09, green: 0.1, blue: 0.16), in: RoundedRectangle(cornerRadius: 12))
  }
}
