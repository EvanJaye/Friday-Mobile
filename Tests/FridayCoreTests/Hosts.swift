import Foundation
import Testing

@testable import FridayCore

@Test func pairingInput() throws {
  let ticket = Data(repeating: 42, count: 32).url64
  let json =
    #"{"instanceId":"mac-a","proto":2,"ticket":"\#(ticket)","name":"Mac & Mini","relayUrl":"https://relay.example.com","lanUrls":["http://192.168.1.1:51887","http://example.org","file:///tmp"]}"#
  var uri = URLComponents(string: "dshpair://v1")!
  uri.queryItems = [.init(name: "data", value: json)]
  let parsed = try Invite(uri.string!)
  #expect(parsed.name == "Mac & Mini")
  #expect(
    parsed.endpoints.map(\.absoluteString) == [
      "http://192.168.1.1:51887", "https://relay.example.com",
    ])
  #expect(parsed.candidates.map(\.kind) == [.lan, .relay])
  #expect(throws: (any Error).self) {
    try Invite(json.replacingOccurrences(of: ticket, with: "short"))
  }
  #expect(throws: (any Error).self) { try Invite("dshpair://v1?data=123") }
}

#if os(macOS)
  import Vision
  import CoreImage
  @Test(.enabled(if: ProcessInfo.processInfo.environment["FRIDAY_P1"] == "1"))
  func keychainIsolation() throws {
    let vault = HostVault(service: "app.friday.tests." + UUID().uuidString)
    func host(_ id: String) -> FridayCore.Host {
      Host(
        name: id,
        credential: Credential(
          base: URL(string: "https://relay.example.com")!, instance: id, device: id, token: id,
          keyID: id, secret: Data(repeating: 1, count: 32)))
    }
    defer {
      try? vault.remove("a")
      try? vault.remove("b")
    }
    try vault.save(host("a"))
    try vault.save(host("b"))
    var updated = host("a")
    updated.name = "A"
    try vault.save(updated)
    let all = try vault.load()
    #expect(all.count == 2)
    #expect(all.first { $0.id == "a" }?.name == "A")
    try vault.remove("a")
    #expect(try vault.load().map(\.id) == ["b"])
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["FRIDAY_P1"] == "1"))
  func labPairing() async throws {
    let env = ProcessInfo.processInfo.environment
    let labDir = try #require(env["FRIDAY_LAB_DIR"])
    let relayURL = try #require(env["FRIDAY_RELAY_URL"])
    let expectedInstance = try #require(env["FRIDAY_INSTANCE_ID"])
    let lab = URL(fileURLWithPath: labDir)
    let process = Process()
    process.currentDirectoryURL = lab
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "node", "-e",
      "const plugin=require('./dsh-home/profiles/desktop/node_modules/dsh-mobile-plugin/lib/relay/pairing-payload.cjs');process.stdout.write(plugin.pairingPayload(require('./dsh-home/relay.json')).text)",
    ]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let text = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    // Exercise the full QR image round trip without persisting the pairing ticket.
    let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
    filter.setValue(text, forKey: "inputMessage")
    let qr = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    let image = qr.composited(over: CIImage(color: .white)).cropped(
      to: qr.extent.insetBy(dx: -40, dy: -40))
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(ciImage: image).perform([request])
    let scanned = try #require(request.results?.first?.payloadStringValue)
    let invite = try Invite(scanned)
    let relay = try #require(URL(string: relayURL))
    try #require(invite.id == expectedInstance)
    let service = "app.friday.tests." + UUID().uuidString
    let vault = HostVault(service: service)
    let host = try await invite.pair(at: relay)
    defer { try? vault.remove(host.id) }
    do {
      try vault.save(host)
      let saved = try #require(try HostVault(service: service).load().first)
      try await saved.client.checkStatus()
      let items = try await saved.client.workspaces()
      let path = lab.appending(path: "default-workspace").path
      #expect(items.contains { $0.path == path })
      if ProcessInfo.processInfo.environment["FRIDAY_P2"] == "1" {
        let workspace = try #require(items.first { $0.path == path })
        let chats = try await saved.client.sessions(in: workspace, known: items)
        for child in chats where child.origin == "subagent" {
          _ = try await saved.client.messages(child)
        }
        var tested = false
        for chat in chats where workspace.sessionIds?.contains(chat.id) == true {
          let page = try await saved.client.messages(chat)
          guard page.hasMore, let cursor = page.oldestSeq else { continue }
          let older = try await saved.client.messages(chat, before: cursor)
          var history = History()
          history.prepend(page)
          history.prepend(older)
          #expect((older.oldestSeq ?? cursor) < cursor)
          #expect(history.messages.count > page.items.count)
          let seq = history.messages.compactMap(\.seq)
          #expect(seq == seq.sorted())
          print(
            "Verified", chats.count, "sessions and", history.messages.count,
            "messages across two pages")
          tested = true
          break
        }
        #expect(tested)
      }
      print("Verified status and", items.count, "workspaces after Keychain reload")
    } catch {
      try await host.client.revoke()
      throw error
    }
    try await host.client.revoke()
    do {
      try await host.client.checkStatus()
      Issue.record("Revoked device is still online")
    } catch RelayError.http(let code) {
      #expect(code == 401 || code == 403)
    }
    try vault.remove(host.id)
    #expect(try vault.load().isEmpty)
  }
#endif
