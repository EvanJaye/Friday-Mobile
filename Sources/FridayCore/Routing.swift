import Foundation

public enum RouteKind: String, Codable, Sendable, CaseIterable {
  case lan
  case direct
  case tunnel
  case overlay
  case relay
  case cloudflare
  case custom

  public var label: String {
    switch self {
    case .lan: "局域网"
    case .direct: "直连"
    case .tunnel: "直连隧道"
    case .overlay: "Tailscale"
    case .relay: "中转"
    case .cloudflare: "Cloudflare"
    case .custom: "备用"
    }
  }

  public var systemImage: String {
    switch self {
    case .lan: "wifi"
    case .direct: "bolt.horizontal"
    case .tunnel: "bolt.shield"
    case .overlay: "point.3.connected.trianglepath.dotted"
    case .relay: "arrow.triangle.swap"
    case .cloudflare: "cloud"
    case .custom: "network"
    }
  }

  /// Smaller value means higher priority during automatic route selection.
  public var priority: Int {
    switch self {
    case .lan: 0
    case .direct: 1
    case .tunnel: 2
    case .overlay: 3
    case .relay: 4
    case .cloudflare: 5
    case .custom: 6
    }
  }

  /// Default per-route probe timeout so LAN fails over quickly when away from Wi-Fi.
  public var probeTimeout: TimeInterval {
    switch self {
    case .lan: 2.0
    case .direct: 3.0
    case .tunnel: 8.0
    case .overlay: 2.5
    case .relay: 5.0
    case .cloudflare: 6.0
    case .custom: 5.0
    }
  }
}

public struct RouteEndpoint: Identifiable, Codable, Hashable, Sendable {
  public let url: URL
  public let kind: RouteKind

  public init(url: URL, kind: RouteKind) {
    self.url = RouteClassifier.normalizeBaseURL(url)
    self.kind = kind
  }

  public var id: String { url.absoluteString }

  public var hostDisplay: String {
    if kind == .tunnel {
      return "Tailcat 加密隧道"
    }
    if let host = url.host() {
      if let port = url.port { return "\(host):\(port)" }
      return host
    }
    return url.absoluteString
  }

  public var apiBase: URL {
    let path = url.path
    if path.hasSuffix("/api/mobile/v1") || path.hasSuffix("/api/mobile/v1/") {
      return url
    }
    return url.appending(path: "api/mobile/v1")
  }
}

public enum RouteSelectionMode: Codable, Hashable, Sendable {
  case auto
  case pinned(URL)
}

public enum RouteReachability: Sendable, Equatable {
  case unknown
  case checking
  case online(latencyMs: Int)
  case authError
  case offline

  public var isOnline: Bool {
    if case .online = self { return true }
    return false
  }

  public var latencyMs: Int? {
    if case .online(let ms) = self { return ms }
    return nil
  }
}

public struct RouteProbe: Identifiable, Sendable, Equatable {
  public let endpoint: RouteEndpoint
  public let reachability: RouteReachability
  public let checkedAt: Date?

  public init(endpoint: RouteEndpoint, reachability: RouteReachability, checkedAt: Date? = nil) {
    self.endpoint = endpoint
    self.reachability = reachability
    self.checkedAt = checkedAt
  }

  public var id: String { endpoint.id }
}

public struct HostStatusSnapshot: Sendable, Equatable {
  public let instanceId: String
  public let discoveredEndpoints: [RouteEndpoint]

  public init(instanceId: String, discoveredEndpoints: [RouteEndpoint]) {
    self.instanceId = instanceId
    self.discoveredEndpoints = discoveredEndpoints
  }
}

public enum RouteClassifier {
  private static let apiSuffix = "/api/mobile/v1"

  public static func normalizeBaseURL(_ raw: URL) -> URL {
    guard var comps = URLComponents(url: raw, resolvingAgainstBaseURL: false) else {
      return raw
    }
    var path = comps.path
    while path.hasSuffix("/") { path.removeLast() }
    if path.hasSuffix(apiSuffix) {
      path.removeLast(apiSuffix.count)
      while path.hasSuffix("/") { path.removeLast() }
    }
    comps.path = path
    comps.query = nil
    comps.fragment = nil
    return comps.url ?? raw
  }

  public static func isOverlayIPv4(_ host: String) -> Bool {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    let ip = parts.compactMap { UInt8($0) }
    guard parts.count == 4, ip.count == 4 else { return false }
    // CGNAT range used by Tailscale / overlay networks.
    return ip[0] == 100 && (64...127).contains(ip[1])
  }

  public static func isPrivateIPv4(_ host: String) -> Bool {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    let ip = parts.compactMap { UInt8($0) }
    guard parts.count == 4, ip.count == 4 else { return false }
    if ip[0] == 10 { return true }
    if ip[0] == 192 && ip[1] == 168 { return true }
    if ip[0] == 172 && (16...31).contains(ip[1]) { return true }
    return isOverlayIPv4(host)
  }

  public static func isAllowedSchemeAndHost(_ url: URL) -> Bool {
    guard let host = url.host(), !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
    else { return false }
    let scheme = url.scheme?.lowercased()
    if scheme == "https" { return true }
    if scheme == "http" {
      let lowerHost = host.lowercased()
      return isPrivateIPv4(lowerHost) || lowerHost.hasSuffix(".local")
    }
    return false
  }

  public static func validateCandidate(_ raw: String, kind: RouteKind) -> RouteEndpoint? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let parsed = URL(string: trimmed), isAllowedSchemeAndHost(parsed) else {
      return nil
    }
    let normalized = normalizeBaseURL(parsed)
    let inferredKind = inferKind(for: normalized, hint: kind)
    return RouteEndpoint(url: normalized, kind: inferredKind)
  }

  public static func inferKind(for url: URL, hint: RouteKind) -> RouteKind {
    let host = (url.host() ?? "").lowercased()
    if host.hasSuffix(".trycloudflare.com") {
      return .cloudflare
    }
    if hint == .lan || hint == .custom {
      if isOverlayIPv4(host) {
        return .overlay
      }
      if hint == .custom && (isPrivateIPv4(host) || host.hasSuffix(".local")) {
        return .lan
      }
    }
    return hint
  }

  public static func dedupeAndSort(_ items: [RouteEndpoint]) -> [RouteEndpoint] {
    var byID: [String: RouteEndpoint] = [:]
    for item in items {
      if let existing = byID[item.id] {
        // Keep the more specific / higher-priority classification when duplicates appear.
        if item.kind.priority < existing.kind.priority {
          byID[item.id] = item
        }
      } else {
        byID[item.id] = item
      }
    }
    return byID.values.sorted { lhs, rhs in
      if lhs.kind.priority != rhs.kind.priority {
        return lhs.kind.priority < rhs.kind.priority
      }
      return lhs.url.absoluteString < rhs.url.absoluteString
    }
  }

  public static func mergeEndpoints(existing: [RouteEndpoint], discovered: [RouteEndpoint])
    -> [RouteEndpoint]
  {
    var byID: [String: RouteEndpoint] = [:]
    for item in existing {
      byID[item.id] = item
    }
    // Authoritative classifications from /pair or /status override legacy/inferred entries.
    for item in discovered {
      byID[item.id] = item
    }
    return byID.values.sorted { lhs, rhs in
      if lhs.kind.priority != rhs.kind.priority {
        return lhs.kind.priority < rhs.kind.priority
      }
      return lhs.url.absoluteString < rhs.url.absoluteString
    }
  }
}

public enum RouteSelector {
  /// Chooses the target endpoint given the current selection mode, probe results, and active endpoint.
  ///
  /// In `.pinned` mode, the pinned endpoint is preserved even when offline so explicit user choice is respected.
  /// In `.auto` mode, online routes are ordered by kind priority (`lan` → `direct` → `relay` → `cloudflare`)
  /// and then latency, with stickiness within the same kind to avoid unnecessary reconnects.
  public static func select(
    candidates: [RouteEndpoint],
    probes: [String: RouteReachability],
    mode: RouteSelectionMode,
    current: RouteEndpoint?,
    stickinessThresholdMs: Int = 80
  ) -> RouteEndpoint? {
    guard !candidates.isEmpty else { return nil }
    if case .pinned(let pinnedURL) = mode {
      let normalized = RouteClassifier.normalizeBaseURL(pinnedURL)
      return candidates.first(where: { $0.url == normalized }) ?? candidates.first
    }

    let online = candidates.compactMap { endpoint -> (RouteEndpoint, Int)? in
      guard let latency = probes[endpoint.id]?.latencyMs else { return nil }
      return (endpoint, latency)
    }
    guard !online.isEmpty else {
      if let current, let matched = candidates.first(where: { $0.id == current.id }) {
        return matched
      }
      return candidates.first
    }

    let ranked = online.sorted { lhs, rhs in
      if lhs.0.kind.priority != rhs.0.kind.priority {
        return lhs.0.kind.priority < rhs.0.kind.priority
      }
      if lhs.1 != rhs.1 {
        return lhs.1 < rhs.1
      }
      return lhs.0.url.absoluteString < rhs.0.url.absoluteString
    }
    let best = ranked[0]

    if let current,
      let currentMatch = ranked.first(where: { $0.0.id == current.id }),
      currentMatch.0.kind.priority == best.0.kind.priority,
      currentMatch.1 - best.1 < stickinessThresholdMs
    {
      return currentMatch.0
    }
    return best.0
  }

  /// Returns `true` when an error indicates a route/connectivity failure eligible for failover.
  /// Authentication errors (401/403) and client 4xx errors do not trigger failover.
  public static func shouldFailover(for error: Error) -> Bool {
    if error is CancellationError { return false }
    if let relay = error as? RelayError {
      switch relay {
      case .http(let code):
        return code >= 500
      case .disconnected:
        return true
      case .invalidTicket, .invalidEnvelope, .emptyMessage:
        return false
      }
    }
    if let modelError = error as? ModelSwitchError {
      if case .failed(let status, _, _) = modelError {
        return status >= 500
      }
      return false
    }
    if error is URLError {
      return true
    }
    return false
  }
}
