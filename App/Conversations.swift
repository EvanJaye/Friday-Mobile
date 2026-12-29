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
  @State private var visibleEntryIDs: Set<String> = []
  @State private var pendingHistoryAnchor: String?
  @GestureState private var pullingHistory = false
  @State private var error: String?
  @State private var downloadingFileName: String?
  @State private var downloadTask: Task<Void, Never>?
  @State private var previewFile: DownloadedFile?
  @State private var previewImage: ImagePreviewItem?
  @State private var showingModelPicker = false
  @State private var lastPreviewDirectory: URL?
  @State private var previewError: String?

  var body: some View {
    let entries = TranscriptGrouping.group(
      live.history.messages, isLiveRunning: live.running, hasEarlier: live.history.cursor != nil)
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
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
                    Task { await load(proxy: proxy, entries: entries) }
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
                Button("加载更早的消息") {
                  Task { await load(proxy: proxy, entries: entries) }
                }
                .font(.caption)
              } else if didLoadOlder {
                Text("已显示全部消息")
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
              }
            }
            .frame(height: 36)
          }
          if loaded && !live.running && entries.isEmpty {
            ContentUnavailableView("暂无消息", systemImage: "bubble.left")
              .padding(.top, 120)
          }
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            let prevIsUser = index > 0 && entries[index - 1].isUser
            let topPadding: CGFloat =
              index == 0
              ? 0
              : entry.isUser ? 24 : (prevIsUser ? 16 : 12)
            entryView(entry)
              .padding(.top, topPadding)
              .id(entry.id)
              .onAppear { visibleEntryIDs.insert(entry.id) }
              .onDisappear { visibleEntryIDs.remove(entry.id) }
          }
          if !live.pending.isEmpty || !live.pendingImages.isEmpty || !live.pendingFileNames.isEmpty {
            UserBubble(
              text: live.pending,
              caption: "发送中…",
              localPreviewImages: live.pendingImages,
              localFileNames: live.pendingFileNames)
              .padding(.top, entries.isEmpty ? 0 : 24)
          }
          if live.running || !live.answer.isEmpty {
            let hasActiveFoldFooter: Bool = {
              guard live.pending.isEmpty, case .processGroup(let group) = entries.last else {
                return false
              }
              return group.hasTrailingActiveFold
            }()
            let showStatusRow =
              live.stopping || !live.cards.isEmpty
              || (live.answer.isEmpty && !hasActiveFoldFooter)
            if showStatusRow || (!live.answer.isEmpty && !live.stopping) {
              let topPadding: CGFloat =
                (!live.pending.isEmpty || !live.pendingImages.isEmpty || !live.pendingFileNames.isEmpty
                  || entries.last?.isUser == true)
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
            }
          }
          Color.clear.frame(height: 16).id("bottom")
            .onGeometryChange(for: Bool.self) {
              // On iOS 17 fallback only; iOS 18+ updates nearBottom via onScrollGeometryChange.
              $0.frame(in: .named("history")).maxY <= 1200
            } action: { near in
              if #unavailable(iOS 18) { nearBottom = near }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
      }
      .coordinateSpace(name: "history")
      .modifier(TranscriptScrollBehavior(nearHistory: $nearHistory, nearBottom: $nearBottom))
      .modifier(SoftScrollEdge(edges: .vertical))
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
        loadHistoryIfNeeded(proxy: proxy, entries: entries)
      }
      .onChange(of: nearHistory) { _, _ in loadHistoryIfNeeded(proxy: proxy, entries: entries) }
      .onChange(of: live.history.messages.first?.id) { _, _ in
        guard let anchor = pendingHistoryAnchor else { return }
        pendingHistoryAnchor = nil
        Task { @MainActor in
          var tx = Transaction()
          tx.disablesAnimations = true
          withTransaction(tx) {
            proxy.scrollTo(anchor, anchor: .top)
          }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        Group {
          if chat.origin == "subagent" {
            Label("子代理会话为只读，暂不支持直接发送消息", systemImage: "lock.fill")
              .font(.caption).foregroundStyle(.secondary)
              .padding(.horizontal, 16).padding(.vertical, 10)
              .liquidGlass(in: Capsule(), fallbackShadowOpacity: 0.08)
              .padding(.horizontal, 14).padding(.bottom, 6)
          } else {
            Composer(model: live)
          }
        }
        .overlay(alignment: .top) {
          if loaded && !nearBottom {
            Button {
              withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo("bottom", anchor: .bottom)
              }
            } label: {
              Image(systemName: "arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .liquidGlass(in: Circle(), interactive: true, fallbackShadowOpacity: 0.08)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("回到最新消息")
            .offset(y: -50)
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
      .task { if !loaded { await load(proxy: proxy, entries: entries) } }
      .task(id: loaded && phase == .active) {
        if loaded && phase == .active { await live.listen() }
      }
      .onChange(of: live.pending) { _, pending in
        if !pending.isEmpty {
          withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("bottom", anchor: .bottom)
          }
        }
      }
      .onChange(of: live.pendingImages.count) { _, count in
        if count > 0 {
          withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo("bottom", anchor: .bottom)
          }
        }
      }
      .onChange(of: live.answer.count) { _, _ in
        if nearBottom {
          proxy.scrollTo("bottom", anchor: .bottom)
        }
      }
    }
    .environment(\.openHostFile) { path in
      openFile(path)
    }
    .environment(
      \.fridayMediaContext,
      FridayMediaContext(client: activeClient, connection: connection, chat: chat)
    )
    .environment(\.openImagePreview) { item in
      previewImage = item
    }
    .sheet(item: $previewImage) { item in
      ImageViewerSheet(item: item)
    }
    .sheet(isPresented: $showingModelPicker) {
      ModelPickerSheet(model: live)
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
      if chat.origin != "subagent" {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            showingModelPicker = true
            if live.modelCatalog == nil && !live.loadingModels {
              Task { await live.loadModels(fresh: false) }
            }
          } label: {
            if live.isSwitchingModel {
              ProgressView()
                .controlSize(.small)
            } else {
              Image(systemName: "ellipsis")
            }
          }
          .accessibilityLabel("切换模型，当前：\(live.modelCapsuleLabel)")
        }
      }
    }
    .modifier(AdaptiveNavBarBlur())
  }

  @ViewBuilder
  private func entryView(_ entry: TranscriptEntry) -> some View {
    switch entry {
    case .user(let item):
      let imgs = item.images ?? []
      let unavailable = item.unavailableImages ?? []
      let fallback = item.content.isEmpty && imgs.isEmpty && unavailable.isEmpty ? "非文本消息" : item.content
      UserBubble(
        text: fallback,
        caption: nil,
        images: imgs,
        unavailableImages: unavailable)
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
  private func loadHistoryIfNeeded(proxy: ScrollViewProxy, entries: [TranscriptEntry]) {
    guard pullArmed, nearHistory else { return }
    pullArmed = false
    guard loaded, !busy, error == nil, live.history.cursor != nil else { return }
    Task { await load(proxy: proxy, entries: entries) }
  }

  private func fetchPage(before cursor: Int?) async throws -> MessagePage {
    if let connection {
      return try await connection.performRead {
        try await $0.messages(chat, before: cursor)
      }
    }
    return try await client.messages(chat, before: cursor)
  }

  private func load(proxy: ScrollViewProxy, entries: [TranscriptEntry]) async {
    guard !busy, !loaded || live.history.cursor != nil else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      if !loaded {
        let first = try await fetchPage(before: nil)
        live.history.prepend(first)
        loaded = true
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
          proxy.scrollTo("bottom", anchor: .bottom)
        }
        return
      }

      let start = ContinuousClock.now
      var batch = HistoryBatch(live.history)
      let first = try await fetchPage(before: batch.cursor)
      batch.append(first)
      // Commit successful pages once and anchor the visible top entry on the next
      // main-actor turn after LazyVStack updates its layout.
      defer {
        let previousFirstID = live.history.messages.first?.id
        pendingHistoryAnchor =
          entries.first(where: { visibleEntryIDs.contains($0.id) })?.id ?? entries.first?.id
        live.history.prepend(batch)
        didLoadOlder = true
        if live.history.messages.first?.id == previousFirstID {
          pendingHistoryAnchor = nil
        }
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

private struct TranscriptScrollBehavior: ViewModifier {
  @Binding var nearHistory: Bool
  @Binding var nearBottom: Bool

  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      content
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.visibleRect.minY <= max(220, geometry.visibleRect.height * 0.6)
        } action: { _, near in
          nearHistory = near
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.contentSize.height - geometry.visibleRect.maxY <= 48
        } action: { _, near in
          nearBottom = near
        }
    } else {
      content.defaultScrollAnchor(.bottom)
    }
  }
}

private struct AdaptiveNavBarBlur: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content
    } else {
      content
        .toolbarBackground(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
          GeometryReader { geometry in
            let top = geometry.safeAreaInsets.top
            ProgressiveTopBlur()
              .frame(height: top + 36)
              .offset(y: -top)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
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
  var images: [MessageImage] = []
  var unavailableImages: [UnavailableImage] = []
  var localPreviewImages: [UIImage] = []
  var localFileNames: [String] = []
  @Environment(\.openHostFile) private var openHostFile

  var body: some View {
    let extracted = FileMention.extractLeadingFileReferences(from: text)
    let displayText = localFileNames.isEmpty ? extracted.body : FileMention.extractLeadingFileReferences(from: text).body
    HStack(alignment: .bottom, spacing: 0) {
      Spacer(minLength: 64)
      VStack(alignment: .trailing, spacing: 6) {
        if !localPreviewImages.isEmpty {
          ForEach(Array(localPreviewImages.enumerated()), id: \.offset) { _, img in
            Image(uiImage: img)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: 240, maxHeight: 280)
              .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                  .stroke(Color(.separator).opacity(0.28), lineWidth: 0.5)
              )
          }
        }
        if !images.isEmpty {
          ForEach(images) { image in
            RemoteAttachmentImageView(
              source: .messageImage(image),
              maxWidth: 250,
              maxHeight: 300)
          }
        }
        if !unavailableImages.isEmpty {
          ForEach(unavailableImages) { img in
            UnavailableImageChip(image: img)
          }
        }
        if !localFileNames.isEmpty {
          ForEach(Array(localFileNames.enumerated()), id: \.offset) { _, name in
            FileAttachmentChip(name: name, subtitle: nil)
          }
        } else if !extracted.paths.isEmpty {
          ForEach(Array(extracted.paths.enumerated()), id: \.offset) { _, path in
            FileAttachmentChip(name: HostFileLink.sanitizeFilename(path)) {
              openHostFile?(path)
            }
          }
        }
        if !displayText.isEmpty {
          MarkdownText(source: displayText)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(
              Color(.secondarySystemBackground),
              in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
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
  @State private var expandedOverride: Bool?

  private var expanded: Bool {
    expandedOverride ?? group.defaultExpanded
  }

  var body: some View {
    let displayItems = group.displayItems()
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeOut(duration: 0.18)) {
          expandedOverride = !expanded
        }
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
          ForEach(displayItems) { item in
            switch item {
            case .entry(let entry):
              processEntryRow(entry)
            case .foldedActivity(let fold):
              FoldedActivityRow(fold: fold, client: client, chat: chat)
            }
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

/// Compact collapsible summary row shown when consecutive thinking/tool steps
/// exceed `ProcessGroup.defaultActivityFoldThreshold` without text output.
private struct FoldedActivityRow: View {
  let fold: ActivityFold
  let client: MobileClient
  let chat: Conversation
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button {
        withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() }
      } label: {
        HStack(spacing: 7) {
          if fold.isActive {
            ProgressView()
              .controlSize(.mini)
              .frame(width: 16, alignment: .center)
          } else {
            Image(systemName: "sparkles")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .frame(width: 16, alignment: .center)
          }
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
              Text(fold.titleText)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
              Text("· \(fold.summaryText)")
                .font(.footnote)
                .foregroundStyle(.tertiary)
            }
            Text("\(fold.titleText) · \(fold.stepCount) 步")
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.secondary)
          }
          .lineLimit(1)
          if fold.hasError {
            Image(systemName: "exclamationmark.circle.fill")
              .font(.caption2)
              .foregroundStyle(.red)
          }
          Spacer(minLength: 4)
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
          Color(.secondarySystemBackground).opacity(0.75),
          in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color(.separator).opacity(0.24), lineWidth: 0.5))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if expanded {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(fold.entries) { entry in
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
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
          RoundedRectangle(cornerRadius: 1)
            .fill(Color(.separator).opacity(0.45))
            .frame(width: 2)
            .padding(.vertical, 2)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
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

private func styledInlineMarkdown(
  _ value: String, codeFont: Font? = .system(size: 13.5, design: .monospaced)
) -> AttributedString {
  var result =
    (try? AttributedString(
      markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
    ?? AttributedString(value)
  for run in result.runs {
    if let intent = run.inlinePresentationIntent, intent.contains(.code) {
      if let codeFont {
        result[run.range].font = codeFont
      }
      result[run.range].backgroundColor = Color(.secondarySystemBackground)
    }
    if run.link != nil {
      result[run.range].foregroundColor = .indigo
    }
  }
  return result
}

private struct MarkdownText: View {
  let source: String
  @Environment(\.openHostFile) private var openHostFile

  private func inline(_ value: String, codeFont: Font? = .system(size: 13.5, design: .monospaced))
    -> Text
  {
    Text(styledInlineMarkdown(value, codeFont: codeFont))
  }

  private func topSpacing(before block: MarkdownBlock, previous: MarkdownBlock?) -> CGFloat {
    guard let previous else { return 0 }
    switch block {
    case .heading(let level, _):
      return level <= 2 ? 16 : 12
    case .table, .code:
      if case .heading = previous { return 8 }
      return 12
    case .image:
      if case .heading = previous { return 8 }
      return 10
    case .divider:
      return 14
    case .quote:
      if case .heading = previous { return 6 }
      return 10
    case .listItem:
      switch previous {
      case .listItem: return 5
      case .heading: return 6
      default: return 8
      }
    case .line:
      switch previous {
      case .heading: return 6
      case .divider: return 12
      case .table, .code, .quote, .image: return 12
      case .listItem: return 9
      case .line: return 10
      }
    }
  }

  var body: some View {
    let blocks = MarkdownBlock.parse(source)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        let spacing = topSpacing(before: block, previous: index > 0 ? blocks[index - 1] : nil)
        blockView(block)
          .padding(.top, spacing)
      }
    }
    .lineSpacing(4.5)
    .textSelection(.enabled)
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

  @ViewBuilder
  private func blockView(_ block: MarkdownBlock) -> some View {
    switch block {
    case .line(let text):
      inline(text)
    case .heading(let level, let text):
      let font: Font =
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline.bold()
        default: .subheadline.weight(.semibold)
        }
      let codeFont: Font =
        switch level {
        case 1: .title3.monospaced()
        case 2: .headline.monospaced()
        default: .subheadline.monospaced()
        }
      inline(text, codeFont: codeFont)
        .font(font)
        .foregroundStyle(level >= 5 ? .secondary : .primary)
    case .quote(let text):
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(Color.indigo.opacity(0.65))
          .frame(width: 3)
        inline(text, codeFont: .system(size: 13, design: .monospaced))
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .background(
        Color(.secondarySystemBackground).opacity(0.5),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .fixedSize(horizontal: false, vertical: true)
    case .listItem(let indent, let marker, let text):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        listMarkerView(marker)
        inline(text)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.leading, CGFloat(indent) * 18)
    case .table(let table):
      MarkdownTableView(table: table)
    case .image(let alt, let url):
      if let local = LocalImageRef.parse(from: url) {
        RemoteAttachmentImageView(
          source: .localImage(local, alt: alt),
          maxWidth: .infinity,
          maxHeight: 360)
      } else if let remote = URL(string: url),
        let scheme = remote.scheme?.lowercased(), scheme == "https" || scheme == "http"
      {
        AsyncImage(url: remote) { phase in
          switch phase {
          case .success(let image):
            image
              .resizable()
              .scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: 360)
              .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          case .failure:
            Label(alt.isEmpty ? "图片加载失败" : alt, systemImage: "photo.badge.exclamationmark")
              .font(.caption)
              .foregroundStyle(.secondary)
          case .empty:
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .fill(Color(.secondarySystemBackground))
              .frame(height: 140)
              .overlay(ProgressView().controlSize(.small))
          @unknown default:
            EmptyView()
          }
        }
      } else {
        inline(alt.isEmpty ? url : alt)
          .foregroundStyle(.secondary)
      }
    case .divider:
      Divider()
        .overlay(Color(.separator).opacity(0.45))
    case .code(let language, let code):
      CodeBox(language: language, code: code)
    }
  }

  @ViewBuilder
  private func listMarkerView(_ marker: MarkdownListMarker) -> some View {
    switch marker {
    case .bullet:
      Circle()
        .fill(Color.secondary.opacity(0.8))
        .frame(width: 5, height: 5)
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 2 }
    case .ordered(let number):
      Text("\(number).")
        .font(.subheadline.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(minWidth: 18, alignment: .trailing)
    case .task(let checked):
      Image(systemName: checked ? "checkmark.square.fill" : "square")
        .font(.footnote)
        .foregroundStyle(checked ? Color.indigo : Color.secondary)
        .frame(width: 16, alignment: .center)
    }
  }
}

private struct MarkdownTableView: View {
  let table: MarkdownTable

  private func cellAlignment(_ column: Int) -> (frame: Alignment, text: TextAlignment) {
    let align = column < table.alignments.count ? table.alignments[column] : .leading
    switch align {
    case .leading: return (.leading, .leading)
    case .center: return (.center, .center)
    case .trailing: return (.trailing, .trailing)
    }
  }

  var body: some View {
    let widths = table.suggestedColumnWidths().map { CGFloat($0) }
    ViewThatFits(in: .horizontal) {
      tableCard(tableBody(widths: widths))
      ScrollView(.horizontal, showsIndicators: true) {
        tableBody(widths: widths)
      }
      .background(Color(.systemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color(.separator).opacity(0.38), lineWidth: 0.75)
      )
    }
  }

  private func tableCard<Content: View>(_ content: Content) -> some View {
    content
      .background(Color(.systemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color(.separator).opacity(0.38), lineWidth: 0.75)
      )
  }

  private func tableBody(widths: [CGFloat]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      // Header row
      HStack(alignment: .top, spacing: 0) {
        ForEach(table.headers.indices, id: \.self) { col in
          let align = cellAlignment(col)
          Text(styledInlineMarkdown(table.headers[col], codeFont: .system(size: 12, design: .monospaced)))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.primary)
            .multilineTextAlignment(align.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(width: widths[col], alignment: align.frame)
              .frame(maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .trailing) {
              if col < table.headers.count - 1 {
                Rectangle()
                  .fill(Color(.separator).opacity(0.26))
                  .frame(width: 0.5)
              }
            }
        }
      }
      .background(Color(.secondarySystemBackground))
      .fixedSize(horizontal: false, vertical: true)

      Rectangle()
        .fill(Color(.separator).opacity(0.45))
        .frame(height: 0.75)

      // Data rows
      ForEach(table.rows.indices, id: \.self) { rowIdx in
        let row = table.rows[rowIdx]
        HStack(alignment: .top, spacing: 0) {
          ForEach(table.headers.indices, id: \.self) { col in
            let value = col < row.count ? row[col] : ""
            let align = cellAlignment(col)
            Text(styledInlineMarkdown(value, codeFont: .system(size: 11.5, design: .monospaced)))
              .font(.footnote)
              .foregroundStyle(.primary)
              .lineSpacing(3)
              .multilineTextAlignment(align.text)
              .padding(.horizontal, 12)
              .padding(.vertical, 9)
              .frame(width: widths[col], alignment: align.frame)
              .frame(maxHeight: .infinity, alignment: .top)
              .overlay(alignment: .trailing) {
                if col < table.headers.count - 1 {
                  Rectangle()
                    .fill(Color(.separator).opacity(0.2))
                    .frame(width: 0.5)
                }
              }
          }
        }
        .background(
          rowIdx.isMultiple(of: 2)
            ? Color(.systemBackground)
            : Color(.secondarySystemBackground).opacity(0.35)
        )
        .fixedSize(horizontal: false, vertical: true)

        if rowIdx < table.rows.count - 1 {
          Rectangle()
            .fill(Color(.separator).opacity(0.24))
            .frame(height: 0.5)
        }
      }
    }
  }
}

private struct CodeBox: View {
  let language, code: String
  @State private var copied = false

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
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(language.isEmpty ? "代码" : language)
          .font(.caption.monospaced())
          .foregroundStyle(.white.opacity(0.72))
        Spacer()
        Button {
          UIPasteboard.general.string = code
          withAnimation(.easeOut(duration: 0.15)) { copied = true }
          Task {
            try? await Task.sleep(for: .seconds(1.5))
            await MainActor.run {
              withAnimation(.easeOut(duration: 0.15)) { copied = false }
            }
          }
        } label: {
          Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
            .font(.caption)
            .foregroundStyle(copied ? .mint : .white.opacity(0.85))
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(.white.opacity(0.06))

      ScrollView(.horizontal, showsIndicators: true) {
        Text(highlighted)
          .font(.system(.footnote, design: .monospaced))
          .foregroundStyle(.white)
          .lineSpacing(3)
          .fixedSize()
          .padding(12)
      }
    }
    .background(Color(red: 0.09, green: 0.1, blue: 0.16))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(.white.opacity(0.08), lineWidth: 0.5)
    )
  }
}
