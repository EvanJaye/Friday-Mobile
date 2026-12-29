import AVFoundation
import FridayCore
import SwiftUI
import VisionKit

struct Pairing: View {
  @Environment(\.dismiss) private var dismiss
  @State private var scanning = false
  @State private var input = ""
  @State private var invite: Invite?
  @State private var endpoint: URL?
  @State private var message = ""
  @State private var busy = false
  let existing: Set<String>
  let save: (Host) throws -> Void

  var body: some View {
    NavigationStack {
      Form {
        if let invite {
          Section("确认电脑") {
            LabeledContent("名称", value: invite.name)
            LabeledContent("实例", value: invite.id).font(.caption.monospaced())
            Picker("连接地址", selection: $endpoint) {
              ForEach(invite.endpoints, id: \.self) { url in
                Text(url.absoluteString).tag(Optional(url))
              }
            }.pickerStyle(.inline)
          }
          Section {
            Button(busy ? "正在连接…" : "确认配对") { Task { await connect(invite) } }
            Button("重新扫描") {
              self.invite = nil
              message = ""
            }
          } footer: {
            Text("请与电脑面板核对地址，仅连接可信的电脑与中转。")
          }
        } else {
          Section {
            Button {
              Task { await scan() }
            } label: {
              Label("扫描二维码", systemImage: "qrcode.viewfinder")
            }
          } footer: {
            Text("在电脑上打开移动端插件的配对面板。")
          }
          Section("手动输入") {
            SecureField("粘贴 dshpair:// 链接", text: $input).textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            Button("读取配对信息") { parse(input) }.disabled(input.isEmpty)
          }
        }
        if !message.isEmpty { Text(message).foregroundStyle(.red) }
      }.disabled(busy).navigationTitle("添加电脑")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
        }
        .fullScreenCover(isPresented: $scanning) {
          ZStack(alignment: .topTrailing) {
            Scanner { value in
              scanning = false
              if let value { parse(value) } else { message = "相机不可用，请粘贴配对链接。" }
            }
            Button("取消") { scanning = false }.buttonStyle(.borderedProminent).padding()
          }
        }
    }.interactiveDismissDisabled(busy)
  }
  private func scan() async {
    guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
      DataScannerViewController.isAvailable
    else {
      message = "无法使用相机，请检查权限或粘贴配对链接。"
      return
    }
    scanning = true
  }
  private func parse(_ raw: String) {
    input = ""
    guard let parsed = try? Invite(raw) else {
      message = "无法读取 v2 配对码，请确认包含局域网或 HTTPS 地址。"
      return
    }
    guard !existing.contains(parsed.id) else {
      message = "已添加这台电脑。如需重新配对，请先移除旧记录。"
      return
    }
    message = ""
    endpoint = parsed.endpoints.first
    invite = parsed
  }
  private func connect(_ invite: Invite) async {
    guard let endpoint, !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let host = try await invite.pair(at: endpoint)
      do { try save(host) } catch {
        try? await host.client.revoke()
        message = "无法保存到钥匙串，请解锁设备后重试。"
        return
      }
      dismiss()
    } catch { message = "配对失败，请检查地址、电脑在线状态和二维码有效期。" }
  }
}

private struct Scanner: UIViewControllerRepresentable {
  let finish: (String?) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(finish) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let camera = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
    camera.delegate = context.coordinator
    Task { @MainActor in do { try camera.startScanning() } catch { context.coordinator.done(nil) } }
    return camera
  }
  func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
    vc.stopScanning()
  }
  @MainActor final class Coordinator: DataScannerViewControllerDelegate {
    var completion: ((String?) -> Void)?
    init(_ callback: @escaping (String?) -> Void) { completion = callback }
    func done(_ text: String?) {
      let callback = completion
      completion = nil
      callback?(text)
    }
    func dataScanner(
      _ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let item) in addedItems {
        if let text = item.payloadStringValue {
          scanner.stopScanning()
          done(text)
          return
        }
      }
    }
    func dataScanner(
      _ scanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) { done(nil) }
  }
}
