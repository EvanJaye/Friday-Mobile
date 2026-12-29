import FridayCore
import QuickLook
import SwiftUI
import UIKit

private struct OpenHostFileKey: EnvironmentKey {
  static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

extension EnvironmentValues {
  var openHostFile: (@MainActor @Sendable (String) -> Void)? {
    get { self[OpenHostFileKey.self] }
    set { self[OpenHostFileKey.self] = newValue }
  }
}

struct FilePreviewSheet: View {
  let file: DownloadedFile
  @Environment(\.dismiss) private var dismiss

  private var textContent: String? {
    guard !file.isUniverDocument, file.size <= 2_000_000,
      HostFileLink.isTextLike(extension: file.fileExtension, contentType: file.contentType)
    else { return nil }
    return try? String(contentsOf: file.localURL, encoding: .utf8)
  }

  private var canQuickLook: Bool {
    !file.isUniverDocument && QLPreviewController.canPreview(file.localURL as QLPreviewItem)
  }

  var body: some View {
    if canQuickLook {
      QuickLookContainer(file: file, onClose: { dismiss() })
        .ignoresSafeArea()
    } else if let textContent {
      NavigationStack {
        ScrollView {
          Text(textContent)
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("完成") { dismiss() }
          }
          ToolbarItemGroup(placement: .primaryAction) {
            Button {
              UIPasteboard.general.string = textContent
            } label: {
              Image(systemName: "doc.on.doc")
            }
            .accessibilityLabel("复制内容")
            ShareLink(item: file.localURL) {
              Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("分享或保存文件")
          }
        }
      }
    } else {
      UnsupportedFileSheet(file: file, onClose: { dismiss() })
    }
  }
}

private struct UnsupportedFileSheet: View {
  let file: DownloadedFile
  let onClose: () -> Void

  private var formattedSize: String {
    ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 20) {
        Spacer(minLength: 24)
        Image(systemName: file.isUniverDocument ? "doc.richtext" : "doc")
          .font(.system(size: 52))
          .foregroundStyle(.secondary)
        VStack(spacing: 8) {
          Text(file.name)
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
          Text(
            "\(file.fileExtension.isEmpty ? "文件" : file.fileExtension.uppercased()) · \(formattedSize)"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
        }
        Text(
          file.isUniverDocument
            ? ".univer 是 Univer 可编辑源文件（SQLite 数据库格式），手机端暂不支持直接渲染。你可以分享或保存后在桌面端打开，或查看同会话生成的 .pptx 文件。"
            : "当前文件格式暂不支持在应用内直接预览，你可以分享到其他应用或保存到「文件」中查看。"
        )
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        ShareLink(item: file.localURL) {
          Label("分享 / 存储到文件", systemImage: "square.and.arrow.up")
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .padding(.horizontal, 28)
        Spacer()
      }
      .navigationTitle("文件信息")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("完成") { onClose() }
        }
      }
    }
  }
}

private struct QuickLookContainer: UIViewControllerRepresentable {
  let file: DownloadedFile
  let onClose: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(url: file.localURL, title: file.name, onClose: onClose)
  }

  func makeUIViewController(context: Context) -> UINavigationController {
    let preview = QLPreviewController()
    preview.dataSource = context.coordinator
    preview.navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .done,
      target: context.coordinator,
      action: #selector(Coordinator.close))
    let nav = UINavigationController(rootViewController: preview)
    return nav
  }

  func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

  final class Coordinator: NSObject, QLPreviewControllerDataSource {
    private let item: PreviewItem
    private let onClose: () -> Void

    init(url: URL, title: String, onClose: @escaping () -> Void) {
      self.item = PreviewItem(url: url, title: title)
      self.onClose = onClose
    }

    @objc func close() {
      onClose()
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> any QLPreviewItem
    {
      item
    }
  }

  private final class PreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
      self.previewItemURL = url
      self.previewItemTitle = title
    }
  }
}

struct FileDownloadOverlay: View {
  let fileName: String
  let onCancel: () -> Void

  var body: some View {
    VStack(spacing: 12) {
      ProgressView()
      Text("正在准备预览…")
        .font(.subheadline.weight(.medium))
      Text(fileName)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.center)
      Button("取消", action: onCancel)
        .font(.caption.weight(.medium))
        .padding(.top, 2)
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 20)
    .frame(maxWidth: 260)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .stroke(Color(.separator).opacity(0.35), lineWidth: 0.75)
    )
    .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
  }
}
