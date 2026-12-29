import Foundation

public struct MessageImage: Decodable, Sendable, Equatable, Identifiable {
  public let mediaType: String
  public let attachmentId: String?
  public let data: String?
  public let name: String?
  public let width: Int?
  public let height: Int?
  public let bytes: Int?

  public init(
    mediaType: String,
    attachmentId: String? = nil,
    data: String? = nil,
    name: String? = nil,
    width: Int? = nil,
    height: Int? = nil,
    bytes: Int? = nil
  ) {
    self.mediaType = mediaType
    self.attachmentId = attachmentId
    self.data = data
    self.name = name
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  public var id: String {
    if let attachmentId, !attachmentId.isEmpty { return "att:\(attachmentId)" }
    if let name, !name.isEmpty { return "name:\(name):\(bytes ?? data?.count ?? 0)" }
    if let data { return "inline:\(data.count):\(data.prefix(24))" }
    return "img:\(mediaType):\(width ?? 0)x\(height ?? 0)"
  }

  public var aspectRatio: Double? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return Double(width) / Double(height)
  }

  public var inlineData: Data? {
    guard let data, !data.isEmpty else { return nil }
    return Data(base64Encoded: data)
  }
}

public struct UnavailableImage: Decodable, Sendable, Equatable, Identifiable {
  public let attachmentId: String
  public let mediaType: String?
  public let name: String?

  public init(attachmentId: String, mediaType: String? = nil, name: String? = nil) {
    self.attachmentId = attachmentId
    self.mediaType = mediaType
    self.name = name
  }

  public var id: String { attachmentId }
}

public struct LocalImageRef: Equatable, Sendable {
  public let id: String
  public let width: Int?
  public let height: Int?

  public init(id: String, width: Int? = nil, height: Int? = nil) {
    self.id = id
    self.width = width
    self.height = height
  }

  public var aspectRatio: Double? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return Double(width) / Double(height)
  }

  /// Parses `dsh-local-image:<id>?w=<w>&h=<h>` emitted by `dsh-mobile-plugin`.
  public static func parse(from rawURL: String) -> LocalImageRef? {
    let prefix = "dsh-local-image:"
    guard rawURL.hasPrefix(prefix) else { return nil }
    let remainder = String(rawURL.dropFirst(prefix.count))
    guard !remainder.isEmpty else { return nil }
    let parts = remainder.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let id = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty else { return nil }
    var width: Int?
    var height: Int?
    if parts.count == 2 {
      for pair in parts[1].split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1)
        guard kv.count == 2 else { continue }
        if kv[0] == "w", let v = Int(kv[1]), v > 0 { width = v }
        if kv[0] == "h", let v = Int(kv[1]), v > 0 { height = v }
      }
    }
    return LocalImageRef(id: id, width: width, height: height)
  }
}

public enum FileMention {
  /// Formats a host file path using `@deepseek-ai/dsh-file-reference` grammar:
  /// plain `@/path/to/file`, or `@"/path with spaces/file"` when whitespace is present.
  /// Quoted directories keep their trailing quote open (`@"dir with spaces/`).
  /// Returns `nil` for empty paths or paths containing double quotes / control characters.
  public static func format(_ rawPath: String, directory: Bool = false) -> String? {
    guard !rawPath.isEmpty else { return nil }
    for scalar in rawPath.unicodeScalars {
      if scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\"" {
        return nil
      }
    }
    var normalized = rawPath
    if directory && !normalized.hasSuffix("/") {
      normalized.append("/")
    }
    let needsQuotes = normalized.unicodeScalars.contains { scalar in
      scalar.properties.isWhitespace || scalar == "@" || scalar == "`"
    }
    if needsQuotes {
      return directory ? "@\"\(normalized)" : "@\"\(normalized)\""
    }
    return "@\(normalized)"
  }

  /// Combines optional uploaded file path mentions with user prompt text.
  public static func compose(text: String, filePaths: [String]) -> String {
    let mentions = filePaths.compactMap { format($0) }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if mentions.isEmpty { return trimmed }
    let prefix = mentions.joined(separator: "\n")
    if trimmed.isEmpty { return prefix }
    return "\(prefix)\n\(trimmed)"
  }

  /// Splits leading `@/path` or `@"/path with spaces"` lines (absolute paths) out of a user message
  /// so the UI can render compact tappable file chips alongside the remaining message text.
  public static func extractLeadingFileReferences(from text: String) -> (paths: [String], body: String) {
    let lines = text.components(separatedBy: "\n")
    var paths: [String] = []
    var index = 0
    while index < lines.count {
      let line = lines[index].trimmingCharacters(in: .whitespaces)
      guard let path = parseSingleAbsoluteMention(line) else { break }
      paths.append(path)
      index += 1
    }
    guard !paths.isEmpty else { return ([], text) }
    let rest = lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (paths, rest)
  }

  private static func parseSingleAbsoluteMention(_ line: String) -> String? {
    if line.hasPrefix("@\"/"), line.hasSuffix("\""), line.count >= 5 {
      let start = line.index(line.startIndex, offsetBy: 2)
      let end = line.index(before: line.endIndex)
      let inner = String(line[start..<end])
      return inner.isEmpty || inner.contains("\"") ? nil : inner
    }
    if line.hasPrefix("@/"), line.count >= 3,
      !line.unicodeScalars.contains(where: { $0.properties.isWhitespace })
    {
      return String(line.dropFirst())
    }
    return nil
  }
}

public struct UploadedImageRef: Sendable, Equatable {
  public let uploadId: String
  public let mediaType: String
  public let name: String?

  public init(uploadId: String, mediaType: String, name: String? = nil) {
    self.uploadId = uploadId
    self.mediaType = mediaType
    self.name = name
  }
}

public struct UploadReceipt: Decodable, Sendable, Equatable {
  public let uploadId: String
  public let path: String
  public let name: String
  public let bytes: Int64

  public init(uploadId: String, path: String, name: String, bytes: Int64) {
    self.uploadId = uploadId
    self.path = path
    self.name = name
    self.bytes = bytes
  }
}

public struct UploadProgress: Sendable, Equatable {
  public let sentBytes: Int64
  public let totalBytes: Int64

  public init(sentBytes: Int64, totalBytes: Int64) {
    self.sentBytes = sentBytes
    self.totalBytes = totalBytes
  }

  public var fraction: Double {
    guard totalBytes > 0 else { return 1 }
    return min(1, max(0, Double(sentBytes) / Double(totalBytes)))
  }
}

public enum UploadError: Error, LocalizedError, Equatable, Sendable {
  case unreadableFile
  case invalidMediaType
  case invalidEnvelope
  case http(status: Int, code: String?, message: String?)

  public var errorDescription: String? {
    switch self {
    case .unreadableFile:
      return "无法读取选中的文件"
    case .invalidMediaType:
      return "不支持的图片格式"
    case .invalidEnvelope:
      return "上传校验失败，请重试"
    case .http(let status, let code, let message):
      if let message, !message.isEmpty { return message }
      switch (status, code) {
      case (403, _):
        return "当前设备没有文件上传权限"
      case (413, _):
        return "文件分片过大，请重试"
      default:
        return "上传失败（HTTP \(status)）"
      }
    }
  }
}

public enum ImageAttachmentPolicy {
  public static let allowedMediaTypes: Set<String> = [
    "image/png", "image/jpeg", "image/webp", "image/gif",
  ]
}

extension MobileClient {
  private struct UploadBeginResponse: Decodable {
    let ok: Bool
    let uploadId: String
    let chunkSize: Int
    let maxChunkSize: Int?
  }

  private struct UploadChunkResponse: Decodable {
    let ok: Bool
    let received: Int
    let receivedBytes: Int64?
  }

  private struct UploadFinishResponse: Decodable {
    let ok: Bool
    let uploadId: String
    let path: String
    let name: String
    let bytes: Int64
  }

  private struct UploadWireError: Decodable {
    struct Body: Decodable {
      let code: String?
      let message: String?
    }
    let error: Body?
  }

  private struct UploadListWrapper: Decodable {
    let env: Envelope?
  }

  private func uploadRequest<T: Decodable>(
    _ endpoint: String, payload: [String: Any], timeout: TimeInterval = 60, as type: T.Type
  ) async throws -> T {
    let body = try JSONSerialization.data(withJSONObject: payload)
    let (req, suffix) = try prepare(endpoint, query: [], body: body, timeout: timeout)
    let (data, response) = try await Self.network.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      let decoded = try? JSONDecoder().decode(UploadWireError.self, from: data)
      throw UploadError.http(
        status: code,
        code: decoded?.error?.code,
        message: decoded?.error?.message)
    }
    let decoder = JSONDecoder()
    let wire =
      try decoder.decode(UploadListWrapper.self, from: data).env
      ?? decoder.decode(Envelope.self, from: data)
    let plain = try wire.open(key: down, aad: "v2|down|\(req.httpMethod ?? "POST")|\(suffix)")
    return try decoder.decode(type, from: plain)
  }

  /// Uploads an in-memory payload (e.g. a normalized image) using v2 chunked JSON upload.
  public func uploadFile(
    data: Data,
    fileName: String,
    sessionID: String,
    onProgress: (@Sendable (UploadProgress) -> Void)? = nil
  ) async throws -> UploadReceipt {
    let safeName = HostFileLink.sanitizeFilename(fileName)
    let total = Int64(data.count)
    let begin = try await uploadRequest(
      "upload/begin",
      payload: ["name": safeName, "sessionId": sessionID, "size": total],
      as: UploadBeginResponse.self)
    guard begin.ok, !begin.uploadId.isEmpty else { throw UploadError.invalidEnvelope }
    let chunkSize = max(64 * 1024, min(begin.chunkSize, 1024 * 1024))
    var sent: Int64 = 0
    var index = 0
    var offset = data.startIndex
    do {
      if data.isEmpty {
        let ack = try await uploadRequest(
          "upload/chunk",
          payload: ["uploadId": begin.uploadId, "index": 0, "data": ""],
          as: UploadChunkResponse.self)
        guard ack.ok else { throw UploadError.invalidEnvelope }
      } else {
        while offset < data.endIndex {
          try Task.checkCancellation()
          let end = min(data.endIndex, offset + chunkSize)
          let slice = Data(data[offset..<end])
          let ack = try await uploadRequest(
            "upload/chunk",
            payload: [
              "uploadId": begin.uploadId,
              "index": index,
              "data": slice.base64EncodedString(),
            ],
            as: UploadChunkResponse.self)
          guard ack.ok else { throw UploadError.invalidEnvelope }
          offset = end
          index += 1
          sent += Int64(slice.count)
          onProgress?(UploadProgress(sentBytes: sent, totalBytes: total))
        }
      }
      let finished = try await uploadRequest(
        "upload/finish",
        payload: ["uploadId": begin.uploadId],
        timeout: 120,
        as: UploadFinishResponse.self)
      guard finished.ok else { throw UploadError.invalidEnvelope }
      return UploadReceipt(
        uploadId: finished.uploadId,
        path: finished.path,
        name: finished.name,
        bytes: finished.bytes)
    } catch {
      await abortUpload(uploadId: begin.uploadId)
      throw error
    }
  }

  /// Streams a local file from disk into the host's session inbox bucket using v2 chunked JSON upload.
  public func uploadFile(
    from fileURL: URL,
    fileName: String,
    sessionID: String,
    onProgress: (@Sendable (UploadProgress) -> Void)? = nil
  ) async throws -> UploadReceipt {
    guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
      values.isRegularFile == true
    else {
      throw UploadError.unreadableFile
    }
    let total = Int64(values.fileSize ?? 0)
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: fileURL)
    } catch {
      throw UploadError.unreadableFile
    }
    defer { try? handle.close() }

    let safeName = HostFileLink.sanitizeFilename(fileName)
    let begin = try await uploadRequest(
      "upload/begin",
      payload: ["name": safeName, "sessionId": sessionID, "size": total],
      as: UploadBeginResponse.self)
    guard begin.ok, !begin.uploadId.isEmpty else { throw UploadError.invalidEnvelope }
    let chunkSize = max(64 * 1024, min(begin.chunkSize, 1024 * 1024))
    var sent: Int64 = 0
    var index = 0
    do {
      if total == 0 {
        let ack = try await uploadRequest(
          "upload/chunk",
          payload: ["uploadId": begin.uploadId, "index": 0, "data": ""],
          as: UploadChunkResponse.self)
        guard ack.ok else { throw UploadError.invalidEnvelope }
      } else {
        while true {
          try Task.checkCancellation()
          guard let slice = try handle.read(upToCount: chunkSize), !slice.isEmpty else { break }
          let ack = try await uploadRequest(
            "upload/chunk",
            payload: [
              "uploadId": begin.uploadId,
              "index": index,
              "data": slice.base64EncodedString(),
            ],
            as: UploadChunkResponse.self)
          guard ack.ok else { throw UploadError.invalidEnvelope }
          index += 1
          sent += Int64(slice.count)
          onProgress?(UploadProgress(sentBytes: sent, totalBytes: total))
        }
      }
      let finished = try await uploadRequest(
        "upload/finish",
        payload: ["uploadId": begin.uploadId],
        timeout: 120,
        as: UploadFinishResponse.self)
      guard finished.ok else { throw UploadError.invalidEnvelope }
      return UploadReceipt(
        uploadId: finished.uploadId,
        path: finished.path,
        name: finished.name,
        bytes: finished.bytes)
    } catch {
      await abortUpload(uploadId: begin.uploadId)
      throw error
    }
  }

  public func abortUpload(uploadId: String) async {
    struct Ack: Decodable { let ok: Bool }
    _ = try? await uploadRequest(
      "upload/abort", payload: ["uploadId": uploadId], timeout: 10, as: Ack.self)
  }

  /// Downloads and decrypts a message image attachment via `POST session/attachment` (`raw: true`).
  public func downloadImageAttachment(
    in chat: Conversation, attachmentId: String
  ) async throws -> (data: Data, contentType: String) {
    try await fetchEncryptedImage(
      endpoint: "session/attachment",
      payload: ["sessionId": chat.id, "attachmentId": attachmentId, "raw": true])
  }

  /// Downloads and decrypts an inline Markdown local image via `POST session/local-image` (`raw: true`).
  public func downloadLocalImage(id: String) async throws -> (data: Data, contentType: String) {
    try await fetchEncryptedImage(
      endpoint: "session/local-image",
      payload: ["id": id, "raw": true])
  }

  private func fetchEncryptedImage(
    endpoint: String, payload: [String: Any]
  ) async throws -> (data: Data, contentType: String) {
    let body = try JSONSerialization.data(withJSONObject: payload)
    var (req, suffix) = try prepare(endpoint, query: [], body: body)
    req.timeoutInterval = 60
    let parts = suffix.split(separator: "|", omittingEmptySubsequences: false)
    guard parts.count == 3 else { throw FilePreviewError.invalidEnvelope }
    let requestNonce = String(parts[2])
    let aadPath = req.url.map(HostFileLink.signedPath(of:)) ?? String(parts[0])

    let (cipherData, response) = try await Self.network.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      throw FilePreviewError.invalidEnvelope
    }
    guard (200..<300).contains(http.statusCode) else {
      struct WireError: Decodable {
        struct Body: Decodable {
          let code: String?
          let message: String?
        }
        let error: Body?
      }
      let decoded = try? JSONDecoder().decode(WireError.self, from: cipherData)
      throw FilePreviewError.http(
        status: http.statusCode,
        code: decoded?.error?.code,
        message: decoded?.error?.message)
    }
    let wireType = (http.value(forHTTPHeaderField: "content-type") ?? "").lowercased()
    guard wireType.contains("application/x-dsh-e2ee-chunks") else {
      throw FilePreviewError.invalidEnvelope
    }
    let contentType = http.value(forHTTPHeaderField: "x-dsh-content-type") ?? "image/png"
    let plain: Data
    do {
      plain = try V2.openFileChunks(cipherData, key: down, path: aadPath, nonce: requestNonce)
    } catch {
      throw FilePreviewError.invalidEnvelope
    }
    return (plain, contentType)
  }
}
