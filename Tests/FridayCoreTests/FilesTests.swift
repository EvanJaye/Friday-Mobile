import CryptoKit
import Foundation
import Testing

@testable import FridayCore

private func sealChunks(_ plain: Data, key: SymmetricKey, path: String, nonce: String) throws -> Data
{
  let chunkSize = 64 * 1024
  var out = Data()
  var offset = plain.startIndex
  var seq = 0
  func appendChunk(_ slice: Data) throws {
    seq += 1
    let sealed = try V2.seal(
      slice, key: key, aad: V2.fileAad(path: path, nonce: nonce, seq: seq))
    let bodyLen = UInt32(sealed.count - 12)
    out.append(UInt8((bodyLen >> 24) & 0xff))
    out.append(UInt8((bodyLen >> 16) & 0xff))
    out.append(UInt8((bodyLen >> 8) & 0xff))
    out.append(UInt8(bodyLen & 0xff))
    out.append(sealed)
  }
  while plain.endIndex - offset >= chunkSize {
    try appendChunk(Data(plain[offset..<(offset + chunkSize)]))
    offset += chunkSize
  }
  try appendChunk(Data(plain[offset..<plain.endIndex]))
  return out
}

@Test func fileChunkDecryptionCoversEmptySingleMultiAndExactBoundary() throws {
  let key = SymmetricKey(size: .bits256)
  let path = "/api/mobile/v1/session/file"
  let nonce = "nonce123"
  let cases: [Data] = [
    Data(),
    Data("你好 Friday".utf8),
    Data((0..<(64 * 1024)).map { UInt8($0 & 0xff) }),
    Data((0..<(150 * 1024 + 17)).map { UInt8(($0 * 31) & 0xff) }),
  ]
  for expected in cases {
    let wire = try sealChunks(expected, key: key, path: path, nonce: nonce)
    let actual = try V2.openFileChunks(wire, key: key, path: path, nonce: nonce)
    #expect(actual == expected)
  }
}

@Test func fileChunkStreamingDecryptionAndTamperRejection() throws {
  let key = SymmetricKey(size: .bits256)
  let path = "/api/mobile/v1/session/file"
  let nonce = "streamNonce"
  let payload = Data((0..<(130 * 1024 + 3)).map { UInt8(($0 * 7) & 0xff) })
  let wire = try sealChunks(payload, key: key, path: path, nonce: nonce)

  let root = FileManager.default.temporaryDirectory.appending(path: "friday-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

  let src = root.appending(path: "wire.bin")
  let dst = root.appending(path: "plain.pptx")
  try wire.write(to: src)

  let size = try V2.openFileChunks(from: src, to: dst, key: key, path: path, nonce: nonce)
  #expect(size == Int64(payload.count))
  #expect(try Data(contentsOf: dst) == payload)

  // Tamper one byte in the ciphertext and verify partial output is removed.
  var bad = wire
  bad[bad.count - 1] ^= 0xff
  let badSrc = root.appending(path: "bad.bin")
  let badDst = root.appending(path: "bad.pptx")
  try bad.write(to: badSrc)
  #expect(throws: (any Error).self) {
    _ = try V2.openFileChunks(from: badSrc, to: badDst, key: key, path: path, nonce: nonce)
  }
  #expect(!FileManager.default.fileExists(atPath: badDst.path))

  // Truncated wire fails.
  let truncated = Data(wire.dropLast(5))
  #expect(throws: (any Error).self) {
    _ = try V2.openFileChunks(truncated, key: key, path: path, nonce: nonce)
  }
}

@Test func hostFileLinkResolutionAndHelpers() {
  let encoded =
    "/Users/example/workspace/default-workspace/%E5%8E%9F%E7%94%9F.pptx"
  #expect(
    HostFileLink.resolvePath(from: URL(string: encoded)!)
      == "/Users/example/workspace/default-workspace/原生.pptx")
  #expect(
    HostFileLink.resolvePath(from: URL(string: "file:///Users/example/a%20b.pdf#L10")!)
      == "/Users/example/a b.pdf")
  #expect(HostFileLink.resolvePath(from: URL(string: "./docs/plan.md")!) == "./docs/plan.md")
  #expect(HostFileLink.resolvePath(from: URL(string: "https://example.com/a.pdf")!) == nil)
  #expect(HostFileLink.resolvePath(from: URL(string: "#section")!) == nil)

  #expect(HostFileLink.sanitizeFilename("/a/b/调研报告.pptx") == "调研报告.pptx")
  #expect(
    HostFileLink.signedPath(of: URL(string: "http://host:18788/prefix/api/mobile/v1/session/file")!)
      == "/api/mobile/v1/session/file")
  #expect(HostFileLink.isTextLike(extension: "md", contentType: "application/octet-stream"))
  #expect(!HostFileLink.isTextLike(extension: "univer", contentType: "application/octet-stream"))
}
