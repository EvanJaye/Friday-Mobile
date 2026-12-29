import Foundation
import Testing

@testable import FridayCore

@Test func routeNormalizationValidationAndSorting() {
  let rawLAN = URL(string: "http://192.168.1.20:51887/api/mobile/v1/")!
  #expect(RouteClassifier.normalizeBaseURL(rawLAN).absoluteString == "http://192.168.1.20:51887")

  // Allow RFC1918, .local, Tailscale CGNAT, and HTTPS; reject plain HTTP public hosts.
  #expect(RouteClassifier.validateCandidate("http://192.168.1.20:51887", kind: .custom)?.kind == .lan)
  #expect(RouteClassifier.validateCandidate("http://mac.local:51887", kind: .custom)?.kind == .lan)
  #expect(RouteClassifier.validateCandidate("http://100.88.1.2:51887", kind: .custom)?.kind == .overlay)
  #expect(RouteClassifier.validateCandidate("http://100.64.0.10:51887", kind: .lan)?.kind == .overlay)
  #expect(
    RouteClassifier.validateCandidate("https://demo.trycloudflare.com", kind: .custom)?.kind
      == .cloudflare)
  #expect(RouteClassifier.validateCandidate("http://example.com:51887", kind: .custom) == nil)
  #expect(RouteClassifier.validateCandidate("ftp://192.168.1.20", kind: .lan) == nil)

  let relay = RouteEndpoint(url: URL(string: "https://relay.example.com")!, kind: .relay)
  let cf = RouteEndpoint(url: URL(string: "https://abc.trycloudflare.com")!, kind: .cloudflare)
  let direct = RouteEndpoint(url: URL(string: "https://direct.example.com")!, kind: .direct)
  let tunnel = RouteEndpoint(url: TailcatIdentity.endpointURL(for: "tc1234567890abcdef"), kind: .tunnel)
  let overlay = RouteEndpoint(url: URL(string: "http://100.64.0.10:51887")!, kind: .overlay)
  let lan = RouteEndpoint(url: URL(string: "http://192.168.1.20:51887")!, kind: .lan)
  let lanDup = RouteEndpoint(url: URL(string: "http://192.168.1.20:51887/")!, kind: .relay)

  let sorted = RouteClassifier.dedupeAndSort([relay, cf, overlay, direct, tunnel, lan, lanDup])
  #expect(sorted == [lan, direct, tunnel, overlay, relay, cf])
}

@Test func routeSelectorAutoFallbackStickinessAndPinned() {
  let lan = RouteEndpoint(url: URL(string: "http://192.168.1.20:51887")!, kind: .lan)
  let relayA = RouteEndpoint(url: URL(string: "http://192.168.10.20:18788")!, kind: .relay)
  let relayB = RouteEndpoint(url: URL(string: "https://relay-b.example.com")!, kind: .relay)
  let cf = RouteEndpoint(url: URL(string: "https://abc.trycloudflare.com")!, kind: .cloudflare)
  let all = [lan, relayA, relayB, cf]

  // LAN beats relay even if relay has lower latency.
  let chosenLAN = RouteSelector.select(
    candidates: all,
    probes: [
      lan.id: .online(latencyMs: 35),
      relayA.id: .online(latencyMs: 8),
      relayB.id: .online(latencyMs: 120),
    ],
    mode: .auto,
    current: relayA)
  #expect(chosenLAN == lan)

  // Falls back to fastest online relay when LAN is offline.
  let fallback = RouteSelector.select(
    candidates: all,
    probes: [
      lan.id: .offline,
      relayA.id: .online(latencyMs: 25),
      relayB.id: .online(latencyMs: 18),
    ],
    mode: .auto,
    current: lan)
  #expect(fallback == relayB)

  // Stickiness prevents flapping between relays when delta < threshold.
  let sticky = RouteSelector.select(
    candidates: all,
    probes: [
      lan.id: .offline,
      relayA.id: .online(latencyMs: 60),
      relayB.id: .online(latencyMs: 20),
    ],
    mode: .auto,
    current: relayA,
    stickinessThresholdMs: 80)
  #expect(sticky == relayA)

  // Pinned mode keeps the user's chosen endpoint even when offline.
  let pinned = RouteSelector.select(
    candidates: all,
    probes: [
      lan.id: .offline,
      relayA.id: .online(latencyMs: 10),
    ],
    mode: .pinned(lan.url),
    current: relayA)
  #expect(pinned == lan)

  // Failover eligibility excludes auth and client errors.
  #expect(RouteSelector.shouldFailover(for: URLError(.timedOut)) == true)
  #expect(RouteSelector.shouldFailover(for: RelayError.http(503)) == true)
  #expect(RouteSelector.shouldFailover(for: RelayError.disconnected) == true)
  #expect(RouteSelector.shouldFailover(for: RelayError.http(401)) == false)
  #expect(RouteSelector.shouldFailover(for: RelayError.http(403)) == false)
  #expect(RouteSelector.shouldFailover(for: RelayError.http(404)) == false)
  #expect(RouteSelector.shouldFailover(for: CancellationError()) == false)
}

@Test func legacyHostDecodesAndUpdatesRoutes() throws {
  let legacyJSON = """
    {
      "name": "DSH Lab",
      "credential": {
        "base": "http://192.168.10.20:18788/api/mobile/v1",
        "instance": "inst-1",
        "device": "dev-1",
        "token": "tok-1",
        "keyID": "kid-1",
        "secret": "AQID"
      }
    }
    """
  let host = try JSONDecoder().decode(Host.self, from: Data(legacyJSON.utf8))
  #expect(host.selectionMode == .auto)
  #expect(host.endpoints.count == 1)
  #expect(host.endpoints[0].url.absoluteString == "http://192.168.10.20:18788")

  let lan = RouteEndpoint(url: URL(string: "http://192.168.1.50:51887")!, kind: .lan)
  let updated = host.updatingRoutes(host.endpoints + [lan], mode: .pinned(lan.url))
  #expect(updated.endpoints.map(\.kind) == [.lan, .custom])
  #expect(updated.selectionMode == .pinned(lan.url))
  #expect(updated.client(for: lan).requestBaseURL.absoluteString == "http://192.168.1.50:51887/api/mobile/v1")

  // Server-reported .relay overrides legacy/inferred entry for the same intranet URL.
  let discoveredRelay = RouteEndpoint(url: URL(string: "http://192.168.10.20:18788")!, kind: .relay)
  let merged = RouteClassifier.mergeEndpoints(existing: updated.endpoints, discovered: [discoveredRelay])
  #expect(merged.map(\.kind) == [.lan, .relay])

  let roundTripped = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(updated))
  #expect(roundTripped.selectionMode == .pinned(lan.url))
  #expect(roundTripped.endpoints == updated.endpoints)
}

@Test func inviteParsesCloudflareAndMultipleEndpoints() throws {
  let ticket = Data(repeating: 7, count: 32).url64
  let json =
    #"{"instanceId":"mac-b","proto":2,"ticket":"\#(ticket)","name":"Studio","relayUrl":"https://relay.example.com","directUrl":"https://direct.example.com","lanUrls":["http://192.168.1.10:51887"],"cloudflareUrl":"https://test.trycloudflare.com"}"#
  let invite = try Invite(json)
  #expect(invite.candidates.map(\.kind) == [.lan, .direct, .relay, .cloudflare])
}

@Test func tailcatIdentityAndHostEnrollment() throws {
  let validPub = "nodekey:" + String(repeating: "a", count: 64)
  #expect(TailcatIdentity.isValidPublicKey(validPub))
  #expect(!TailcatIdentity.isValidPublicKey("nodekey:short"))
  #expect(TailcatIdentity.isValidAddress("tc1234567890abcdef"))
  #expect(!TailcatIdentity.isValidAddress("http://example.com"))

  let base = Host(
    name: "DSH Lab",
    credential: Credential(
      base: URL(string: "http://192.168.10.20:18788/api/mobile/v1")!,
      instance: "inst-tc", device: "dev-1", token: "tok-1", keyID: "kid-1",
      secret: Data([1, 2, 3])))
  let enrolled = base.updatingTailcat(address: "tc1234567890abcdef", port: 48941)
  #expect(enrolled.tailcatPort == 48941)
  #expect(enrolled.endpoints.map(\.kind) == [.tunnel, .custom])
  #expect(enrolled.client(forLocalTunnelPort: 54321).requestBaseURL.absoluteString == "http://127.0.0.1:54321/api/mobile/v1")

  let roundTripped = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(enrolled))
  #expect(roundTripped.tailcatAddress == "tc1234567890abcdef")
  #expect(roundTripped.tailcatPort == 48941)
  #expect(roundTripped.tunnelEndpoint?.kind == .tunnel)
}
