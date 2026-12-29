import Foundation
import Security

struct Credential: Codable, Sendable {
  let base: URL
  let instance, device, token, keyID: String
  let secret: Data
  var endpoints: [RouteEndpoint]?
  var preferredMode: RouteSelectionMode?
  var tailcatAddress: String?
  var tailcatPort: UInt16?
}

public struct Host: Identifiable, Codable, Sendable {
  public var id: String { credential.instance }
  public var name: String
  public var address: String { endpoints.first?.hostDisplay ?? credential.base.host() ?? id }
  public var client: MobileClient { MobileClient(credential) }
  public var tailcatAddress: String? { credential.tailcatAddress }
  public var tailcatPort: UInt16? { credential.tailcatPort }
  public var tunnelEndpoint: RouteEndpoint? {
    guard let address = credential.tailcatAddress,
      TailcatIdentity.isValidAddress(address)
    else { return nil }
    return RouteEndpoint(url: TailcatIdentity.endpointURL(for: address), kind: .tunnel)
  }
  public var endpoints: [RouteEndpoint] {
    var list = credential.endpoints ?? []
    let baseURL = RouteClassifier.normalizeBaseURL(credential.base)
    if !list.contains(where: { $0.url == baseURL }) {
      let host = (baseURL.host() ?? "").lowercased()
      let fallbackKind: RouteKind =
        host.hasSuffix(".trycloudflare.com") ? .cloudflare : .custom
      list.append(RouteEndpoint(url: baseURL, kind: fallbackKind))
    }
    if let tunnelEP = tunnelEndpoint, !list.contains(where: { $0.kind == .tunnel }) {
      list.append(tunnelEP)
    }
    return RouteClassifier.dedupeAndSort(list)
  }
  public var selectionMode: RouteSelectionMode {
    credential.preferredMode ?? .auto
  }
  public func client(for endpoint: RouteEndpoint) -> MobileClient {
    let copy = Credential(
      base: endpoint.apiBase,
      instance: credential.instance,
      device: credential.device,
      token: credential.token,
      keyID: credential.keyID,
      secret: credential.secret,
      endpoints: credential.endpoints,
      preferredMode: credential.preferredMode,
      tailcatAddress: credential.tailcatAddress,
      tailcatPort: credential.tailcatPort)
    return MobileClient(copy)
  }
  public func client(forLocalTunnelPort port: Int) -> MobileClient {
    let localBase = URL(string: "http://127.0.0.1:\(port)/api/mobile/v1")!
    let copy = Credential(
      base: localBase,
      instance: credential.instance,
      device: credential.device,
      token: credential.token,
      keyID: credential.keyID,
      secret: credential.secret,
      endpoints: credential.endpoints,
      preferredMode: credential.preferredMode,
      tailcatAddress: credential.tailcatAddress,
      tailcatPort: credential.tailcatPort)
    return MobileClient(copy)
  }
  public func updatingRoutes(_ newEndpoints: [RouteEndpoint], mode: RouteSelectionMode? = nil)
    -> Host
  {
    let cleaned = RouteClassifier.dedupeAndSort(newEndpoints)
    let resolvedMode = mode ?? selectionMode
    let resolvedBase: URL
    if case .pinned(let pinnedURL) = resolvedMode,
      let hit = cleaned.first(where: {
        $0.url == RouteClassifier.normalizeBaseURL(pinnedURL) && $0.kind != .tunnel
      })
    {
      resolvedBase = hit.apiBase
    } else if let first = cleaned.first(where: { $0.kind != .tunnel }) {
      resolvedBase = first.apiBase
    } else {
      resolvedBase = credential.base
    }
    let updated = Credential(
      base: resolvedBase,
      instance: credential.instance,
      device: credential.device,
      token: credential.token,
      keyID: credential.keyID,
      secret: credential.secret,
      endpoints: cleaned,
      preferredMode: resolvedMode,
      tailcatAddress: credential.tailcatAddress,
      tailcatPort: credential.tailcatPort)
    return Host(name: name, credential: updated)
  }
  public func updatingTailcat(address: String, port: UInt16) -> Host {
    let tunnelEP = RouteEndpoint(url: TailcatIdentity.endpointURL(for: address), kind: .tunnel)
    var merged = endpoints.filter { $0.kind != .tunnel }
    merged.append(tunnelEP)
    let updated = Credential(
      base: credential.base,
      instance: credential.instance,
      device: credential.device,
      token: credential.token,
      keyID: credential.keyID,
      secret: credential.secret,
      endpoints: RouteClassifier.dedupeAndSort(merged),
      preferredMode: credential.preferredMode,
      tailcatAddress: address,
      tailcatPort: port)
    return Host(name: name, credential: updated)
  }
  let credential: Credential
}

public struct Invite: Sendable {
  public let id, name: String
  public let candidates: [RouteEndpoint]
  public var endpoints: [URL] { candidates.map(\.url) }
  private let ticket: String
  public init(_ raw: String) throws {
    struct Payload: Decodable {
      let instanceId, ticket: String
      let name, relayUrl, directUrl, cloudflareUrl: String?
      let relayUrls, lanUrls: [String]?
      let proto: Int
    }
    var json = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let uri = URLComponents(string: json), uri.scheme == "dshpair" {
      guard uri.host == "v1", let data = uri.queryItems?.first(where: { $0.name == "data" })?.value
      else { throw RelayError.invalidTicket }
      json = data
    }
    let p = try JSONDecoder().decode(Payload.self, from: Data(json.utf8))
    guard p.proto == 2, !p.instanceId.isEmpty, try Data(url64: p.ticket).count == 32 else {
      throw RelayError.invalidTicket
    }
    var collected: [RouteEndpoint] = []
    for value in p.lanUrls ?? [] {
      if let ep = RouteClassifier.validateCandidate(value, kind: .lan) {
        collected.append(ep)
      }
    }
    if let direct = p.directUrl,
      let ep = RouteClassifier.validateCandidate(direct, kind: .direct)
    {
      collected.append(ep)
    }
    for value in [p.relayUrl].compactMap({ $0 }) + (p.relayUrls ?? []) {
      if let ep = RouteClassifier.validateCandidate(value, kind: .relay) {
        collected.append(ep)
      }
    }
    if let cf = p.cloudflareUrl,
      let ep = RouteClassifier.validateCandidate(cf, kind: .cloudflare)
    {
      collected.append(ep)
    }
    let sorted = RouteClassifier.dedupeAndSort(collected)
    guard !sorted.isEmpty else { throw RelayError.invalidTicket }
    candidates = sorted
    id = p.instanceId
    name = p.name?.isEmpty == false ? p.name! : id
    ticket = p.ticket
  }
  public func pair(at url: URL) async throws -> Host {
    let normalized = RouteClassifier.normalizeBaseURL(url)
    guard candidates.contains(where: { $0.url == normalized }) else {
      throw RelayError.invalidTicket
    }
    let (client, discovered) = try await MobileClient.pairWithRoutes(
      relay: normalized, instance: id, ticket: ticket, name: "Friday Mobile")
    let merged = RouteClassifier.mergeEndpoints(existing: candidates, discovered: discovered)
    let baseCred = client.credential
    let cred = Credential(
      base: baseCred.base,
      instance: baseCred.instance,
      device: baseCred.device,
      token: baseCred.token,
      keyID: baseCred.keyID,
      secret: baseCred.secret,
      endpoints: merged,
      preferredMode: .auto)
    return Host(name: name, credential: cred)
  }
}

public struct Workspace: Decodable, Identifiable, Sendable {
  public let workspaceId, path: String
  public let title: String?
  public let sessionIds: [String]?
  public var id: String { workspaceId }
  public var displayName: String {
    if let title, !title.isEmpty { return title }
    return URL(fileURLWithPath: path).lastPathComponent
  }
}

extension MobileClient {
  public func fetchStatus(timeout: TimeInterval = 8) async throws -> HostStatusSnapshot {
    struct AddressCandidate: Decodable {
      let url: String?
      init(from decoder: Decoder) throws {
        if let str = try? decoder.singleValueContainer().decode(String.self) {
          url = str
        } else {
          struct Obj: Decodable { let url: String? }
          url = try? Obj(from: decoder).url
        }
      }
    }
    struct AddressConfig: Decodable {
      let lan: [AddressCandidate]?
      let direct: String?
    }
    struct CloudflareInfo: Decodable {
      let url: String?
      let running: Bool?
    }
    struct Status: Decodable {
      let instanceId: String
      let ok: Bool
      let relayUrl: String?
      let relayUrls: [String]?
      let addressConfig: AddressConfig?
      let cloudflare: CloudflareInfo?
    }
    let s = try await request("status", timeout: timeout, as: Status.self)
    guard s.ok, s.instanceId == credential.instance else { throw RelayError.invalidEnvelope }
    var discovered: [RouteEndpoint] = []
    let directNormalized = s.addressConfig?.direct.flatMap {
      RouteClassifier.validateCandidate($0, kind: .direct)
    }
    if let directNormalized {
      discovered.append(directNormalized)
    }
    for entry in s.addressConfig?.lan ?? [] {
      guard let raw = entry.url,
        let ep = RouteClassifier.validateCandidate(raw, kind: .lan)
      else { continue }
      if ep.url == directNormalized?.url { continue }
      discovered.append(ep)
    }
    for raw in [s.relayUrl].compactMap({ $0 }) + (s.relayUrls ?? []) {
      if let ep = RouteClassifier.validateCandidate(raw, kind: .relay) {
        discovered.append(ep)
      }
    }
    if let cf = s.cloudflare, let raw = cf.url, !raw.isEmpty,
      let ep = RouteClassifier.validateCandidate(raw, kind: .cloudflare)
    {
      discovered.append(ep)
    }
    return HostStatusSnapshot(
      instanceId: s.instanceId,
      discoveredEndpoints: RouteClassifier.dedupeAndSort(discovered))
  }
  public func checkStatus(timeout: TimeInterval = 8) async throws {
    _ = try await fetchStatus(timeout: timeout)
  }
  public func workspaces() async throws -> [Workspace] {
    struct Result: Decodable { let items: [Workspace] }
    return try await request("workspaces", as: Result.self).items
  }
  public func revoke() async throws {
    struct Response: Decodable { let revoked: Bool }
    let result = try await request(
      "device-credential/revoke", body: Data("{}".utf8), as: Response.self)
    guard result.revoked else { throw RelayError.invalidEnvelope }
  }
}

public struct HostVault: Sendable {
  private let service: String
  public init() { service = "app.friday.mobile.hosts.v1" }
  init(service: String) { self.service = service }
  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
  }
  public struct Failure: Error { public let code: OSStatus }
  public func load() throws -> [Host] {
    var q = query
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess, let rows = result as? [[String: Any]] else {
      throw Failure(code: status)
    }
    return try rows.map { row -> Host in
      guard let account = row[kSecAttrAccount as String] as? String else {
        throw Failure(code: errSecDecode)
      }
      var one = query
      one[kSecAttrAccount as String] = account
      one[kSecReturnData as String] = true
      var item: CFTypeRef?
      let code = SecItemCopyMatching(one as CFDictionary, &item)
      guard code == errSecSuccess, let data = item as? Data else { throw Failure(code: code) }
      return try JSONDecoder().decode(Host.self, from: data)
    }.sorted { $0.name < $1.name }
  }
  public func save(_ host: Host) throws {
    var q = query
    q[kSecAttrAccount as String] = host.id
    let values = [kSecValueData as String: try JSONEncoder().encode(host)]
    var status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(q.merging(values) { _, v in v } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure(code: status) }
  }
  public func remove(_ id: String) throws {
    var q = query
    q[kSecAttrAccount as String] = id
    let status = SecItemDelete(q as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Failure(code: status)
    }
  }
}
