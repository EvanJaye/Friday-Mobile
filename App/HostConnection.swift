import FridayCore
import SwiftUI

enum HostOnlineState: String {
  case online = "在线"
  case offline = "无法连接"
  case checking = "检查中"
  case expired = "请重新配对"

  var color: Color {
    switch self {
    case .online: .green
    case .expired: .orange
    default: .secondary
    }
  }
}

@Observable @MainActor
final class HostConnection: Identifiable {
  let id: String
  private(set) var host: Host
  private(set) var activeEndpoint: RouteEndpoint
  private(set) var probes: [String: RouteProbe] = [:]
  private(set) var isProbing = false
  private(set) var tunnelStatus: TailcatTunnelStatus?
  private(set) var tunnelError: String?
  var routeNotice: String?
  var onHostUpdated: ((Host) -> Void)?

  private var inFlightProbe: Task<Void, Never>?
  private var noticeClearTask: Task<Void, Never>?
  private var enrollingTunnel = false

  init(host: Host) {
    self.id = host.id
    self.host = host
    let candidates = host.endpoints
    if case .pinned(let pinnedURL) = host.selectionMode,
      let hit = candidates.first(where: { $0.url == RouteClassifier.normalizeBaseURL(pinnedURL) })
    {
      self.activeEndpoint = hit
    } else if let first = candidates.first {
      self.activeEndpoint = first
    } else {
      self.activeEndpoint = RouteEndpoint(
        url: RouteClassifier.normalizeBaseURL(host.client.requestBaseURL), kind: .relay)
    }
  }

  var mode: RouteSelectionMode { host.selectionMode }
  var isPinned: Bool {
    if case .pinned = mode { return true }
    return false
  }
  var candidates: [RouteEndpoint] { host.endpoints }
  var client: MobileClient { client(for: activeEndpoint) }

  func client(for endpoint: RouteEndpoint) -> MobileClient {
    if endpoint.kind == .tunnel, let port = TailcatRuntime.shared.localPort(for: host.id) {
      return host.client(forLocalTunnelPort: port)
    }
    return host.client(for: endpoint)
  }

  var orderedProbes: [RouteProbe] {
    candidates.map { ep in
      probes[ep.id] ?? RouteProbe(endpoint: ep, reachability: .unknown, checkedAt: nil)
    }
  }

  var activeProbe: RouteProbe? {
    probes[activeEndpoint.id]
  }

  var activeLatencyMs: Int? {
    activeProbe?.reachability.latencyMs
  }

  var state: HostOnlineState {
    if let probe = probes[activeEndpoint.id] {
      switch probe.reachability {
      case .online: return .online
      case .authError: return .expired
      case .checking: return .checking
      case .offline:
        if mode == .auto {
          if probes.values.contains(where: { $0.reachability.isOnline }) {
            return .online
          }
          if probes.values.contains(where: { $0.reachability == .authError }) {
            return .expired
          }
        }
        return .offline
      case .unknown: return .checking
      }
    }
    return isProbing ? .checking : .checking
  }

  var routeBadgeSummary: String {
    switch state {
    case .online:
      if isPinned {
        return "\(activeEndpoint.kind.label) · 固定"
      }
      return activeEndpoint.kind.label
    case .checking:
      return "检查中"
    case .expired:
      return "请重新配对"
    case .offline:
      return "无法连接"
    }
  }

  func syncHost(_ updated: Host) {
    let oldCandidates = host.endpoints
    host = updated
    let newCandidates = updated.endpoints
    if newCandidates != oldCandidates {
      if !newCandidates.contains(where: { $0.id == activeEndpoint.id }),
        let first = newCandidates.first
      {
        activeEndpoint = first
      }
    }
    if case .pinned(let pinnedURL) = updated.selectionMode,
      let hit = newCandidates.first(where: { $0.url == RouteClassifier.normalizeBaseURL(pinnedURL) })
    {
      activeEndpoint = hit
    }
  }

  /// Runs a single-flight probe across all candidate endpoints, merges discovered routes, and updates `activeEndpoint`.
  func probeAll(notifySwitch: Bool = true) async {
    if let existing = inFlightProbe {
      await existing.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.runProbePass(notifySwitch: notifySwitch)
    }
    inFlightProbe = task
    await task.value
    inFlightProbe = nil
  }

  func stopTunnel() {
    TailcatRuntime.shared.stopProxy(for: host.id)
    tunnelStatus = nil
  }

  private func ensureTunnelProxy() -> Int? {
    guard let addr = host.tailcatAddress, let port = host.tailcatPort,
      TailcatIdentity.isValidAddress(addr), port > 0
    else { return nil }
    return TailcatRuntime.shared.ensureProxy(for: host.id, serverAddress: addr, remotePort: port)
  }

  private func runProbePass(notifySwitch: Bool) async {
    isProbing = true
    defer { isProbing = false }

    let targets = host.endpoints
    for ep in targets {
      if probes[ep.id] == nil {
        probes[ep.id] = RouteProbe(endpoint: ep, reachability: .checking, checkedAt: nil)
      }
    }

    let localTunnelPort = ensureTunnelProxy()

    struct ProbeOutcome: Sendable {
      let endpoint: RouteEndpoint
      let reachability: RouteReachability
      let discovered: [RouteEndpoint]
      let checkedAt: Date
    }

    let snapshotHost = host
    var discoveredAll: [RouteEndpoint] = []

    let outcomes: [ProbeOutcome] = await withTaskGroup(of: ProbeOutcome.self) { group in
      for ep in targets {
        group.addTask {
          let started = ContinuousClock.now
          let client: MobileClient
          if ep.kind == .tunnel {
            guard let localTunnelPort else {
              return ProbeOutcome(
                endpoint: ep, reachability: .offline, discovered: [], checkedAt: Date())
            }
            client = snapshotHost.client(forLocalTunnelPort: localTunnelPort)
          } else {
            client = snapshotHost.client(for: ep)
          }
          do {
            let status = try await client.fetchStatus(timeout: ep.kind.probeTimeout)
            let elapsed = ContinuousClock.now - started
            let ms = max(
              1,
              Int(
                elapsed.components.seconds * 1000
                  + elapsed.components.attoseconds / 1_000_000_000_000_000))
            return ProbeOutcome(
              endpoint: ep,
              reachability: .online(latencyMs: ms),
              discovered: status.discoveredEndpoints,
              checkedAt: Date())
          } catch RelayError.http(let code) where code == 401 || code == 403 {
            return ProbeOutcome(
              endpoint: ep, reachability: .authError, discovered: [], checkedAt: Date())
          } catch {
            return ProbeOutcome(
              endpoint: ep, reachability: .offline, discovered: [], checkedAt: Date())
          }
        }
      }
      var list: [ProbeOutcome] = []
      for await outcome in group {
        list.append(outcome)
      }
      return list
    }

    guard !Task.isCancelled else { return }

    var reachabilityMap: [String: RouteReachability] = [:]
    for outcome in outcomes {
      probes[outcome.endpoint.id] = RouteProbe(
        endpoint: outcome.endpoint,
        reachability: outcome.reachability,
        checkedAt: outcome.checkedAt)
      reachabilityMap[outcome.endpoint.id] = outcome.reachability
      discoveredAll.append(contentsOf: outcome.discovered)
    }

    // Refresh tailcat direct-vs-DERP path detail asynchronously when the tunnel is active/online.
    if let tunnelEP = host.tunnelEndpoint, probes[tunnelEP.id]?.reachability.isOnline == true {
      Task { @MainActor [weak self] in
        guard let self else { return }
        if let info = await TailcatRuntime.shared.refreshStatus(for: self.host.id) {
          self.tunnelStatus = info
        }
      }
    }

    // Merge newly discovered endpoints from /status so dynamic LAN IPs / relay changes stay current.
    if !discoveredAll.isEmpty {
      let merged = RouteClassifier.mergeEndpoints(existing: host.endpoints, discovered: discoveredAll)
      if merged != host.endpoints {
        let updated = host.updatingRoutes(merged)
        host = updated
        onHostUpdated?(updated)
      }
    }

    let previous = activeEndpoint
    let previousOnline = probes[previous.id]?.reachability.isOnline == true
    if let chosen = RouteSelector.select(
      candidates: host.endpoints,
      probes: reachabilityMap,
      mode: host.selectionMode,
      current: activeEndpoint)
    {
      activeEndpoint = chosen
      if notifySwitch, host.selectionMode == .auto, chosen.id != previous.id,
        probes[chosen.id]?.reachability.isOnline == true
      {
        if !previousOnline {
          showNotice("已自动切换到\(chosen.kind.label)（\(previous.kind.label)不可用）")
        } else if chosen.kind.priority < previous.kind.priority {
          showNotice("已自动切回\(chosen.kind.label)")
        } else {
          showNotice("已切换到更快的\(chosen.kind.label)")
        }
      }
    }

    // Auto-enroll the embedded tailcat tunnel once we have any online route.
    if host.tailcatAddress == nil,
      let working = outcomes.first(where: { $0.endpoint.kind != .tunnel && $0.reachability.isOnline })
    {
      Task { @MainActor [weak self] in
        await self?.enrollTunnelIfNeeded(via: working.endpoint)
      }
    }
  }

  func enrollTunnelIfNeeded(via endpoint: RouteEndpoint? = nil) async {
    guard host.tailcatAddress == nil, !enrollingTunnel else { return }
    let viaEndpoint =
      endpoint
      ?? (probes[activeEndpoint.id]?.reachability.isOnline == true && activeEndpoint.kind != .tunnel
        ? activeEndpoint : nil)
      ?? host.endpoints.first(where: { $0.kind != .tunnel && probes[$0.id]?.reachability.isOnline == true })
    guard let viaEndpoint else { return }
    guard let keyPair = TailcatRuntime.shared.loadOrCreateKeyPair() else {
      tunnelError = "无法创建隧道密钥"
      return
    }
    enrollingTunnel = true
    tunnelError = nil
    defer { enrollingTunnel = false }
    do {
      let enrollment = try await host.client(for: viaEndpoint).enrollTunnel(
        publicKey: keyPair.publicKey)
      let updated = host.updatingTailcat(address: enrollment.address, port: enrollment.port)
      host = updated
      onHostUpdated?(updated)
      await probeAll(notifySwitch: true)
    } catch RelayError.http(503) {
      tunnelError = "电脑端直连隧道暂不可用"
    } catch {
      tunnelError = "直连隧道开通失败，稍后重试"
    }
  }

  /// Executes an idempotent read operation on the active route, retrying once on a failover route if eligible.
  func performRead<T>(_ operation: (MobileClient) async throws -> T) async throws -> T {
    let attempted = activeEndpoint
    do {
      return try await operation(client(for: attempted))
    } catch {
      guard host.selectionMode == .auto,
        host.endpoints.count > 1,
        RouteSelector.shouldFailover(for: error)
      else {
        throw error
      }
      probes[attempted.id] = RouteProbe(
        endpoint: attempted, reachability: .offline, checkedAt: Date())
      await probeAll(notifySwitch: true)
      guard activeEndpoint.id != attempted.id,
        probes[activeEndpoint.id]?.reachability.isOnline == true
      else {
        throw error
      }
      return try await operation(client(for: activeEndpoint))
    }
  }

  /// Marks the failing endpoint offline and triggers a failover probe without retrying non-idempotent mutations.
  func noteFailure(_ error: Error, failedEndpoint: RouteEndpoint) async {
    guard RouteSelector.shouldFailover(for: error) else { return }
    probes[failedEndpoint.id] = RouteProbe(
      endpoint: failedEndpoint, reachability: .offline, checkedAt: Date())
    if host.selectionMode == .auto && host.endpoints.count > 1 {
      await probeAll(notifySwitch: true)
    }
  }

  func setMode(_ newMode: RouteSelectionMode) {
    let updated = host.updatingRoutes(host.endpoints, mode: newMode)
    host = updated
    if case .pinned(let pinnedURL) = newMode,
      let hit = updated.endpoints.first(where: {
        $0.url == RouteClassifier.normalizeBaseURL(pinnedURL)
      })
    {
      activeEndpoint = hit
      routeNotice = nil
    }
    onHostUpdated?(updated)
    if newMode == .auto {
      Task { await probeAll(notifySwitch: true) }
    }
  }

  @discardableResult
  func addManualEndpoint(_ raw: String) -> RouteEndpoint? {
    guard let validated = RouteClassifier.validateCandidate(raw, kind: .custom) else {
      return nil
    }
    let merged = RouteClassifier.mergeEndpoints(existing: host.endpoints, discovered: [validated])
    let updated = host.updatingRoutes(merged)
    host = updated
    onHostUpdated?(updated)
    Task { await probeAll(notifySwitch: false) }
    return validated
  }

  func removeEndpoint(_ endpoint: RouteEndpoint) {
    guard host.endpoints.count > 1 else { return }
    let remaining = host.endpoints.filter { $0.id != endpoint.id }
    if endpoint.kind == .tunnel {
      stopTunnel()
    }
    let nextMode: RouteSelectionMode
    if case .pinned(let pinnedURL) = host.selectionMode,
      RouteClassifier.normalizeBaseURL(pinnedURL) == endpoint.url
    {
      nextMode = .auto
    } else {
      nextMode = host.selectionMode
    }
    let updated = host.updatingRoutes(remaining, mode: nextMode)
    host = updated
    probes[endpoint.id] = nil
    if activeEndpoint.id == endpoint.id, let first = updated.endpoints.first {
      activeEndpoint = first
    }
    onHostUpdated?(updated)
    Task { await probeAll(notifySwitch: false) }
  }

  private func showNotice(_ text: String) {
    noticeClearTask?.cancel()
    withAnimation(.easeOut(duration: 0.2)) {
      routeNotice = text
    }
    noticeClearTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(3.5))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.25)) {
        self?.routeNotice = nil
      }
    }
  }
}
