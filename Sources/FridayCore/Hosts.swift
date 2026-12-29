import Foundation
import Security

struct Credential: Codable, Sendable {
  let base: URL
  let instance, device, token, keyID: String
  let secret: Data
}

public struct Host: Identifiable, Codable, Sendable {
  public var id: String { credential.instance }
  public var name: String
  public var address: String { credential.base.host() ?? id }
  public var client: MobileClient { MobileClient(credential) }
  let credential: Credential
}

public struct Invite: Sendable {
  public let id, name: String
  public let endpoints: [URL]
  private let ticket: String
  public init(_ raw: String) throws {
    struct Payload: Decodable {
      let instanceId, ticket: String
      let name, relayUrl, directUrl: String?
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
    var urls: [URL] = []
    let relay = [p.relayUrl].compactMap { $0 } + (p.relayUrls ?? [])
    let direct = (p.lanUrls ?? []) + [p.directUrl].compactMap { $0 }
    for value in relay + direct {
      guard let u = URL(string: value), let host = u.host(), !host.isEmpty, u.user == nil,
        u.password == nil, u.query == nil, u.fragment == nil, !urls.contains(u)
      else { continue }
      let parts = host.split(separator: ".", omittingEmptySubsequences: false)
      let ip = parts.compactMap { UInt8($0) }
      let lan =
        parts.count == 4 && ip.count == 4
        && (ip[0] == 10 || (ip[0] == 192 && ip[1] == 168)
          || (ip[0] == 172 && (16...31).contains(ip[1])))
      if u.scheme == "https" || (u.scheme == "http" && (lan || host.hasSuffix(".local"))) {
        urls.append(u)
      }
    }
    guard !urls.isEmpty else { throw RelayError.invalidTicket }
    endpoints = urls
    id = p.instanceId
    name = p.name?.isEmpty == false ? p.name! : id
    ticket = p.ticket
  }
  public func pair(at url: URL) async throws -> Host {
    guard endpoints.contains(url) else { throw RelayError.invalidTicket }
    let client = try await MobileClient.pair(
      relay: url, instance: id, ticket: ticket, name: "Friday Mobile")
    return Host(name: name, credential: client.credential)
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
  public func checkStatus() async throws {
    struct Status: Decodable {
      let instanceId: String
      let ok: Bool
    }
    let s = try await request("status", as: Status.self)
    guard s.ok, s.instanceId == credential.instance else { throw RelayError.invalidEnvelope }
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
