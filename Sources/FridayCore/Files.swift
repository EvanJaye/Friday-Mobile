import Foundation

public struct DownloadedFile: Identifiable, Sendable, Equatable {
  public let id: String
  public let localURL: URL
  public let remotePath: String
  public let name: String
  public let contentType: String
  public let size: Int64

  public init(
    id: String = UUID().uuidString,
    localURL: URL,
    remotePath: String,
    name: String,
    contentType: String,
    size: Int64
  ) {
    self.id = id
    self.localURL = localURL
    self.remotePath = remotePath
    self.name = name
    self.contentType = contentType
    self.size = size
  }

  public var fileExtension: String {
    (name as NSString).pathExtension.lowercased()
  }

  public var isUniverDocument: Bool {
    fileExtension == "univer"
  }
}

public enum FilePreviewError: Error, LocalizedError, Equatable, Sendable {
  case invalidPath
  case http(status: Int, code: String?, message: String?)
  case invalidEnvelope
  case sizeMismatch(expected: Int64, actual: Int64)

  public var errorDescription: String? {
    switch self {
    case .invalidPath:
      return "无效的文件路径"
    case .http(let status, let code, let message):
      if let message, !message.isEmpty { return message }
      switch (status, code) {
      case (403, _):
        return "这个文件不在当前允许访问的工作区范围里"
      case (404, _):
        return "文件已不在这台电脑上了"
      default:
        return "文件下载失败（HTTP \(status)）"
      }
    case .invalidEnvelope:
      return "文件传输校验失败，请重试"
    case .sizeMismatch:
      return "文件下载不完整，请重试"
    }
  }
}

public enum HostFileLink {
  /// Returns the decoded host file path for local Markdown links, or `nil` for web/anchor URLs.
  public static func resolvePath(from url: URL) -> String? {
    if url.isFileURL {
      let decoded = url.path(percentEncoded: false)
      return decoded.isEmpty ? nil : decoded
    }
    guard url.scheme == nil else { return nil }
    let decoded = url.path(percentEncoded: false)
    guard !decoded.isEmpty else { return nil }
    return decoded
  }

  public static func sanitizeFilename(_ raw: String) -> String {
    let base = (raw as NSString).lastPathComponent
      .replacingOccurrences(of: "\0", with: "")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if base.isEmpty || base == "." || base == ".." {
      return "file"
    }
    return base
  }

  public static func signedPath(of url: URL) -> String {
    let raw = url.path
    let marker = "/api/mobile/v1/"
    if let range = raw.range(of: marker) {
      return String(raw[range.lowerBound...])
    }
    return raw
  }

  public static func isTextLike(extension ext: String, contentType: String) -> Bool {
    let mime = contentType.lowercased()
    if mime.hasPrefix("text/") || mime == "application/json" || mime == "application/xml" {
      return true
    }
    let known: Set<String> = [
      "txt", "md", "markdown", "log", "json", "csv", "tsv", "yml", "yaml", "toml", "ini", "conf",
      "xml", "svg", "css", "js", "jsx", "ts", "tsx", "mjs", "cjs", "py", "rb", "go", "rs", "java",
      "kt", "swift", "c", "h", "cpp", "sh", "bash", "zsh", "sql", "patch", "diff",
    ]
    return known.contains(ext.lowercased())
  }
}

extension MobileClient {
  /// Downloads and decrypts a host file referenced inside a conversation into a local temp URL.
  /// Tries `session/file` first, then falls back to `file/read` on 403 for absolute paths.
  public func downloadFile(
    in chat: Conversation, path: String, to destinationDirectory: URL? = nil
  ) async throws -> DownloadedFile {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw FilePreviewError.invalidPath }

    do {
      return try await fetchEncryptedFile(
        endpoint: "session/file",
        payload: ["sessionId": chat.id, "path": trimmed],
        remotePath: trimmed,
        destinationDirectory: destinationDirectory)
    } catch FilePreviewError.http(status: 403, code: _, message: _)
      where trimmed.hasPrefix("/")
    {
      return try await fetchEncryptedFile(
        endpoint: "file/read",
        payload: ["path": trimmed, "sessionId": chat.id],
        remotePath: trimmed,
        destinationDirectory: destinationDirectory)
    }
  }

  private func fetchEncryptedFile(
    endpoint: String,
    payload: [String: String],
    remotePath: String,
    destinationDirectory: URL?
  ) async throws -> DownloadedFile {
    let body = try JSONSerialization.data(withJSONObject: payload)
    var (req, suffix) = try prepare(endpoint, query: [], body: body)
    req.timeoutInterval = 120
    let parts = suffix.split(separator: "|", omittingEmptySubsequences: false)
    guard parts.count == 3 else { throw FilePreviewError.invalidEnvelope }
    let requestNonce = String(parts[2])
    let aadPath = req.url.map(HostFileLink.signedPath(of:)) ?? String(parts[0])

    let (tempCipherURL, response) = try await Self.network.download(for: req)
    defer { try? FileManager.default.removeItem(at: tempCipherURL) }

    guard let http = response as? HTTPURLResponse else {
      throw FilePreviewError.invalidEnvelope
    }
    guard (200..<300).contains(http.statusCode) else {
      let errData = (try? Data(contentsOf: tempCipherURL)) ?? Data()
      struct WireError: Decodable {
        struct Body: Decodable {
          let code: String?
          let message: String?
        }
        let error: Body?
      }
      let decoded = try? JSONDecoder().decode(WireError.self, from: errData)
      throw FilePreviewError.http(
        status: http.statusCode,
        code: decoded?.error?.code,
        message: decoded?.error?.message)
    }

    let wireType = (http.value(forHTTPHeaderField: "content-type") ?? "").lowercased()
    guard wireType.contains("application/x-dsh-e2ee-chunks") else {
      throw FilePreviewError.invalidEnvelope
    }
    let realContentType =
      http.value(forHTTPHeaderField: "x-dsh-content-type") ?? "application/octet-stream"
    let expectedSize = http.value(forHTTPHeaderField: "x-dsh-file-size").flatMap(Int64.init)

    let filename = HostFileLink.sanitizeFilename(remotePath)
    let folder =
      destinationDirectory
      ?? FileManager.default.temporaryDirectory
      .appending(path: "friday-preview")
      .appending(path: UUID().uuidString)
    let destinationURL = folder.appending(path: filename)

    let actualSize: Int64
    do {
      actualSize = try V2.openFileChunks(
        from: tempCipherURL,
        to: destinationURL,
        key: down,
        path: aadPath,
        nonce: requestNonce)
    } catch {
      throw FilePreviewError.invalidEnvelope
    }

    if let expectedSize, actualSize != expectedSize {
      try? FileManager.default.removeItem(at: destinationURL)
      throw FilePreviewError.sizeMismatch(expected: expectedSize, actual: actualSize)
    }

    return DownloadedFile(
      localURL: destinationURL,
      remotePath: remotePath,
      name: filename,
      contentType: realContentType,
      size: actualSize)
  }
}
