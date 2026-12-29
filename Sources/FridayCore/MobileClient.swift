import CryptoKit
import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}

public struct MobileClient: Sendable {
  static let network = URLSession(
    configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
  let credential: Credential

  init(_ value: Credential) {
    credential = value
    base = value.base
    instance = value.instance
    device = value.device
    token = value.token
    keyID = value.keyID
    up = V2.key(value.secret, "dsh-v2|up")
    down = V2.key(value.secret, "dsh-v2|down")
    sig = V2.key(value.secret, "dsh-v2|sig")
  }

  private let base: URL
  private let instance: String
  private let device: String
  private let token: String
  private let keyID: String
  let up, down, sig: SymmetricKey

  private static func check(_ response: URLResponse) throws {
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else { throw RelayError.http(code) }
  }

  public static func pair(relay: URL, instance: String, ticket: String, name: String) async throws
    -> Self
  {
    let input = try Data(url64: ticket)
    guard input.count == 32, !instance.isEmpty else { throw RelayError.invalidTicket }
    let pairKey = V2.key(input, "dsh-pair-v2", salt: instance)
    let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let keyID = Data(SHA256.hash(data: secret).prefix(8)).hex
    let aad = "pair|v2|\(instance)"
    let plain = try JSONSerialization.data(withJSONObject: [
      "deviceKey": secret.url64, "keyId": keyID,
      "device": ["name": name, "platform": "ios", "id": UUID().uuidString],
    ])
    let base = relay.appending(path: "api/mobile/v1")
    var req = URLRequest(url: base.appending(path: "pair"))
    req.httpMethod = "POST"
    req.setValue(instance, forHTTPHeaderField: "X-Dsh-Instance")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: [
      "instanceId": instance,
      "sealed": V2.seal(plain, key: pairKey, aad: aad).base64EncodedString(),
    ])
    let (data, response) = try await network.data(for: req)
    try check(response)
    struct Wire: Decodable {
      let ok: Bool
      let proto: Int
      let sealed: Data
    }
    struct Identity: Decodable {
      let ok: Bool
      let proto: Int
      let deviceId, token: String
      let deviceCredential: String?
    }
    let wire = try JSONDecoder().decode(Wire.self, from: data)
    guard wire.ok, wire.proto == 2 else { throw RelayError.invalidEnvelope }
    let identity = try JSONDecoder().decode(
      Identity.self, from: V2.open(wire.sealed, key: pairKey, aad: aad))
    let token = identity.deviceCredential ?? identity.token
    guard identity.ok, identity.proto == 2, !identity.deviceId.isEmpty, !token.isEmpty else {
      throw RelayError.invalidEnvelope
    }
    return Self(
      Credential(
        base: base, instance: instance, device: identity.deviceId, token: token, keyID: keyID,
        secret: secret))
  }

  func prepare(_ endpoint: String, query: [URLQueryItem], body: Data? = nil) throws -> (
    URLRequest, String
  ) {
    var url = base.appending(path: endpoint)
    if !query.isEmpty { url.append(queryItems: query) }
    var req = URLRequest(url: url, timeoutInterval: endpoint == "status" ? 8 : 60)
    let method = body == nil ? "GET" : "POST"
    let nonce = Data(AES.GCM.Nonce()).url64
    let ts = String(Int64(Date().timeIntervalSince1970 * 1000))
    req.httpMethod = method
    if let body {
      req.httpBody = try V2.body(V2.seal(body, key: up, aad: "v2|up|POST|\(url.path)"))
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let canonical = V2.canonical(
      method, url.path, url.query.map { "?" + $0 } ?? "", ts, nonce, req.httpBody ?? Data())
    for (header, value) in [
      "Instance": instance, "Device": device, "Device-Credential": token, "Key-Id": keyID,
      "Proto": "2", "Ts": ts, "Nonce": nonce, "Sig": V2.sign(canonical, key: sig),
    ] {
      req.setValue(value, forHTTPHeaderField: "X-Dsh-" + header)
    }
    return (req, "\(url.path)|\(ts)|\(nonce)")
  }

  public func request<T: Decodable>(
    _ endpoint: String, query: [URLQueryItem] = [], body: Data? = nil, as type: T.Type
  ) async throws -> T {
    let (req, suffix) = try prepare(endpoint, query: query, body: body)
    let (data, response) = try await Self.network.data(for: req)
    try Self.check(response)
    let decoder = JSONDecoder()
    let wire =
      try decoder.decode(ListWrapper.self, from: data).env
      ?? decoder.decode(Envelope.self, from: data)
    let plain = try wire.open(key: down, aad: "v2|down|\(req.httpMethod ?? "GET")|\(suffix)")
    return try decoder.decode(type, from: plain)
  }
  private struct ListWrapper: Decodable { let env: Envelope? }

  /// Return false from the callback to close the stream.
  public func stream(
    sessionID: String, lastSeq: Int? = nil, receive: @Sendable (Data) async throws -> Bool
  ) async throws {
    var query = [URLQueryItem(name: "sessionId", value: sessionID)]
    if let lastSeq { query.append(.init(name: "lastSeq", value: String(lastSeq))) }
    var (req, suffix) = try prepare("session/stream", query: query)
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    let (bytes, response) = try await Self.network.bytes(for: req)
    defer { bytes.task.cancel() }
    try Self.check(response)
    var frame = 0
    for try await line in bytes.lines where line.hasPrefix("data:") {
      frame += 1
      let wire = try JSONDecoder().decode(Envelope.self, from: Data(line.dropFirst(5).utf8))
      let plain = try wire.open(key: down, aad: "v2|down|sse|\(suffix)|\(frame)")
      if try await !receive(plain) { return }
    }
    throw RelayError.disconnected
  }
}
