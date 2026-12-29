import CTailcatBridge
import Foundation
import FridayCore

@MainActor
final class TailcatRuntime {
  static let shared = TailcatRuntime()

  private struct ActiveProxy {
    let id: String
    let serverAddress: String
    let remotePort: UInt16
    let localPort: Int
  }

  private let keyVault = TailcatKeyVault()
  private var proxies: [String: ActiveProxy] = [:]

  private init() {}

  func loadOrCreateKeyPair() -> TailcatKeyPair? {
    if let existing = keyVault.load() {
      return existing
    }
    guard let json = takeString(tcb_generate_key()) else { return nil }
    struct Payload: Decodable {
      let privateKey: String?
      let publicKey: String?
    }
    guard let data = json.data(using: .utf8),
      let decoded = try? JSONDecoder().decode(Payload.self, from: data),
      let priv = decoded.privateKey,
      let pub = decoded.publicKey,
      TailcatIdentity.isValidPublicKey(pub)
    else { return nil }
    let pair = TailcatKeyPair(privateKey: priv, publicKey: pub)
    do {
      try keyVault.save(pair)
    } catch {
      return nil
    }
    return pair
  }

  func ensureProxy(for hostID: String, serverAddress: String, remotePort: UInt16) -> Int? {
    if let active = proxies[hostID],
      active.serverAddress == serverAddress,
      active.remotePort == remotePort
    {
      return active.localPort
    }
    stopProxy(for: hostID)
    guard let keyPair = loadOrCreateKeyPair() else { return nil }
    let response = keyPair.privateKey.withCString { privPtr in
      serverAddress.withCString { addrPtr in
        takeString(
          tcb_start_proxy(
            UnsafeMutablePointer(mutating: privPtr),
            UnsafeMutablePointer(mutating: addrPtr),
            remotePort))
      }
    }
    struct StartPayload: Decodable {
      let id: String?
      let port: Int?
    }
    guard let response,
      let data = response.data(using: .utf8),
      let decoded = try? JSONDecoder().decode(StartPayload.self, from: data),
      let id = decoded.id,
      let port = decoded.port,
      port > 0
    else { return nil }

    proxies[hostID] = ActiveProxy(
      id: id, serverAddress: serverAddress, remotePort: remotePort, localPort: port)
    return port
  }

  func localPort(for hostID: String) -> Int? {
    proxies[hostID]?.localPort
  }

  func refreshStatus(for hostID: String) async -> TailcatTunnelStatus? {
    guard let proxyID = proxies[hostID]?.id else { return nil }
    let raw = await Task.detached(priority: .utility) {
      proxyID.withCString { idPtr in
        Self.takeStringNonisolated(tcb_status(UnsafeMutablePointer(mutating: idPtr)))
      }
    }.value
    struct StatusPayload: Decodable {
      let running: Bool?
      let path: String?
      let endpoint: String?
      let region: Int?
      let latencyMs: Int?
    }
    guard let raw,
      let data = raw.data(using: .utf8),
      let decoded = try? JSONDecoder().decode(StatusPayload.self, from: data)
    else { return nil }
    let pathKind = decoded.path.flatMap(TailcatPathKind.init(rawValue:)) ?? .unknown
    return TailcatTunnelStatus(
      running: decoded.running == true,
      path: pathKind,
      endpoint: decoded.endpoint,
      region: decoded.region,
      latencyMs: decoded.latencyMs)
  }

  func stopProxy(for hostID: String) {
    guard let active = proxies.removeValue(forKey: hostID) else { return }
    active.id.withCString { idPtr in
      tcb_stop_proxy(UnsafeMutablePointer(mutating: idPtr))
    }
  }

  func stopAll() {
    let ids = Array(proxies.keys)
    for id in ids {
      stopProxy(for: id)
    }
  }

  private func takeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
    Self.takeStringNonisolated(ptr)
  }

  private nonisolated static func takeStringNonisolated(_ ptr: UnsafeMutablePointer<CChar>?)
    -> String?
  {
    guard let ptr else { return nil }
    defer { tcb_free(ptr) }
    return String(cString: ptr)
  }
}
