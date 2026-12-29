import Foundation
import Security

public struct TailcatKeyPair: Codable, Sendable, Equatable {
  public let privateKey: String
  public let publicKey: String

  public init(privateKey: String, publicKey: String) {
    self.privateKey = privateKey
    self.publicKey = publicKey
  }
}

public struct TailcatEnrollment: Decodable, Sendable, Equatable {
  public let ok: Bool
  public let address: String
  public let port: UInt16
}

public enum TailcatPathKind: String, Codable, Sendable, Equatable {
  case direct
  case relay
  case unknown

  public var label: String {
    switch self {
    case .direct: "P2P 直连"
    case .relay: "DERP 中继"
    case .unknown: "已建立"
    }
  }
}

public struct TailcatTunnelStatus: Sendable, Equatable {
  public let running: Bool
  public let path: TailcatPathKind
  public let endpoint: String?
  public let region: Int?
  public let latencyMs: Int?

  public init(
    running: Bool, path: TailcatPathKind, endpoint: String? = nil, region: Int? = nil,
    latencyMs: Int? = nil
  ) {
    self.running = running
    self.path = path
    self.endpoint = endpoint
    self.region = region
    self.latencyMs = latencyMs
  }
}

public enum TailcatIdentity {
  public static func endpointURL(for address: String) -> URL {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix = String(trimmed.prefix(16))
    return URL(string: "tailcat://\(suffix)")!
  }

  public static func isValidPublicKey(_ raw: String) -> Bool {
    guard raw.hasPrefix("nodekey:") else { return false }
    let hex = raw.dropFirst("nodekey:".count)
    return hex.count == 64 && hex.allSatisfy { $0.isHexDigit }
  }

  public static func isValidAddress(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.hasPrefix("tc") && trimmed.count > 8 && trimmed.count <= 4096
  }
}

public struct TailcatKeyVault: Sendable {
  private let service: String
  private static let account = "device-identity"

  public init() { self.service = "app.friday.mobile.tailcat.v1" }
  init(service: String) { self.service = service }

  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: Self.account,
    ]
  }

  public func load() -> TailcatKeyPair? {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data
    else { return nil }
    return try? JSONDecoder().decode(TailcatKeyPair.self, from: data)
  }

  public func save(_ keyPair: TailcatKeyPair) throws {
    let data = try JSONEncoder().encode(keyPair)
    let values = [kSecValueData as String: data]
    var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      var addQuery = query
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(addQuery.merging(values) { _, v in v } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw HostVault.Failure(code: status) }
  }
}

extension MobileClient {
  /// Registers this device's persistent tailcat node public key with the host and returns its tunnel address.
  public func enrollTunnel(publicKey: String) async throws -> TailcatEnrollment {
    guard TailcatIdentity.isValidPublicKey(publicKey) else {
      throw RelayError.invalidEnvelope
    }
    let body = try JSONEncoder().encode(["publicKey": publicKey])
    let enrollment = try await request("tunnel", body: body, timeout: 10, as: TailcatEnrollment.self)
    guard enrollment.ok, TailcatIdentity.isValidAddress(enrollment.address), enrollment.port > 0
    else {
      throw RelayError.invalidEnvelope
    }
    return enrollment
  }
}
