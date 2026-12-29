import CryptoKit
import Foundation
import Testing

@testable import FridayCore

@Test func officialVectors() throws {
  let url = try #require(Bundle.module.url(forResource: "e2ee-vectors", withExtension: "json"))
  let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
  let i = json["inputs"] as! [String: Any]
  let e = json["expect"] as! [String: String]
  func input(_ name: String) -> String { i[name] as! String }
  func bytes(_ name: String) -> Data {
    var s = input(name)[...]
    var data = Data()
    while !s.isEmpty {
      data.append(UInt8(s.prefix(2), radix: 16)!)
      s = s.dropFirst(2)
    }
    return data
  }
  let id = input("instanceId")
  let device = bytes("deviceKey")
  let pair = V2.key(bytes("ticket"), "dsh-pair-v2", salt: id)
  let up = V2.key(device, "dsh-v2|up")
  let down = V2.key(device, "dsh-v2|down")
  let sig = V2.key(device, "dsh-v2|sig")
  for (name, key) in ["pairKey": pair, "keyUp": up, "keyDown": down, "keySig": sig] {
    let hex = key.withUnsafeBytes { Data($0).hex }
    #expect(hex == e[name])
  }
  let path = input("requestPath")
  let method = input("requestMethod")
  let ts = String(i["requestTs"] as! Int)
  let nonce = bytes("bodyNonce").url64
  func verify(_ key: SymmetricKey, _ plain: String, _ iv: String, _ aad: String, _ expected: String)
    throws -> Data
  {
    let data = Data(input(plain).utf8)
    let sealed = try V2.seal(data, key: key, aad: aad, nonce: AES.GCM.Nonce(data: bytes(iv)))
    #expect(sealed.hex == e[expected])
    #expect(try V2.open(sealed, key: key, aad: aad) == data)
    #expect(throws: (any Error).self) { try V2.open(sealed, key: key, aad: aad + "!") }
    var changed = sealed
    changed[12] ^= 1
    #expect(throws: (any Error).self) { try V2.open(changed, key: key, aad: aad) }
    return sealed
  }
  _ = try verify(pair, "pairPlain", "pairNonce", "pair|v2|\(id)", "pairSealed")
  let sealed = try verify(up, "bodyPlain", "bodyNonce", "v2|up|\(method)|\(path)", "upSealed")
  _ = try verify(
    down, "responsePlain", "downNonce", "v2|down|\(method)|\(path)|\(ts)|\(nonce)", "downSealed")
  _ = try verify(up, "paramsPlain", "paramsNonce", "v2|params|\(ts)|\(nonce)", "paramsSealed")
  let canonical = V2.canonical(method, path, input("requestQuery"), ts, nonce, V2.body(sealed))
  #expect(canonical == e["canonical"])
  #expect(V2.sign(canonical, key: sig) == e["signature"])
}
