#if os(macOS)
  import Foundation
  import Testing
  import FridayCore

  private struct Config: Decodable { let instanceId, relayUrl, pairingTicket: String }
  private struct Status: Decodable { let instanceId, tunnelGuard: String }
  private struct ListResult<T: Decodable>: Decodable { let items: [T] }
  private struct Workspace: Decodable { let workspaceId, path: String }
  private struct Session: Decodable {
    let sessionId: String
    let cwd: String?
  }
  private struct Message: Decodable {
    let role: String
    let text: String?
  }
  private struct Receipt: Decodable { let accepted: Bool }
  private struct Revocation: Decodable { let revoked: Bool }
  private struct Event: Decodable {
    let type: String
    let seq: Int?
  }

  private actor Turn {
    var sent = false
    var replySeq: Int?
    func accept(_ data: Data, client: MobileClient, id: String, replay: Bool) async throws -> Bool {
      if !sent && !replay {
        sent = true
        let body = try JSONSerialization.data(withJSONObject: [
          "sessionId": id, "clientMessageId": UUID().uuidString,
          "content": [["type": "text", "text": "仅回复 SWIFT_OK，不调用工具，不记录记忆。"]],
        ])
        let receipt = try await client.request("session/send", body: body, as: Receipt.self)
        try #require(receipt.accepted)
      }
      let event = try JSONDecoder().decode(Event.self, from: data)
      if event.type == "assistant/message",
        String(decoding: data, as: UTF8.self).contains("SWIFT_OK")
      {
        replySeq = event.seq
        print(replay ? "Replay verified" : "Live reply verified")
      }
      return event.type != "turn/end"
    }
  }

  private func exercise(_ client: MobileClient, instance: String, path: String) async throws {
    let status = try await client.request("status", as: Status.self)
    try #require(status.instanceId == instance && status.tunnelGuard == "enforced")
    let workspaces = try await client.request("workspaces", as: ListResult<Workspace>.self).items
    let target = try #require(workspaces.first { $0.path == path })
    let sessions = try await client.request("sessions", as: ListResult<Session>.self).items
    print("Lab verified:", workspaces.count, "workspaces,", sessions.count, "sessions")
    let body = try JSONEncoder().encode(["cwd": target.path])
    let session = try await client.request("session/new", body: body, as: Session.self)
    try #require(session.cwd == path && !session.sessionId.isEmpty)
    let id = session.sessionId
    let live = Turn()
    try await client.stream(sessionID: id) {
      try await live.accept($0, client: client, id: id, replay: false)
    }
    let seq = await live.replySeq
    let cursor = try #require(seq)
    let replay = Turn()
    try await client.stream(sessionID: id, lastSeq: cursor - 1) {
      try await replay.accept($0, client: client, id: id, replay: true)
    }
    let repeated = await replay.replySeq
    #expect(repeated == cursor)
    let history = try await client.request(
      "session/messages", query: [.init(name: "sessionId", value: id)], as: ListResult<Message>.self
    )
    #expect(
      history.items.contains {
        $0.role == "assistant"
          && $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) == "SWIFT_OK"
      })
  }

  @Test(
    .enabled(
      if: ProcessInfo.processInfo.environment["FRIDAY_LAB_E2E"] == "1"
        || ProcessInfo.processInfo.environment["FRIDAY_P3"] == "1"),
    .timeLimit(.minutes(2)))
  func labRelay() async throws {
    let env = ProcessInfo.processInfo.environment
    let labDir = try #require(env["FRIDAY_LAB_DIR"])
    let relayURL = try #require(env["FRIDAY_RELAY_URL"])
    let instance = try #require(env["FRIDAY_INSTANCE_ID"])
    let root = URL(fileURLWithPath: labDir)
    let config = try JSONDecoder().decode(
      Config.self, from: Data(contentsOf: root.appending(path: "dsh-home/relay.json")))
    let relay = try #require(URL(string: relayURL))
    try #require(config.instanceId == instance && config.relayUrl == relay.absoluteString)
    let client = try await MobileClient.pair(
      relay: relay, instance: instance, ticket: config.pairingTicket, name: "FridayCore Lab")
    func revoke() async throws {
      let result = try await client.request(
        "device-credential/revoke", body: Data("{}".utf8), as: Revocation.self)
      #expect(result.revoked)
    }
    do {
      let path = root.appending(path: "default-workspace").path
      if ProcessInfo.processInfo.environment["FRIDAY_P3"] == "1" {
        try await client.checkStatus()
        try await exerciseChat(client, path: path)
      } else {
        try await exercise(client, instance: instance, path: path)
      }
    } catch {
      try await revoke()
      throw error
    }
    try await revoke()
  }
#endif
