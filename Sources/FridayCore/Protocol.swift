import CryptoKit
import Foundation

public enum RelayError: Error {
  case invalidEnvelope, invalidTicket, emptyMessage
  case http(Int)
  case disconnected
}

extension Data {
  var url64: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }
  var hex: String { map { String(format: "%02x", $0) }.joined() }
  init(url64: String) throws {
    let s = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    guard
      let data = Data(base64Encoded: s + String(repeating: "=", count: (4 - s.utf8.count % 4) % 4))
    else {
      throw RelayError.invalidEnvelope
    }
    self = data
  }
}

enum V2 {
  static func key(_ input: Data, _ info: String, salt: String = "") -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: input), salt: Data(salt.utf8),
      info: Data(info.utf8), outputByteCount: 32)
  }
  static func seal(_ data: Data, key: SymmetricKey, aad: String, nonce: AES.GCM.Nonce = .init())
    throws -> Data
  {
    let box = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: Data(aad.utf8))
    guard let result = box.combined else { throw RelayError.invalidEnvelope }
    return result
  }
  static func open(_ data: Data, key: SymmetricKey, aad: String) throws -> Data {
    try AES.GCM.open(.init(combined: data), using: key, authenticating: Data(aad.utf8))
  }
  static func body(_ sealed: Data) -> Data {
    Data("{\"v\":2,\"c\":\"\(sealed.base64EncodedString())\"}".utf8)
  }
  static func canonical(
    _ method: String, _ path: String, _ query: String, _ ts: String, _ nonce: String, _ body: Data
  ) -> String {
    ["v2", method, path, query, ts, nonce, Data(SHA256.hash(data: body)).hex].joined(
      separator: "\n")
  }
  static func sign(_ canonical: String, key: SymmetricKey) -> String {
    Data(HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: key)).url64
  }
}

struct Envelope: Decodable {
  let v: Int
  let n: String
  let c: Data
  let z: String?
  func open(key: SymmetricKey, aad: String) throws -> Data {
    let nonce = try Data(url64: n)
    guard v == 2, nonce.count == 12, z == nil else { throw RelayError.invalidEnvelope }
    return try V2.open(nonce + c, key: key, aad: aad)
  }
}

extension V2 {
  static func fileAad(path: String, nonce: String, seq: Int) -> String {
    "v2|down|file|\(path)|\(nonce)|\(seq)"
  }

  static func openFileChunks(_ data: Data, key: SymmetricKey, path: String, nonce: String) throws
    -> Data
  {
    var offset = data.startIndex
    var seq = 0
    var output = Data()
    while offset < data.endIndex {
      guard data.endIndex - offset >= 4 else { throw RelayError.invalidEnvelope }
      let bodyLen =
        Int(data[offset]) << 24 | Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8
        | Int(data[offset + 3])
      offset += 4
      guard bodyLen >= 16, data.endIndex - offset >= 12 + bodyLen else {
        throw RelayError.invalidEnvelope
      }
      let combined = data[offset..<(offset + 12 + bodyLen)]
      offset += 12 + bodyLen
      seq += 1
      let plain = try open(Data(combined), key: key, aad: fileAad(path: path, nonce: nonce, seq: seq))
      output.append(plain)
    }
    guard seq >= 1 else { throw RelayError.invalidEnvelope }
    return output
  }

  static func openFileChunks(
    from sourceURL: URL, to destinationURL: URL, key: SymmetricKey, path: String, nonce: String
  ) throws -> Int64 {
    let input = try FileHandle(forReadingFrom: sourceURL)
    defer { try? input.close() }
    let parent = destinationURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: destinationURL.path) {
      try FileManager.default.removeItem(at: destinationURL)
    }
    FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
    let output = try FileHandle(forWritingTo: destinationURL)
    var succeeded = false
    defer {
      try? output.close()
      if !succeeded {
        try? FileManager.default.removeItem(at: destinationURL)
      }
    }

    func readExactly(_ count: Int) throws -> Data? {
      if count == 0 { return Data() }
      var buffer = Data()
      buffer.reserveCapacity(count)
      while buffer.count < count {
        guard let part = try input.read(upToCount: count - buffer.count), !part.isEmpty else {
          return buffer.isEmpty ? nil : Data()
        }
        buffer.append(part)
      }
      return buffer
    }

    var seq = 0
    var total: Int64 = 0
    while let head = try readExactly(4) {
      guard head.count == 4 else { throw RelayError.invalidEnvelope }
      let bodyLen =
        Int(head[head.startIndex]) << 24 | Int(head[head.startIndex + 1]) << 16
        | Int(head[head.startIndex + 2]) << 8 | Int(head[head.startIndex + 3])
      guard bodyLen >= 16 else { throw RelayError.invalidEnvelope }
      guard let combined = try readExactly(12 + bodyLen), combined.count == 12 + bodyLen else {
        throw RelayError.invalidEnvelope
      }
      seq += 1
      let plain = try open(combined, key: key, aad: fileAad(path: path, nonce: nonce, seq: seq))
      try output.write(contentsOf: plain)
      total += Int64(plain.count)
    }
    guard seq >= 1 else { throw RelayError.invalidEnvelope }
    succeeded = true
    return total
  }
}
