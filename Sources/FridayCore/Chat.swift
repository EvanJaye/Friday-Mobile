import Foundation

public struct Approval: Decodable, Identifiable, Sendable, Equatable {
  public let sessionId, rpcId, approvalId: String
  public let toolName, reason, fact, command: String?
  public var id: String { rpcId }
}

public enum Decision: String, Sendable {
  case allowOnce = "allowed-once"
  case reject = "rejected"
}

public enum ChatEvent: Sendable, Equatable {
  case start
  case delta(String)
  case message, finished, resync
  case approval(Approval)
  case resolved(String, outcome: String? = nil, reason: String? = nil)
  case other
  public init(data: Data, sessionID: String) throws {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let type = obj["type"] as? String,
      (obj["sessionId"] as? String ?? sessionID) == sessionID
    else {
      self = .other
      return
    }
    let body = obj["data"] as? [String: Any]
    switch type {
    case "turn/start": self = .start
    case "turn/end": self = .finished
    case "session/resync-required": self = .resync
    case "assistant/message", "user/message": self = .message
    case "approval/requested", "approval/asked":
      guard let card = try? JSONDecoder().decode(Approval.self, from: data), !card.rpcId.isEmpty,
        !card.approvalId.isEmpty
      else {
        self = .other
        return
      }
      self = .approval(card)
    case "approval/resolved", "approval/decided":
      if let id = (obj["approvalId"] ?? body?["approvalId"] ?? body?["id"]) as? String {
        let outcome = (obj["outcome"] ?? body?["outcome"]) as? String
        let reason = (obj["reason"] ?? body?["reason"]) as? String
        self = .resolved(id, outcome: outcome, reason: reason)
      } else {
        self = .other
      }
    default:
      if let chunk = body?["chunk"] as? [String: Any], chunk["type"] as? String == "text-delta",
        let text = chunk["text"] as? String
      {
        self = .delta(text)
      } else {
        self = .other
      }
    }
  }
}

extension MobileClient {
  public func create(in workspace: Workspace) async throws -> Conversation {
    let body = try JSONEncoder().encode(["workspaceId": workspace.workspaceId])
    let session = try await request("session/new", body: body, as: Conversation.self)
    guard !session.id.isEmpty else { throw RelayError.invalidEnvelope }
    return session
  }
  private func submit(_ path: String, _ body: Data) async throws {
    struct Receipt: Decodable { let ok, accepted: Bool }
    let result = try await request(path, body: body, as: Receipt.self)
    guard result.ok && result.accepted else { throw RelayError.invalidEnvelope }
  }
  public func send(_ text: String, to id: String) async throws {
    try await send(text, uploadedImages: [], to: id)
  }
  public func send(
    _ text: String, uploadedImages: [UploadedImageRef], to id: String
  ) async throws {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || !uploadedImages.isEmpty else {
      throw RelayError.emptyMessage
    }
    var content: [[String: Any]] = []
    for image in uploadedImages {
      guard ImageAttachmentPolicy.allowedMediaTypes.contains(image.mediaType) else {
        throw UploadError.invalidMediaType
      }
      var block: [String: Any] = [
        "type": "image",
        "mediaType": image.mediaType,
        "uploadId": image.uploadId,
      ]
      if let name = image.name, !name.isEmpty {
        block["name"] = name
      }
      content.append(block)
    }
    if !trimmed.isEmpty {
      content.append(["type": "text", "text": text])
    }
    let body = try JSONSerialization.data(withJSONObject: [
      "sessionId": id, "clientMessageId": UUID().uuidString,
      "content": content,
    ])
    try await submit("session/send", body)
  }
  public func stop(_ id: String) async throws {
    try await submit("session/stop", JSONEncoder().encode(["sessionId": id]))
  }
  public func respond(_ decision: Decision, to card: Approval) async throws {
    try await submit(
      "approval/respond",
      JSONEncoder().encode([
        "sessionId": card.sessionId, "rpcId": card.rpcId, "approvalId": card.approvalId,
        "outcome": decision.rawValue,
      ]))
  }
}
