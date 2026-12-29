import FridayCore
import SwiftUI

struct HostRouteSheet: View {
  let connection: HostConnection
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      HostRouteForm(connection: connection)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("完成") { dismiss() }
          }
        }
    }
  }
}

struct HostRouteForm: View {
  let connection: HostConnection
  @State private var addingAddress = false
  @State private var manualInput = ""
  @State private var manualError: String?

  private var autoModeBinding: Binding<Bool> {
    Binding(
      get: { connection.mode == .auto },
      set: { isAuto in
        if isAuto {
          connection.setMode(.auto)
        } else {
          connection.setMode(.pinned(connection.activeEndpoint.url))
        }
      })
  }

  var body: some View {
    Form {
      Section("当前连接") {
        HStack(spacing: 12) {
          Image(systemName: connection.activeEndpoint.kind.systemImage)
            .font(.title3)
            .foregroundStyle(connection.state.color == .green ? .indigo : connection.state.color)
            .frame(width: 40, height: 40)
            .background(
              (connection.state.color == .green ? Color.indigo : connection.state.color).opacity(0.12),
              in: RoundedRectangle(cornerRadius: 10))
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Text(connection.activeEndpoint.kind.label)
                .font(.headline)
                .lineLimit(1)
              Text(connection.isPinned ? "已固定" : "自动")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .fixedSize()
            }
            Text(connection.activeEndpoint.hostDisplay)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 8)
          VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 5) {
              Circle().fill(connection.state.color).frame(width: 7, height: 7)
              Text(connection.state.rawValue)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let ms = connection.activeLatencyMs {
              Text("\(ms) ms")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            }
          }
          .fixedSize()
        }
        .padding(.vertical, 2)
      }

      Section {
        Toggle("自动选路", isOn: autoModeBinding)
      } header: {
        Text("选路策略")
      } footer: {
        if connection.mode == .auto {
          Text("优先使用局域网与直连，不通或切到外网时自动回退中转；回到同一 Wi-Fi 后自动切回。")
        } else {
          Text("已固定当前线路，不会在断开时自动切换。如需自动回退请重新打开「自动选路」。")
        }
      }

      Section {
        ForEach(connection.orderedProbes) { probe in
          routeRow(probe)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              if connection.candidates.count > 1, probe.endpoint.kind != .tunnel {
                Button("移除", role: .destructive) {
                  connection.removeEndpoint(probe.endpoint)
                }
              }
            }
        }
      } header: {
        HStack {
          Text("候选线路 · \(connection.candidates.count)")
          Spacer()
          if connection.isProbing {
            ProgressView().controlSize(.mini)
          }
        }
      } footer: {
        Text("轻点任意线路即可固定使用该地址。")
      }

      Section {
        if connection.host.tailcatAddress == nil {
          Button {
            Task { await connection.enrollTunnelIfNeeded() }
          } label: {
            Label("开通直连隧道（Tailcat）", systemImage: "bolt.shield")
          }
        }
        Button {
          Task { await connection.probeAll(notifySwitch: false) }
        } label: {
          Label(connection.isProbing ? "正在测速…" : "重新测速", systemImage: "speedometer")
        }
        .disabled(connection.isProbing)

        Button {
          manualInput = ""
          manualError = nil
          addingAddress = true
        } label: {
          Label("添加备用地址", systemImage: "plus")
        }
      } header: {
        Text("操作")
      } footer: {
        if let tunnelError = connection.tunnelError {
          Text(tunnelError)
        }
      }
    }
    .navigationTitle("\(connection.host.name) · 线路")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable {
      await connection.probeAll(notifySwitch: false)
    }
    .task {
      await connection.probeAll(notifySwitch: false)
    }
      .alert("添加备用地址", isPresented: $addingAddress) {
      TextField("https://... 或局域网 http://...", text: $manualInput)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
      Button("取消", role: .cancel) {}
      Button("添加") {
        if connection.addManualEndpoint(manualInput) == nil {
          manualError = "请输入有效的 HTTPS 地址，或局域网 / .local / Tailscale 的 HTTP 地址。"
        }
      }
    } message: {
      Text("仅支持 HTTPS，或局域网 / .local 内的 HTTP 地址。")
    }
    .alert(
      "地址无效",
      isPresented: Binding(get: { manualError != nil }, set: { if !$0 { manualError = nil } })
    ) {
      Button("好") {}
    } message: {
      if let manualError { Text(manualError) }
    }
  }

  private func routeRow(_ probe: RouteProbe) -> some View {
    let ep = probe.endpoint
    let isActive = ep.id == connection.activeEndpoint.id
    let isPinnedHere: Bool = {
      if case .pinned(let pinnedURL) = connection.mode {
        return RouteClassifier.normalizeBaseURL(pinnedURL) == ep.url
      }
      return false
    }()

    return Button {
      withAnimation(.easeOut(duration: 0.16)) {
        connection.setMode(.pinned(ep.url))
      }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: ep.kind.systemImage)
          .font(.subheadline)
          .foregroundStyle(isActive ? .indigo : .secondary)
          .frame(width: 30, height: 30)
          .background(
            (isActive ? Color.indigo : Color.secondary).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 8))
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(ep.kind.label)
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.primary)
              .lineLimit(1)
            if isActive {
              Text("当前")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.indigo)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.indigo.opacity(0.1), in: Capsule())
                .fixedSize()
            }
            if isPinnedHere {
              Text("固定")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color(.tertiarySystemFill), in: Capsule())
                .fixedSize()
            }
          }
          Text(
            ep.kind == .tunnel
              ? (connection.tunnelStatus.map { "Tailcat · \($0.path.label)" } ?? ep.hostDisplay)
              : ep.hostDisplay
          )
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
        }
        Spacer(minLength: 8)
        reachabilityView(probe.reachability)
          .fixedSize()
        if isPinnedHere || (connection.mode == .auto && isActive) {
          Image(systemName: "checkmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.indigo)
        }
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func reachabilityView(_ reachability: RouteReachability) -> some View {
    switch reachability {
    case .unknown:
      Text("—").font(.caption).foregroundStyle(.tertiary)
    case .checking:
      ProgressView().controlSize(.mini)
    case .online(let ms):
      Text("\(ms) ms")
        .font(.caption.monospacedDigit())
        .foregroundStyle(.green)
    case .authError:
      Text("需重配")
        .font(.caption)
        .foregroundStyle(.orange)
    case .offline:
      Text("不可用")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }
}
