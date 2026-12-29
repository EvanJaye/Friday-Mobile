import FridayCore
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Environment

struct FridayMediaContext: Sendable {
  let client: MobileClient
  let connection: HostConnection?
  let chat: Conversation
}

private struct FridayMediaContextKey: EnvironmentKey {
  static let defaultValue: FridayMediaContext? = nil
}

private struct OpenImagePreviewKey: EnvironmentKey {
  static let defaultValue: (@MainActor @Sendable (ImagePreviewItem) -> Void)? = nil
}

extension EnvironmentValues {
  var fridayMediaContext: FridayMediaContext? {
    get { self[FridayMediaContextKey.self] }
    set { self[FridayMediaContextKey.self] = newValue }
  }

  var openImagePreview: (@MainActor @Sendable (ImagePreviewItem) -> Void)? {
    get { self[OpenImagePreviewKey.self] }
    set { self[OpenImagePreviewKey.self] = newValue }
  }
}

// MARK: - Draft Attachment Models

enum DraftUploadState: Equatable {
  case idle
  case uploading(Double)
  case uploaded(UploadReceipt)
  case failed(String)

  var receipt: UploadReceipt? {
    if case .uploaded(let r) = self { return r }
    return nil
  }

  var isUploading: Bool {
    if case .uploading = self { return true }
    return false
  }
}

struct DraftAttachment: Identifiable {
  enum Payload {
    case image(mediaType: String, data: Data, thumbnail: UIImage, width: Int, height: Int)
    case file(localURL: URL, size: Int64, contentType: String?)
  }

  let id: UUID
  let name: String
  let payload: Payload
  var state: DraftUploadState = .idle

  var isImage: Bool {
    if case .image = payload { return true }
    return false
  }

  var imageMediaType: String? {
    if case .image(let mediaType, _, _, _, _) = payload { return mediaType }
    return nil
  }

  var thumbnail: UIImage? {
    if case .image(_, _, let thumb, _, _) = payload { return thumb }
    return nil
  }

  var byteCount: Int64 {
    switch payload {
    case .image(_, let data, _, _, _): Int64(data.count)
    case .file(_, let size, _): size
    }
  }

  var tempFileURL: URL? {
    if case .file(let url, _, _) = payload { return url }
    return nil
  }
}

struct PreparedImage: Sendable {
  let name: String
  let mediaType: String
  let data: Data
  let width: Int
  let height: Int
  let thumbnailData: Data
}

// MARK: - Image Preparation (ImageIO downscale + HEIC→JPEG)

enum ImagePreparer {
  static let maxLongEdge: Int = 2048
  static let maxThumbnailEdge: Int = 240
  static let maxDirectBytes: Int = 2 * 1024 * 1024

  static func prepare(
    data: Data, suggestedName: String? = nil, jpegQuality: CGFloat = 0.82
  ) -> PreparedImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let sourceType = CGImageSourceGetType(source) as String? ?? ""
    let frameCount = CGImageSourceGetCount(source)
    let rawBase =
      suggestedName.map { ($0 as NSString).deletingPathExtension }
      .flatMap { $0.isEmpty ? nil : $0 }
      ?? "photo-\(Int(Date().timeIntervalSince1970))"

    // Preserve animated GIFs directly when reasonable size.
    if sourceType == UTType.gif.identifier, frameCount > 1, data.count <= 8 * 1024 * 1024,
      let thumb = makeThumbnail(from: source, maxPixel: maxThumbnailEdge),
      let thumbData = encodeJPEG(thumb, quality: 0.72),
      let full = CGImageSourceCreateImageAtIndex(source, 0, nil)
    {
      return PreparedImage(
        name: "\(rawBase).gif",
        mediaType: "image/gif",
        data: data,
        width: full.width,
        height: full.height,
        thumbnailData: thumbData)
    }

    // Generate oriented, downsampled CGImage (automatically applies EXIF orientation).
    guard let cgImage = makeThumbnail(from: source, maxPixel: maxLongEdge) else { return nil }
    let thumbImage = makeThumbnail(from: source, maxPixel: maxThumbnailEdge) ?? cgImage
    guard let thumbData = encodeJPEG(thumbImage, quality: 0.72) else { return nil }

    let hasAlpha: Bool = {
      switch cgImage.alphaInfo {
      case .first, .last, .premultipliedFirst, .premultipliedLast: return true
      default: return false
      }
    }()

    // Keep small PNGs lossless (especially screenshots with crisp text or transparency).
    if sourceType == UTType.png.identifier, data.count <= maxDirectBytes {
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      let origW = props?[kCGImagePropertyPixelWidth] as? Int ?? cgImage.width
      let origH = props?[kCGImagePropertyPixelHeight] as? Int ?? cgImage.height
      if max(origW, origH) <= maxLongEdge {
        return PreparedImage(
          name: "\(rawBase).png",
          mediaType: "image/png",
          data: data,
          width: cgImage.width,
          height: cgImage.height,
          thumbnailData: thumbData)
      }
    }

    if hasAlpha, let png = encodePNG(cgImage), png.count <= 4 * 1024 * 1024 {
      return PreparedImage(
        name: "\(rawBase).png",
        mediaType: "image/png",
        data: png,
        width: cgImage.width,
        height: cgImage.height,
        thumbnailData: thumbData)
    }

    guard let jpeg = encodeJPEG(cgImage, quality: jpegQuality) else { return nil }
    return PreparedImage(
      name: "\(rawBase).jpg",
      mediaType: "image/jpeg",
      data: jpeg,
      width: cgImage.width,
      height: cgImage.height,
      thumbnailData: thumbData)
  }

  private static func makeThumbnail(from source: CGImageSource, maxPixel: Int) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
    let out = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        out, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, image, opts as CFDictionary)
    return CGImageDestinationFinalize(dest) ? (out as Data) : nil
  }

  private static func encodePNG(_ image: CGImage) -> Data? {
    let out = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        out, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? (out as Data) : nil
  }
}

// MARK: - Image Cache

@MainActor
final class SessionImageCache {
  static let shared = SessionImageCache()

  private let memory = NSCache<NSString, UIImage>()
  private var inFlight: [String: Task<UIImage, Error>] = [:]

  private init() {
    memory.countLimit = 120
    memory.totalCostLimit = 80 * 1024 * 1024
  }

  func cached(for key: String) -> UIImage? {
    memory.object(forKey: key as NSString)
  }

  func loadAttachment(
    context: FridayMediaContext, attachmentId: String
  ) async throws -> UIImage {
    let key = "att:\(context.chat.id):\(attachmentId)"
    return try await fetch(key: key) {
      let result: (data: Data, contentType: String)
      if let connection = context.connection {
        result = try await connection.performRead {
          try await $0.downloadImageAttachment(in: context.chat, attachmentId: attachmentId)
        }
      } else {
        result = try await context.client.downloadImageAttachment(
          in: context.chat, attachmentId: attachmentId)
      }
      return result.data
    }
  }

  func loadLocalImage(
    context: FridayMediaContext, id: String
  ) async throws -> UIImage {
    let key = "local:\(id)"
    return try await fetch(key: key) {
      let result: (data: Data, contentType: String)
      if let connection = context.connection {
        result = try await connection.performRead {
          try await $0.downloadLocalImage(id: id)
        }
      } else {
        result = try await context.client.downloadLocalImage(id: id)
      }
      return result.data
    }
  }

  private func fetch(
    key: String, loader: @escaping @Sendable () async throws -> Data
  ) async throws -> UIImage {
    if let hit = memory.object(forKey: key as NSString) {
      return hit
    }
    if let task = inFlight[key] {
      return try await task.value
    }
    let task = Task<UIImage, Error> {
      let data = try await loader()
      guard let image = UIImage(data: data) else {
        throw FilePreviewError.invalidEnvelope
      }
      return image
    }
    inFlight[key] = task
    defer { inFlight[key] = nil }
    let image = try await task.value
    let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    memory.setObject(image, forKey: key as NSString, cost: max(1, cost))
    return image
  }
}

// MARK: - Fullscreen Image Preview

struct ImagePreviewItem: Identifiable {
  let id = UUID()
  let image: UIImage
  let title: String
}

struct ImageViewerSheet: View {
  let item: ImagePreviewItem
  @Environment(\.dismiss) private var dismiss
  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  @State private var shareURL: URL?

  var body: some View {
    NavigationStack {
      ZStack {
        Color.black.ignoresSafeArea()
        Image(uiImage: item.image)
          .resizable()
          .scaledToFit()
          .scaleEffect(scale)
          .gesture(
            MagnificationGesture()
              .onChanged { value in
                scale = min(max(lastScale * value, 1), 4)
              }
              .onEnded { _ in
                lastScale = scale
                if scale < 1.05 {
                  withAnimation(.easeOut(duration: 0.18)) {
                    scale = 1
                    lastScale = 1
                  }
                }
              }
          )
          .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) {
              if scale > 1.05 {
                scale = 1
                lastScale = 1
              } else {
                scale = 2.2
                lastScale = 2.2
              }
            }
          }
      }
      .navigationTitle(item.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(.black.opacity(0.6), for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("完成") { dismiss() }
        }
        if let shareURL {
          ToolbarItem(placement: .primaryAction) {
            ShareLink(item: shareURL) {
              Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("分享或保存图片")
          }
        }
      }
      .task {
        let dir = FileManager.default.temporaryDirectory
          .appending(path: "friday-image-share")
          .appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = HostFileLink.sanitizeFilename(item.title.isEmpty ? "image.jpg" : item.title)
        let ext = (safeName as NSString).pathExtension
        let finalName = ext.isEmpty ? "\(safeName).jpg" : safeName
        let url = dir.appending(path: finalName)
        if let data = item.image.jpegData(compressionQuality: 0.92) {
          try? data.write(to: url)
          shareURL = url
        }
      }
      .onDisappear {
        if let shareURL {
          try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent())
        }
      }
    }
  }
}

// MARK: - Inline / Bubble Image View

struct RemoteAttachmentImageView: View {
  enum Source: Equatable {
    case messageImage(MessageImage)
    case localImage(LocalImageRef, alt: String)
  }

  let source: Source
  let maxWidth: CGFloat
  let maxHeight: CGFloat

  @Environment(\.fridayMediaContext) private var mediaContext
  @Environment(\.openImagePreview) private var openImagePreview
  @State private var loadedImage: UIImage?
  @State private var loading = false
  @State private var failed = false

  private var aspectRatio: CGFloat {
    let raw: Double? =
      switch source {
      case .messageImage(let img): img.aspectRatio
      case .localImage(let ref, _): ref.aspectRatio
      }
    if let raw, raw.isFinite, raw > 0 {
      return CGFloat(min(max(raw, 0.45), 2.8))
    }
    return 4.0 / 3.0
  }

  private var title: String {
    switch source {
    case .messageImage(let img): img.name ?? "图片"
    case .localImage(_, let alt): alt.isEmpty ? "图片" : alt
    }
  }

  private var cacheKey: String {
    switch source {
    case .messageImage(let img):
      if let id = img.attachmentId, !id.isEmpty {
        return "att:\(mediaContext?.chat.id ?? ""):\(id)"
      }
      return "inline:\(img.id)"
    case .localImage(let ref, _):
      return "local:\(ref.id)"
    }
  }

  var body: some View {
    Group {
      if let loadedImage {
        Image(uiImage: loadedImage)
          .resizable()
          .scaledToFit()
          .frame(maxWidth: maxWidth, maxHeight: maxHeight)
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(Color(.separator).opacity(0.28), lineWidth: 0.5)
          )
          .onTapGesture {
            openImagePreview?(ImagePreviewItem(image: loadedImage, title: title))
          }
          .accessibilityAddTraits(.isButton)
          .accessibilityLabel("查看图片：\(title)")
      } else {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color(.secondarySystemBackground))
          .aspectRatio(aspectRatio, contentMode: .fit)
          .frame(maxWidth: min(maxWidth, maxHeight * aspectRatio), maxHeight: maxHeight)
          .overlay {
            if failed {
              Button {
                Task { await load() }
              } label: {
                VStack(spacing: 6) {
                  Image(systemName: "photo.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                  Text("图片加载失败，点击重试")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(8)
              }
              .buttonStyle(.plain)
            } else {
              ProgressView()
                .controlSize(.small)
            }
          }
      }
    }
    .task(id: cacheKey) {
      await load()
    }
  }

  private func load() async {
    guard !loading else { return }
    failed = false

    switch source {
    case .messageImage(let img):
      if let inlineData = img.inlineData, let ui = UIImage(data: inlineData) {
        loadedImage = ui
        return
      }
      guard let attId = img.attachmentId, !attId.isEmpty, let mediaContext else {
        failed = true
        return
      }
      if let cached = SessionImageCache.shared.cached(for: "att:\(mediaContext.chat.id):\(attId)") {
        loadedImage = cached
        return
      }
      loading = true
      defer { loading = false }
      do {
        loadedImage = try await SessionImageCache.shared.loadAttachment(
          context: mediaContext, attachmentId: attId)
      } catch {
        failed = true
      }

    case .localImage(let ref, _):
      guard let mediaContext else {
        failed = true
        return
      }
      if let cached = SessionImageCache.shared.cached(for: "local:\(ref.id)") {
        loadedImage = cached
        return
      }
      loading = true
      defer { loading = false }
      do {
        loadedImage = try await SessionImageCache.shared.loadLocalImage(
          context: mediaContext, id: ref.id)
      } catch {
        failed = true
      }
    }
  }
}

struct UnavailableImageChip: View {
  let image: UnavailableImage

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "photo")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(image.name ?? "图片附件不可用")
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(
      Color(.secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

// MARK: - File Attachment Chip

struct FileAttachmentChip: View {
  let name: String
  var subtitle: String? = nil
  var onTap: (() -> Void)? = nil

  private var symbolName: String {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "pdf": return "doc.richtext"
    case "xls", "xlsx", "csv", "tsv": return "tablecells"
    case "ppt", "pptx", "key": return "rectangle.on.rectangle"
    case "zip", "tar", "gz", "rar", "7z": return "doc.zipper"
    case "png", "jpg", "jpeg", "webp", "gif", "heic": return "photo"
    case "mp4", "mov", "m4v", "webm": return "film"
    case "mp3", "m4a", "wav", "flac": return "waveform"
    case "swift", "py", "js", "ts", "tsx", "json", "md", "yml", "yaml": return "doc.text"
    default: return "doc"
    }
  }

  var body: some View {
    let content = HStack(spacing: 8) {
      Image(systemName: symbolName)
        .font(.callout.weight(.medium))
        .foregroundStyle(Color.indigo)
        .frame(width: 28, height: 28)
        .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      VStack(alignment: .leading, spacing: 1) {
        Text(name)
          .font(.caption.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      if onTap != nil {
        Image(systemName: "chevron.right")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(
      Color(.secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color(.separator).opacity(0.28), lineWidth: 0.5)
    )

    if let onTap {
      Button(action: onTap) { content }
        .buttonStyle(.plain)
    } else {
      content
    }
  }
}

// MARK: - Composer Draft Strip

struct DraftAttachmentStrip: View {
  let attachments: [DraftAttachment]
  let disabled: Bool
  let onRemove: (UUID) -> Void

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(attachments) { item in
          attachmentItem(item)
        }
      }
      .padding(.horizontal, 4)
      .padding(.top, 4)
      .padding(.bottom, 2)
    }
  }

  @ViewBuilder
  private func attachmentItem(_ item: DraftAttachment) -> some View {
    switch item.payload {
    case .image(_, _, let thumb, _, _):
      ZStack(alignment: .topTrailing) {
        Image(uiImage: thumb)
          .resizable()
          .scaledToFill()
          .frame(width: 64, height: 64)
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay { statusOverlay(item.state, cornerRadius: 12) }
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(
                isFailed(item.state) ? Color.red.opacity(0.8) : Color(.separator).opacity(0.35),
                lineWidth: isFailed(item.state) ? 1.5 : 0.5)
          )
        removeButton(item.id)
      }
    case .file(_, let size, _):
      let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
      let subtitle: String = {
        switch item.state {
        case .idle: return sizeText
        case .uploading(let p): return "上传中 \(Int((p * 100).rounded()))%"
        case .uploaded: return "已上传 · \(sizeText)"
        case .failed(let msg): return msg
        }
      }()
      ZStack(alignment: .topTrailing) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Image(systemName: "doc.fill")
              .font(.callout)
              .foregroundStyle(isFailed(item.state) ? Color.red : Color.indigo)
              .frame(width: 28, height: 28)
              .background(
                (isFailed(item.state) ? Color.red : Color.indigo).opacity(0.12),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
              Text(item.name)
                .font(.caption.weight(.medium))
                .lineLimit(1)
              Text(subtitle)
                .font(.caption2)
                .foregroundStyle(isFailed(item.state) ? .red : .secondary)
                .lineLimit(1)
            }
          }
          if case .uploading(let p) = item.state {
            ProgressView(value: p)
              .progressViewStyle(.linear)
              .tint(.indigo)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 140, maxWidth: 200, minHeight: 64, alignment: .leading)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous), fallbackShadowOpacity: 0.05)
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(isFailed(item.state) ? Color.red.opacity(0.75) : Color.clear, lineWidth: 1.2)
        )
        removeButton(item.id)
      }
    }
  }

  private func isFailed(_ state: DraftUploadState) -> Bool {
    if case .failed = state { return true }
    return false
  }

  @ViewBuilder
  private func statusOverlay(_ state: DraftUploadState, cornerRadius: CGFloat) -> some View {
    switch state {
    case .uploading(let p):
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .fill(.black.opacity(0.42))
        .overlay {
          ZStack {
            Circle()
              .stroke(.white.opacity(0.35), lineWidth: 2.5)
            Circle()
              .trim(from: 0, to: max(0.08, p))
              .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
              .rotationEffect(.degrees(-90))
          }
          .frame(width: 24, height: 24)
        }
    case .uploaded:
      EmptyView()
    case .failed:
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .fill(.black.opacity(0.45))
        .overlay {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.yellow)
            .font(.callout)
        }
    case .idle:
      EmptyView()
    }
  }

  private func removeButton(_ id: UUID) -> some View {
    Button {
      onRemove(id)
    } label: {
      Image(systemName: "xmark.circle.fill")
        .font(.system(size: 18))
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .black.opacity(0.65))
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .offset(x: 5, y: -5)
    .accessibilityLabel("移除附件")
  }
}

// MARK: - Camera Picker

struct CameraPicker: UIViewControllerRepresentable {
  let onImage: (Data) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeCoordinator() -> Coordinator {
    Coordinator(onImage: onImage, dismiss: dismiss)
  }

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.mediaTypes = [UTType.image.identifier]
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
    let onImage: (Data) -> Void
    let dismiss: DismissAction

    init(onImage: @escaping (Data) -> Void, dismiss: DismissAction) {
      self.onImage = onImage
      self.dismiss = dismiss
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      if let image = info[.originalImage] as? UIImage,
        let data = image.jpegData(compressionQuality: 0.88)
      {
        onImage(data)
      }
      dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      dismiss()
    }
  }
}
