import FridayCore
import SwiftUI

@main struct FridayApp: App {
  var body: some Scene { WindowGroup { HomeView().tint(.indigo) } }
}

private struct HomeView: View {
  @Environment(\.scenePhase) private var phase
  @AppStorage("selectedHostID") private var selectedHostID = ""

  @State private var hosts: [Host] = []
  @State private var connections: [String: HostConnection] = [:]
  @State private var workspaces: [Workspace] = []
  @State private var allSessions: [Conversation] = []
  @State private var loading = false
  @State private var failed = false
  @State private var lastLoadedHostID = ""

  @State private var collapsedWorkspaces: Set<String> = []
  @State private var visibleSessionCounts: [String: Int] = [:]
  @State private var expandedParents: Set<String> = []
  @State private var expandedOrphans: Set<String> = []
  @State private var runningOnly = false
  @State private var showSubagents = false

  @State private var searching = false
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  @State private var adding = false
  @State private var managingHosts = false
  @State private var routingHost: HostConnection?
  @State private var removing: Host?
  @State private var vaultError = false
  @State private var createError = false
  @State private var creating = false
  @State private var revision = 0

  @State private var createdTarget:
    (connection: HostConnection, chat: Conversation, workspaceName: String)?
  @State private var showCreated = false

  private let vault = HostVault()

  private var currentHost: Host? {
    hosts.first(where: { $0.id == selectedHostID }) ?? hosts.first
  }

  private var currentConnection: HostConnection? {
    guard let currentHost else { return nil }
    return connections[currentHost.id]
  }

  private var currentState: HostOnlineState {
    currentConnection?.state ?? .checking
  }

  private var hasActiveFilter: Bool {
    runningOnly || showSubagents
  }

  private struct WorkspaceSection: Identifiable {
    let id: String
    let title: String
    let workspace: Workspace?
    let groups: ConversationGroups
    let totalCount: Int
    let hasRunning: Bool
  }

  private var sections: [WorkspaceSection] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    var assignedIDs = Set<String>()
    var result: [WorkspaceSection] = []

    for ws in workspaces {
      let wsSessions = filterSessions(allSessions, in: ws, known: workspaces)
      assignedIDs.formUnion(wsSessions.map(\.id))
      let matched = wsSessions.filter { chat in
        if runningOnly && chat.running != true { return false }
        if query.isEmpty { return true }
        return ws.displayName.localizedCaseInsensitiveContains(query)
          || ws.path.localizedCaseInsensitiveContains(query)
          || chat.label.localizedCaseInsensitiveContains(query)
          || chat.lastMessage?.text?.localizedCaseInsensitiveContains(query) == true
      }
      let grouped = partitionConversations(matched)
      if !query.isEmpty || runningOnly {
        if grouped.main.isEmpty && grouped.orphanSubagents.isEmpty {
          continue
        }
      }
      let hasRunning = matched.contains(where: { $0.running == true })
      result.append(
        WorkspaceSection(
          id: ws.id,
          title: ws.displayName,
          workspace: ws,
          groups: grouped,
          totalCount: grouped.main.count,
          hasRunning: hasRunning))
    }

    let leftovers = allSessions.filter { !assignedIDs.contains($0.id) }.filter { chat in
      if runningOnly && chat.running != true { return false }
      if query.isEmpty { return true }
      return chat.label.localizedCaseInsensitiveContains(query)
        || chat.lastMessage?.text?.localizedCaseInsensitiveContains(query) == true
    }
    if !leftovers.isEmpty {
      let grouped = partitionConversations(leftovers)
      result.append(
        WorkspaceSection(
          id: "__other__",
          title: "其他会话",
          workspace: nil,
          groups: grouped,
          totalCount: grouped.main.count,
          hasRunning: leftovers.contains(where: { $0.running == true })))
    }
    return result
  }

  var body: some View {
    NavigationStack {
      ZStack {
        Color(.systemBackground).ignoresSafeArea()

        if hosts.isEmpty {
          ContentUnavailableView {
            Label("连接第一台电脑", systemImage: "laptopcomputer.and.iphone")
          } description: {
            Text("配对后即可查看这台电脑上的工作区与会话。")
          } actions: {
            Button("添加电脑") { adding = true }
              .buttonStyle(.borderedProminent)
          }
        } else if let host = currentHost, let connection = currentConnection {
          contentList(host: host, connection: connection)
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .safeAreaInset(edge: .top, spacing: 0) {
        if !hosts.isEmpty, let host = currentHost, let connection = currentConnection {
          VStack(spacing: 6) {
            topBar(host: host, connection: connection)
            if let notice = connection.routeNotice {
              Button {
                withAnimation(.easeOut(duration: 0.16)) {
                  connection.routeNotice = nil
                }
              } label: {
                HStack(spacing: 6) {
                  Image(systemName: connection.activeEndpoint.kind.systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.indigo)
                  Text(notice)
                    .font(.caption)
                    .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlass(in: Capsule(), interactive: true, fallbackShadowOpacity: 0.06)
              }
              .buttonStyle(.plain)
              .transition(.move(edge: .top).combined(with: .opacity))
            }
          }
          .background {
            if #unavailable(iOS 26) {
              ProgressiveTopBlur()
                .ignoresSafeArea(edges: .top)
                .padding(.bottom, -18)
                .allowsHitTesting(false)
            }
          }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if !hosts.isEmpty, let host = currentHost, let connection = currentConnection {
          bottomBar(host: host, connection: connection)
        }
      }
      .navigationDestination(isPresented: $showCreated) {
        if let createdTarget {
          Transcript(
            client: createdTarget.connection.client,
            chat: createdTarget.chat,
            hostName: createdTarget.connection.host.name,
            workspaceName: createdTarget.workspaceName,
            connection: createdTarget.connection)
        }
      }
      .sheet(isPresented: $adding) {
        Pairing(existing: Set(hosts.map(\.id))) { host in
          try vault.save(host)
          hosts.append(host)
          let conn = makeConnection(for: host)
          connections[host.id] = conn
          selectedHostID = host.id
          revision += 1
        }
      }
      .sheet(isPresented: $managingHosts) {
        HostManagerSheet(
          hosts: hosts,
          connections: connections,
          selectedHostID: selectedHostID,
          onSelect: { host in
            selectedHostID = host.id
            managingHosts = false
          },
          onManageRoutes: { conn in
            managingHosts = false
            routingHost = conn
          },
          onAdd: {
            managingHosts = false
            adding = true
          },
          onRemove: { host in
            managingHosts = false
            removing = host
          },
          onRefresh: { await refreshStates() })
      }
      .sheet(item: $routingHost) { conn in
        HostRouteSheet(connection: conn)
      }
      .confirmationDialog(
        "移除这台电脑？",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        titleVisibility: .visible,
        presenting: removing
      ) { host in
        Button("从本机移除 \(host.name)", role: .destructive) {
          do {
            connections[host.id]?.stopTunnel()
            try vault.remove(host.id)
            hosts.removeAll { $0.id == host.id }
            connections[host.id] = nil
            if selectedHostID == host.id {
              selectedHostID = hosts.first?.id ?? ""
            }
            revision += 1
          } catch {
            vaultError = true
          }
        }
      } message: { _ in
        Text("只删除手机上的凭据。要撤销授权，请在电脑的移动端插件中操作。")
      }
      .alert("钥匙串访问失败", isPresented: $vaultError) { Button("重试") { loadHosts() } }
      .alert("无法确认会话是否创建，请先刷新列表", isPresented: $createError) { Button("好") {} }
      .onChange(of: phase, initial: true) { _, new in
        if new == .active {
          loadHosts()
        } else if new == .background {
          TailcatRuntime.shared.stopAll()
        }
      }
      .task(id: "\(revision)-\(phase == .active)") {
        guard phase == .active else { return }
        while !Task.isCancelled && phase == .active {
          await refreshStates()
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
      .task(id: currentHost?.id) {
        await reloadCurrentHost()
      }
    }
  }

  private func topBar(host: Host, connection: HostConnection) -> some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles")
        .font(.title3.weight(.semibold))
        .foregroundStyle(.indigo)
        .frame(width: 34, height: 34)

      Spacer(minLength: 4)

      Menu {
        Section("切换电脑") {
          ForEach(hosts) { item in
            Button {
              selectedHostID = item.id
            } label: {
              HStack {
                Text(item.name)
                if item.id == host.id {
                  Image(systemName: "checkmark")
                }
              }
            }
          }
        }
        Divider()
        Button("连接线路…", systemImage: connection.activeEndpoint.kind.systemImage) {
          routingHost = connection
        }
        Button("添加电脑…", systemImage: "plus") { adding = true }
        Button("管理电脑…", systemImage: "gearshape") { managingHosts = true }
      } label: {
        HStack(spacing: 7) {
          ZStack(alignment: .topTrailing) {
            Image(systemName: "laptopcomputer")
              .font(.subheadline)
              .foregroundStyle(.primary)
            Circle()
              .fill(currentState.color)
              .frame(width: 7, height: 7)
              .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.2))
              .offset(x: 3, y: -3)
          }
          Text(host.name)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 124, alignment: .leading)
          if currentState == .online {
            Image(systemName: connection.activeEndpoint.kind.systemImage)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(connection.activeEndpoint.kind == .lan ? .green : .secondary)
              .accessibilityLabel(connection.routeBadgeSummary)
          }
          Image(systemName: "chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .liquidGlass(in: Capsule(), interactive: true, fallbackShadowOpacity: 0.06)
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      HStack(spacing: 2) {
        Menu {
          Toggle("仅显示运行中", isOn: $runningOnly)
          Toggle("默认展开子代理", isOn: $showSubagents)
          Divider()
          Button("全部展开工作区", systemImage: "chevron.down.square") {
            collapsedWorkspaces.removeAll()
          }
          Button("全部折叠工作区", systemImage: "chevron.right.square") {
            collapsedWorkspaces = Set(sections.map(\.id))
          }
        } label: {
          Image(systemName: "line.3.horizontal.decrease")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(hasActiveFilter ? .indigo : .primary)
            .frame(width: 38, height: 38)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("筛选与显示")

        Button {
          managingHosts = true
        } label: {
          Image(systemName: "gearshape")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .frame(width: 38, height: 38)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("管理电脑与设置")
      }
      .padding(.horizontal, 4)
      .frame(height: 40)
      .liquidGlass(in: Capsule(), interactive: true, fallbackShadowOpacity: 0.06)
    }
    .padding(.horizontal, 16)
    .padding(.top, 6)
    .padding(.bottom, 10)
  }

  private func contentList(host: Host, connection: HostConnection) -> some View {
    let visibleSections = sections
    let hasQuery = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if loading && workspaces.isEmpty && allSessions.isEmpty {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
          .padding(.top, 80)
        } else if failed && workspaces.isEmpty {
          ContentUnavailableView {
            Label("无法加载工作区", systemImage: "wifi.exclamationmark")
          } description: {
            Text("请检查 \(host.name) 是否在线。")
          } actions: {
            Button("重试") { Task { await reloadCurrentHost() } }
          }
          .padding(.top, 60)
        } else if visibleSections.isEmpty {
          if hasQuery {
            ContentUnavailableView.search(text: search)
              .padding(.top, 60)
          } else if runningOnly {
            ContentUnavailableView {
              Label("暂无运行中的会话", systemImage: "bolt.slash")
            } actions: {
              Button("显示全部") { runningOnly = false }
            }
            .padding(.top, 60)
          } else {
            ContentUnavailableView("暂无工作区", systemImage: "folder")
              .padding(.top, 60)
          }
        } else {
          ForEach(Array(visibleSections.enumerated()), id: \.element.id) { index, section in
            let isCollapsed = !hasQuery && collapsedWorkspaces.contains(section.id)
            workspaceSectionView(
              host: host, connection: connection, section: section, isCollapsed: isCollapsed,
              hasQuery: hasQuery)
              .padding(.top, index == 0 ? 4 : 20)
          }
        }

        Color.clear.frame(height: 18)
      }
      .padding(.horizontal, 16)
    }
    .scrollDismissesKeyboard(.interactively)
    .refreshable {
      let task = Task { @MainActor in
        await reloadCurrentHost(resetFoldState: true)
      }
      await task.value
    }
    .modifier(SoftScrollEdge(edges: .vertical))
  }

  @ViewBuilder
  private func workspaceSectionView(
    host: Host, connection: HostConnection, section: WorkspaceSection, isCollapsed: Bool,
    hasQuery: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeOut(duration: 0.16)) {
          if collapsedWorkspaces.contains(section.id) {
            collapsedWorkspaces.remove(section.id)
          } else {
            collapsedWorkspaces.insert(section.id)
          }
        }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "folder")
            .font(.footnote)
            .foregroundStyle(.secondary)
          Text(section.title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          if section.hasRunning && isCollapsed {
            Circle().fill(.green).frame(width: 6, height: 6)
          }
          if isCollapsed && section.totalCount > 0 {
            Text("\(section.totalCount)")
              .font(.caption2)
              .foregroundStyle(.tertiary)
          }
          Spacer(minLength: 8)
          Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if !isCollapsed {
        if section.groups.main.isEmpty && section.groups.orphanSubagents.isEmpty {
          Text("暂无会话")
            .font(.footnote)
            .foregroundStyle(.tertiary)
            .padding(.leading, 22)
            .padding(.vertical, 8)
        } else {
          let pagingKey = "\(host.id)::\(section.id)"
          let page = WorkspaceSessionPaging.visibleSlice(
            of: section.groups.main,
            expandedCount: visibleSessionCounts[pagingKey],
            bypass: hasQuery || runningOnly)
          ForEach(page.visible) { chat in
            let children = section.groups.childrenByParent[chat.id] ?? []
            VStack(alignment: .leading, spacing: 0) {
              NavigationLink {
                Transcript(
                  client: connection.client,
                  chat: chat,
                  hostName: host.name,
                  workspaceName: section.title,
                  connection: connection)
              } label: {
                CompactConversationRow(chat: chat)
              }
              .buttonStyle(.plain)

              if !children.isEmpty {
                let showKids = showSubagents || hasQuery || expandedParents.contains(chat.id)
                Button {
                  withAnimation(.easeOut(duration: 0.16)) {
                    if expandedParents.contains(chat.id) {
                      expandedParents.remove(chat.id)
                    } else {
                      expandedParents.insert(chat.id)
                    }
                  }
                } label: {
                  HStack(spacing: 5) {
                    Image(systemName: showKids ? "chevron.down" : "chevron.right")
                      .font(.system(size: 9, weight: .semibold))
                    if children.contains(where: { $0.running == true }) {
                      Circle().fill(.green).frame(width: 5, height: 5)
                    }
                    Text("\(children.count) 个子代理")
                      .font(.caption)
                  }
                  .foregroundStyle(.secondary)
                  .padding(.leading, 18)
                  .padding(.vertical, 4)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showKids {
                  ForEach(children) { child in
                    NavigationLink {
                      Transcript(
                        client: connection.client,
                        chat: child,
                        hostName: host.name,
                        workspaceName: section.title,
                        connection: connection)
                    } label: {
                      CompactSubagentRow(chat: child)
                    }
                    .buttonStyle(.plain)
                  }
                }
              }
            }
          }

          if page.remaining > 0 {
            Button {
              withAnimation(.easeOut(duration: 0.16)) {
                visibleSessionCounts[pagingKey] = WorkspaceSessionPaging.nextExpandedCount(
                  current: visibleSessionCounts[pagingKey], total: section.groups.main.count)
              }
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                  .font(.caption2.weight(.semibold))
                  .foregroundStyle(.tertiary)
                Text("展示更多")
                  .font(.subheadline)
                  .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("还有 \(page.remaining) 个")
                  .font(.footnote)
                  .foregroundStyle(.tertiary)
                  .monospacedDigit()
                  .fixedSize()
              }
              .padding(.leading, 18)
              .padding(.vertical, 8)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }

          if !section.groups.orphanSubagents.isEmpty {
            let showOrphans = showSubagents || hasQuery || expandedOrphans.contains(section.id)
            Button {
              withAnimation(.easeOut(duration: 0.16)) {
                if expandedOrphans.contains(section.id) {
                  expandedOrphans.remove(section.id)
                } else {
                  expandedOrphans.insert(section.id)
                }
              }
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
                if section.groups.orphanSubagents.contains(where: { $0.running == true }) {
                  Circle().fill(.green).frame(width: 5, height: 5)
                }
                Text("子代理记录（\(section.groups.orphanSubagents.count)）")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: showOrphans ? "chevron.down" : "chevron.right")
                  .font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(.tertiary)
              }
              .padding(.leading, 18)
              .padding(.vertical, 6)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showOrphans {
              ForEach(section.groups.orphanSubagents) { child in
                NavigationLink {
                  Transcript(
                    client: connection.client,
                    chat: child,
                    hostName: host.name,
                    workspaceName: section.title,
                    connection: connection)
                } label: {
                  CompactSubagentRow(chat: child)
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
      }
    }
  }

  private func bottomBar(host: Host, connection: HostConnection) -> some View {
    AdaptiveGlassContainer(spacing: 10) {
      HStack(spacing: 10) {
        if searching {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .font(.subheadline)
              .foregroundStyle(.secondary)
            TextField("搜索工作区或会话", text: $search)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .focused($searchFocused)
            if !search.isEmpty {
              Button {
                search = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .font(.subheadline)
                  .foregroundStyle(.tertiary)
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, 16)
          .frame(height: 46)
          .liquidGlass(in: Capsule(), interactive: true, fallbackShadowOpacity: 0.09)

          Button {
            withAnimation(.easeOut(duration: 0.18)) {
              search = ""
              searchFocused = false
              searching = false
            }
          } label: {
            Image(systemName: "xmark")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .frame(width: 46, height: 46)
              .liquidGlass(in: Circle(), interactive: true, fallbackShadowOpacity: 0.09)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("取消搜索")
        } else {
          newSessionControl(host: host, connection: connection)

          Button {
            withAnimation(.easeOut(duration: 0.18)) {
              searching = true
              searchFocused = true
            }
          } label: {
            Image(systemName: "magnifyingglass")
              .font(.body.weight(.medium))
              .foregroundStyle(.primary)
              .frame(width: 46, height: 46)
              .liquidGlass(in: Circle(), interactive: true, fallbackShadowOpacity: 0.09)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("搜索工作区或会话")
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
    .padding(.bottom, 10)
  }

  @ViewBuilder
  private func newSessionControl(host: Host, connection: HostConnection) -> some View {
    let label = HStack(spacing: 8) {
      if creating {
        ProgressView().controlSize(.small)
      } else {
        Image(systemName: "plus")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
      }
      Text("在 \(host.name) 新建…")
        .font(.subheadline)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 18)
    .frame(height: 46)
    .liquidGlass(in: Capsule(), interactive: true, fallbackShadowOpacity: 0.09)

    if workspaces.count == 1, let only = workspaces.first {
      Button {
        createSession(connection: connection, in: only)
      } label: {
        label
      }
      .buttonStyle(.plain)
      .disabled(creating)
    } else if workspaces.count > 1 {
      Menu {
        Section("选择工作区") {
          ForEach(workspaces) { ws in
            Button(ws.displayName, systemImage: "folder") {
              createSession(connection: connection, in: ws)
            }
          }
        }
      } label: {
        label
      }
      .buttonStyle(.plain)
      .disabled(creating)
    } else {
      Button {
        Task { await reloadCurrentHost() }
      } label: {
        label
      }
      .buttonStyle(.plain)
      .disabled(true)
      .opacity(0.6)
    }
  }

  private func createSession(connection: HostConnection, in workspace: Workspace) {
    guard !creating else { return }
    creating = true
    Task {
      defer { creating = false }
      let attemptEndpoint = connection.activeEndpoint
      do {
        let chat = try await connection.client.create(in: workspace)
        createdTarget = (connection: connection, chat: chat, workspaceName: workspace.displayName)
        showCreated = true
      } catch {
        await connection.noteFailure(error, failedEndpoint: attemptEndpoint)
        createError = true
      }
    }
  }

  private func makeConnection(for host: Host) -> HostConnection {
    let conn = HostConnection(host: host)
    conn.onHostUpdated = { updated in
      if let idx = hosts.firstIndex(where: { $0.id == updated.id }) {
        hosts[idx] = updated
      }
      try? vault.save(updated)
    }
    return conn
  }

  private func loadHosts() {
    do {
      hosts = try vault.load()
      let liveIDs = Set(hosts.map(\.id))
      connections = connections.filter { liveIDs.contains($0.key) }
      for host in hosts {
        if let existing = connections[host.id] {
          existing.syncHost(host)
        } else {
          connections[host.id] = makeConnection(for: host)
        }
      }
      if selectedHostID.isEmpty || !hosts.contains(where: { $0.id == selectedHostID }) {
        selectedHostID = hosts.first?.id ?? ""
      }
      revision += 1
    } catch {
      vaultError = true
    }
  }

  private func refreshStates() async {
    let targets = Array(connections.values)
    await withTaskGroup(of: Void.self) { group in
      for conn in targets {
        group.addTask {
          await conn.probeAll(notifySwitch: conn.id == selectedHostID)
        }
      }
    }
  }

  private func resetExpandedLists() {
    visibleSessionCounts.removeAll()
    expandedParents.removeAll()
    expandedOrphans.removeAll()
  }

  private func reloadCurrentHost(resetFoldState: Bool = false) async {
    guard let host = currentHost, let connection = currentConnection, !Task.isCancelled else {
      return
    }
    if resetFoldState {
      resetExpandedLists()
    }
    if lastLoadedHostID != host.id {
      workspaces = []
      allSessions = []
      resetExpandedLists()
      failed = false
      lastLoadedHostID = host.id
    }
    loading = true
    defer { loading = false }
    await connection.probeAll(notifySwitch: true)
    guard !Task.isCancelled, currentHost?.id == host.id else { return }
    do {
      async let wsTask = connection.performRead { try await $0.workspaces() }
      async let sessionsTask = connection.performRead { try await $0.allSessions() }
      let (loadedWorkspaces, loadedSessions) = try await (wsTask, sessionsTask)
      guard !Task.isCancelled, currentHost?.id == host.id else { return }
      workspaces = loadedWorkspaces
      allSessions = loadedSessions
      failed = false
    } catch RelayError.http(let code) where code == 401 || code == 403 {
      failed = true
    } catch {
      if !Task.isCancelled {
        failed = true
      }
    }
  }
}

private struct CompactConversationRow: View {
  let chat: Conversation

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      if chat.running == true {
        Circle()
          .fill(.green)
          .frame(width: 7, height: 7)
          .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }
      }
      Text(chat.label)
        .font(.body)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 8)
      if let time = chat.updatedAt {
        Text(compactRelativeTime(time))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .fixedSize()
      }
    }
    .padding(.leading, 18)
    .padding(.vertical, 9)
    .contentShape(Rectangle())
  }
}

private struct CompactSubagentRow: View {
  let chat: Conversation

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if chat.running == true {
        Circle()
          .fill(.green)
          .frame(width: 6, height: 6)
      }
      Text("子代理")
        .font(.caption2.weight(.medium))
        .foregroundStyle(.indigo)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Color.indigo.opacity(0.1), in: Capsule())
        .fixedSize()
      Text(chat.label)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Text(chat.shortID)
        .font(.caption2.monospaced())
        .foregroundStyle(.tertiary)
        .fixedSize()
      Spacer(minLength: 6)
      if let time = chat.updatedAt {
        Text(compactRelativeTime(time))
          .font(.caption)
          .foregroundStyle(.tertiary)
          .monospacedDigit()
          .fixedSize()
      }
    }
    .padding(.leading, 28)
    .padding(.vertical, 6)
    .contentShape(Rectangle())
  }
}

private struct HostManagerSheet: View {
  let hosts: [Host]
  let connections: [String: HostConnection]
  let selectedHostID: String
  let onSelect: (Host) -> Void
  let onManageRoutes: (HostConnection) -> Void
  let onAdd: () -> Void
  let onRemove: (Host) -> Void
  let onRefresh: () async -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        ForEach(Array(hosts.enumerated()), id: \.element.id) { index, host in
          let conn = connections[host.id]
          let state = conn?.state ?? .checking
          Section {
            Button {
              onSelect(host)
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "laptopcomputer")
                  .font(.title3)
                  .foregroundStyle(.indigo)
                  .frame(width: 38, height: 38)
                  .background(.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                  HStack(spacing: 6) {
                    Text(host.name)
                      .font(.headline)
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                      .truncationMode(.tail)
                    if host.id == selectedHostID {
                      Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.indigo)
                        .fixedSize()
                    }
                  }
                  Text(conn?.activeEndpoint.hostDisplay ?? host.address)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                  Circle().fill(state.color).frame(width: 7, height: 7)
                  Text(state.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .fixedSize()
              }
              .padding(.vertical, 3)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .swipeActions(edge: .trailing) {
              Button("移除", role: .destructive) { onRemove(host) }
            }

            if let conn {
              NavigationLink {
                HostRouteForm(connection: conn)
              } label: {
                HStack(spacing: 10) {
                  Image(systemName: conn.activeEndpoint.kind.systemImage)
                    .font(.subheadline)
                    .foregroundStyle(
                      conn.state == .online && conn.activeEndpoint.kind == .lan
                        ? Color.green : Color.secondary
                    )
                    .frame(width: 24)
                  Text("连接线路")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Spacer(minLength: 8)
                  HStack(spacing: 4) {
                    Text(conn.routeBadgeSummary)
                    if let ms = conn.activeLatencyMs {
                      Text("· \(ms) ms")
                        .monospacedDigit()
                    }
                  }
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .fixedSize()
                }
              }
            }
          } header: {
            if index == 0 {
              Text("已配对的电脑 · \(hosts.count)")
            }
          }
        }
        Section {
          Button("添加新电脑", systemImage: "plus", action: onAdd)
        }
      }
      .navigationTitle("电脑与设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("完成") { dismiss() }
        }
      }
      .refreshable {
        await onRefresh()
      }
    }
  }
}

struct SoftScrollEdge: ViewModifier {
  var edges: Edge.Set = .top
  func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content.scrollEdgeEffectStyle(.soft, for: edges)
    } else {
      content
    }
  }
}

struct AdaptiveGlassContainer<Content: View>: View {
  var spacing: CGFloat = 10
  @ViewBuilder var content: () -> Content

  var body: some View {
    if #available(iOS 26, *) {
      GlassEffectContainer(spacing: spacing) {
        content()
      }
    } else {
      content()
    }
  }
}

extension View {
  /// Applies native iOS 26 Liquid Glass, with a matching material fallback on iOS 17–25.
  @ViewBuilder
  func liquidGlass<S: Shape>(
    in shape: S,
    interactive: Bool = false,
    tint: Color? = nil,
    fallbackShadowOpacity: Double = 0.08
  ) -> some View {
    if #available(iOS 26, *) {
      let base = Glass.regular
      let tinted = tint.map { base.tint($0) } ?? base
      let resolved = interactive ? tinted.interactive() : tinted
      self.glassEffect(resolved, in: shape)
    } else {
      self
        .background {
          if let tint {
            shape.fill(tint.opacity(0.11))
          }
        }
        .background(.regularMaterial, in: shape)
        .overlay(
          shape.stroke(
            (tint ?? Color(.separator)).opacity(tint == nil ? 0.32 : 0.28),
            lineWidth: tint == nil ? 0.75 : 1)
        )
        .shadow(color: .black.opacity(fallbackShadowOpacity), radius: 12, y: 3)
    }
  }
}

/// Seamless frosted top blur fading from full chrome blur under the status bar
/// down to transparent below the navigation bar, supporting light and dark modes.
struct ProgressiveTopBlur: UIViewRepresentable {
  func makeUIView(context: Context) -> ProgressiveTopBlurView { ProgressiveTopBlurView() }
  func updateUIView(_ uiView: ProgressiveTopBlurView, context: Context) {}
}

final class ProgressiveTopBlurView: UIView {
  private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
  private let gradMask = CAGradientLayer()
  private let wash = CAGradientLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    blur.isUserInteractionEnabled = false
    addSubview(blur)
    gradMask.colors = [
      UIColor.black.cgColor,
      UIColor.black.withAlphaComponent(0.98).cgColor,
      UIColor.black.withAlphaComponent(0.80).cgColor,
      UIColor.black.withAlphaComponent(0.38).cgColor,
      UIColor.clear.cgColor,
    ]
    gradMask.locations = [0.0, 0.48, 0.68, 0.84, 1.0]
    layer.mask = gradMask
    layer.addSublayer(wash)
    updateWashColors()
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
      self.updateWashColors()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    blur.frame = bounds
    gradMask.frame = bounds
    wash.frame = bounds
  }

  private func updateWashColors() {
    let bg = UIColor.systemBackground
    wash.colors = [
      bg.withAlphaComponent(0.78).cgColor,
      bg.withAlphaComponent(0.62).cgColor,
      bg.withAlphaComponent(0.34).cgColor,
      bg.withAlphaComponent(0.0).cgColor,
    ]
    wash.locations = [0.0, 0.46, 0.72, 1.0]
  }
}
