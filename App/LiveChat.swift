import FridayCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatNotice: Equatable {
  enum Kind { case info, success, warning }
  let kind: Kind
  let text: String
  var icon: String {
    switch kind {
    case .info: "info.circle.fill"
    case .success: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    }
  }
  var color: Color {
    switch kind {
    case .info: .secondary
    case .success: .green
    case .warning: .orange
    }
  }
}

@Observable @MainActor
final class LiveChat {
  private let baseClient: MobileClient
  let connection: HostConnection?
  let chat: Conversation
  var client: MobileClient { connection?.client ?? baseClient }
  var draft = ""
  var pending = ""
  var pendingImages: [UIImage] = []
  var pendingFileNames: [String] = []
  var answer = ""
  var attachments: [DraftAttachment] = []
  var running: Bool
  var connected = false
  var writing = false
  var uploading = false
  var stopping = false
  var notice: ChatNotice?
  var cards: [Approval] = []
  var history = History()
  var cursor: Int?
  var modelCatalog: SessionModels?
  var loadingModels = false
  var switchingModelKey: String?
  var modelError: String?
  private var handledApprovalID: String?
  init(client: MobileClient, chat: Conversation, connection: HostConnection? = nil) {
    self.baseClient = client
    self.connection = connection
    self.chat = chat
    running = chat.running == true
  }
  func listen() async {
    guard chat.origin != "subagent" else { return }
    while !Task.isCancelled {
      let attemptEndpoint = connection?.activeEndpoint
      do {
        if !connected {
          let page: MessagePage
          let list: SessionList
          if let connection {
            page = try await connection.performRead { try await $0.messages(chat) }
            try Task.checkCancellation()
            list = try await connection.performRead {
              try await $0.request(
                "sessions", query: [.init(name: "fresh", value: "1")], as: SessionList.self)
            }
          } else {
            page = try await baseClient.messages(chat)
            try Task.checkCancellation()
            list = try await baseClient.request(
              "sessions", query: [.init(name: "fresh", value: "1")], as: SessionList.self)
          }
          history.refresh(page)
          cursor = page.lastSeq
          running = list.items.first { $0.id == chat.id }?.running == true
          if !running {
            pending = ""
            pendingImages = []
            pendingFileNames = []
            answer = ""
            stopping = false
          }
          if modelCatalog == nil && !loadingModels {
            Task { @MainActor [weak self] in
              await self?.loadModels(fresh: false)
            }
          }
        }
        let streamClient = connection?.client ?? baseClient
        let activeStreamEndpoint = connection?.activeEndpoint ?? attemptEndpoint
        try await streamClient.stream(sessionID: chat.id, lastSeq: cursor) { [self] data in
          try Task.checkCancellation()
          let event = try ChatEvent(data: data, sessionID: chat.id)
          try await consume(event)
          return true
        }
        _ = activeStreamEndpoint
      } catch {
        connected = false
        cards = []
        if Task.isCancelled { return }
        if let connection, let failed = connection.activeEndpoint as RouteEndpoint? {
          await connection.noteFailure(error, failedEndpoint: failed)
        }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
  }
  private struct SessionList: Decodable { let items: [Conversation] }
  private func consume(_ event: ChatEvent) async throws {
    connected = true
    switch event {
    case .start:
      running = true
      answer = ""
    case .delta(let text):
      running = true
      answer += text
    case .message: break
    case .finished:
      running = false
      stopping = false
      cards = []
      let page = try await client.messages(chat)
      history.refresh(page)
      pending = ""
      pendingImages = []
      pendingFileNames = []
      answer = ""
    case .resync: throw RelayError.disconnected
    case .approval(let card):
      cards.removeAll { $0.id == card.id }
      cards.append(card)
    case .resolved(let id, let outcome, let reason):
      let matched = cards.first { $0.approvalId == id }
      cards.removeAll { $0.approvalId == id }
      if id != handledApprovalID, matched != nil || outcome != nil {
        let tool = matched?.toolName.map { " · \($0)" } ?? ""
        let detail = reason.flatMap { $0.isEmpty ? nil : "：\($0)" } ?? ""
        switch outcome {
        case "allowed-once":
          notice = .init(kind: .success, text: "已允许一次\(tool)\(detail)")
        case "rejected":
          notice = .init(kind: .info, text: "已拒绝\(tool)\(detail)")
        default:
          notice = .init(kind: .info, text: "审批已在其他设备处理或已失效\(tool)\(detail)")
        }
      }
    case .other: return
    }
  }
  var activeModelSelection: ModelSelection? {
    modelCatalog?.activeSelection
  }

  var isSwitchingModel: Bool {
    switchingModelKey != nil
  }

  var modelCapsuleLabel: String {
    if let modelCatalog {
      return modelCatalog.compactLabel()
    }
    return loadingModels ? "加载模型…" : "模型"
  }

  func loadModels(fresh: Bool = false) async {
    guard !loadingModels, chat.origin != "subagent" else { return }
    loadingModels = true
    defer { loadingModels = false }
    if fresh { modelError = nil }
    do {
      let catalog: SessionModels
      if let connection {
        catalog = try await connection.performRead {
          try await $0.sessionModels(sessionID: chat.id, fresh: fresh)
        }
      } else {
        catalog = try await baseClient.sessionModels(sessionID: chat.id, fresh: fresh)
      }
      modelCatalog = catalog
      modelError = nil
    } catch {
      if Task.isCancelled { return }
      modelError = (error as? LocalizedError)?.errorDescription ?? "无法加载模型列表"
    }
  }

  @discardableResult
  func switchModel(to selection: ModelSelection, spinnerKey: String? = nil) async -> Bool {
    guard connected, !running, !writing, !uploading, !isSwitchingModel else { return false }
    let attemptEndpoint = connection?.activeEndpoint
    let activeClient = client
    switchingModelKey = spinnerKey ?? selection.key
    modelError = nil
    defer { switchingModelKey = nil }
    do {
      let confirmed = try await activeClient.selectModel(sessionID: chat.id, selection: selection)
      if let modelCatalog {
        self.modelCatalog = modelCatalog.updatingCurrent(confirmed)
      }
      let label = modelCatalog?.compactLabel(for: confirmed) ?? confirmed.model
      notice = .init(kind: .success, text: "已切换到 \(label)")
      return true
    } catch {
      if let connection, let failed = attemptEndpoint {
        await connection.noteFailure(error, failedEndpoint: failed)
      }
      modelError = (error as? LocalizedError)?.errorDescription ?? "切换模型失败，请重试"
      return false
    }
  }

  var canSend: Bool {
    let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return connected && !writing && !uploading && !running && (hasText || !attachments.isEmpty)
  }

  func addImage(data: Data, suggestedName: String? = nil) async {
    guard attachments.count < 12 else {
      notice = .init(kind: .warning, text: "单条消息最多添加 12 个附件。")
      return
    }
    let prepared = await Task.detached(priority: .userInitiated) {
      ImagePreparer.prepare(data: data, suggestedName: suggestedName)
    }.value
    guard let prepared, let thumb = UIImage(data: prepared.thumbnailData) else {
      notice = .init(kind: .warning, text: "无法处理所选图片，请换一张再试。")
      return
    }
    attachments.append(
      DraftAttachment(
        id: UUID(),
        name: prepared.name,
        payload: .image(
          mediaType: prepared.mediaType,
          data: prepared.data,
          thumbnail: thumb,
          width: prepared.width,
          height: prepared.height)))
  }

  func addFile(url: URL) {
    guard attachments.count < 12 else {
      notice = .init(kind: .warning, text: "单条消息最多添加 12 个附件。")
      return
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let fileName = HostFileLink.sanitizeFilename(url.lastPathComponent)
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "friday-upload-staging")
      .appending(path: UUID().uuidString)
    let destination = dir.appending(path: fileName)
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
      }
      try FileManager.default.copyItem(at: url, to: destination)
      let values = try destination.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
      let size = Int64(values.fileSize ?? 0)
      attachments.append(
        DraftAttachment(
          id: UUID(),
          name: fileName,
          payload: .file(
            localURL: destination,
            size: size,
            contentType: values.contentType?.preferredMIMEType)))
    } catch {
      try? FileManager.default.removeItem(at: dir)
      notice = .init(kind: .warning, text: "无法读取文件「\(fileName)」。")
    }
  }

  func removeAttachment(_ id: UUID) {
    guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
    let removed = attachments.remove(at: index)
    if let tempURL = removed.tempFileURL {
      try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
    }
    if let receipt = removed.state.receipt {
      let currentClient = client
      Task { await currentClient.abortUpload(uploadId: receipt.uploadId) }
    }
  }

  func cleanupAttachments() {
    for item in attachments {
      if let tempURL = item.tempFileURL {
        try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
      }
    }
  }

  func send() async {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (!text.isEmpty || !attachments.isEmpty), !writing, !uploading, !running, connected else {
      return
    }
    notice = nil

    // 1. Upload any attachments that do not yet have a server receipt.
    let activeClient = client
    let attemptEndpoint = connection?.activeEndpoint
    var uploadedImages: [UploadedImageRef] = []
    var uploadedFilePaths: [String] = []
    var uploadedFileNames: [String] = []
    var previewThumbs: [UIImage] = []

    if !attachments.isEmpty {
      uploading = true
      var failedMessage: String?
      for idx in attachments.indices {
        let item = attachments[idx]
        if let existing = item.state.receipt {
          if let mediaType = item.imageMediaType {
            uploadedImages.append(
              UploadedImageRef(uploadId: existing.uploadId, mediaType: mediaType, name: existing.name))
            if let thumb = item.thumbnail { previewThumbs.append(thumb) }
          } else {
            uploadedFilePaths.append(existing.path)
            uploadedFileNames.append(existing.name)
          }
          continue
        }

        let itemID = item.id
        attachments[idx].state = .uploading(0)
        do {
          let receipt: UploadReceipt
          switch item.payload {
          case .image(_, let data, _, _, _):
            receipt = try await activeClient.uploadFile(
              data: data,
              fileName: item.name,
              sessionID: chat.id
            ) { [weak self] progress in
              Task { @MainActor in
                guard let self,
                  let pos = self.attachments.firstIndex(where: { $0.id == itemID })
                else { return }
                self.attachments[pos].state = .uploading(progress.fraction)
              }
            }
          case .file(let localURL, _, _):
            receipt = try await activeClient.uploadFile(
              from: localURL,
              fileName: item.name,
              sessionID: chat.id
            ) { [weak self] progress in
              Task { @MainActor in
                guard let self,
                  let pos = self.attachments.firstIndex(where: { $0.id == itemID })
                else { return }
                self.attachments[pos].state = .uploading(progress.fraction)
              }
            }
          }
          if let pos = attachments.firstIndex(where: { $0.id == itemID }) {
            attachments[pos].state = .uploaded(receipt)
          }
          if let mediaType = item.imageMediaType {
            uploadedImages.append(
              UploadedImageRef(uploadId: receipt.uploadId, mediaType: mediaType, name: receipt.name))
            if let thumb = item.thumbnail { previewThumbs.append(thumb) }
          } else {
            uploadedFilePaths.append(receipt.path)
            uploadedFileNames.append(receipt.name)
          }
        } catch {
          let msg = (error as? LocalizedError)?.errorDescription ?? "上传失败，请重试"
          if let pos = attachments.firstIndex(where: { $0.id == itemID }) {
            attachments[pos].state = .failed(msg)
          }
          failedMessage = "「\(item.name)」\(msg)"
          if let connection, let failed = attemptEndpoint {
            await connection.noteFailure(error, failedEndpoint: failed)
          }
          break
        }
      }
      uploading = false
      if let failedMessage {
        notice = .init(kind: .warning, text: failedMessage)
        return
      }
    }

    // 2. Compose prompt text with `@path` mentions for uploaded files and send.
    let composed = FileMention.compose(text: text, filePaths: uploadedFilePaths)
    let savedAttachments = attachments
    writing = true
    pending = composed
    pendingImages = previewThumbs
    pendingFileNames = uploadedFileNames
    draft = ""
    attachments = []
    running = true
    defer { writing = false }
    do {
      try await activeClient.send(composed, uploadedImages: uploadedImages, to: chat.id)
      for item in savedAttachments {
        if let tempURL = item.tempFileURL {
          try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
        }
      }
    } catch {
      if let connection, let failed = attemptEndpoint {
        await connection.noteFailure(error, failedEndpoint: failed)
      }
      draft = text
      attachments = savedAttachments
      pending = ""
      pendingImages = []
      pendingFileNames = []
      running = false
      notice = .init(kind: .warning, text: "未确认发送结果，已保留附件与草稿，请核对会话后再试。")
    }
  }
  func stop() async {
    guard running, !writing, !stopping else { return }
    stopping = true
    notice = nil
    let attemptEndpoint = connection?.activeEndpoint
    do { try await client.stop(chat.id) } catch {
      if let connection, let failed = attemptEndpoint {
        await connection.noteFailure(error, failedEndpoint: failed)
      }
      stopping = false
      notice = .init(kind: .warning, text: "未确认停止结果，请检查电脑上的任务。")
    }
  }
  func decide(_ decision: Decision, card: Approval) async {
    guard !writing, connected, cards.contains(card), card.sessionId == chat.id else { return }
    writing = true
    notice = nil
    defer { writing = false }
    let tool = card.toolName.map { " · \($0)" } ?? ""
    do {
      try await client.respond(decision, to: card)
      handledApprovalID = card.approvalId
      cards.removeAll { $0.id == card.id }
      notice =
        decision == .allowOnce
        ? .init(kind: .success, text: "已允许一次\(tool)")
        : .init(kind: .info, text: "已拒绝\(tool)")
    } catch RelayError.http(409) {
      cards.removeAll { $0.id == card.id }
      notice = .init(kind: .warning, text: "该审批已处理或已失效，无需重复操作。")
    } catch { notice = .init(kind: .warning, text: "未确认审批结果，请在电脑上核对。") }
  }
}

struct Composer: View {
  @Bindable var model: LiveChat
  @State private var confirming: Approval?
  @State private var showingPhotoPicker = false
  @State private var showingCamera = false
  @State private var showingFileImporter = false
  @State private var photoItems: [PhotosPickerItem] = []

  var body: some View {
    VStack(spacing: 10) {
      if let notice = model.notice {
        HStack(spacing: 8) {
          Image(systemName: notice.icon).foregroundStyle(notice.color)
          Text(notice.text).font(.footnote).foregroundStyle(.primary).frame(
            maxWidth: .infinity, alignment: .leading)
          Button("关闭提示", systemImage: "xmark") { model.notice = nil }
            .labelStyle(.iconOnly).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .liquidGlass(
          in: RoundedRectangle(cornerRadius: 14, style: .continuous),
          tint: notice.color,
          fallbackShadowOpacity: 0.05)
      }
      if !model.connected {
        Label("正在连接会话，连接后可发送消息…", systemImage: "antenna.radiowaves.left.and.right")
          .font(.caption).foregroundStyle(.secondary)
          .padding(.horizontal, 12).padding(.vertical, 6)
          .liquidGlass(in: Capsule(), fallbackShadowOpacity: 0.05)
      }
      if let card = model.cards.first {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 6) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            Text("请求审批").font(.headline)
            Text(card.toolName ?? "工具")
              .font(.caption.monospaced())
              .padding(.horizontal, 7).padding(.vertical, 2)
              .background(.orange.opacity(0.16), in: Capsule())
            Spacer()
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 6) {
              if let fact = card.fact {
                Text(fact).font(.subheadline)
              }
              if let reason = card.reason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
              }
              if let command = card.command {
                VStack(alignment: .leading, spacing: 3) {
                  Text("待执行命令").font(.caption2).foregroundStyle(.secondary)
                  Text(command).font(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
          }.frame(maxHeight: 155)
          if model.writing {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("正在提交审批决定…").font(.caption).foregroundStyle(.secondary)
            }
          } else {
            Text("仅本次生效；拒绝后不会执行该操作。").font(.caption2).foregroundStyle(.secondary)
          }
          HStack {
            Button("拒绝", role: .destructive) { Task { await model.decide(.reject, card: card) } }
              .buttonStyle(.bordered)
            Spacer()
            Button("允许一次") { confirming = card }.buttonStyle(.borderedProminent)
          }.disabled(model.writing)
        }
        .padding(12)
        .liquidGlass(
          in: RoundedRectangle(cornerRadius: 18, style: .continuous),
          tint: .orange,
          fallbackShadowOpacity: 0.08)
      }
      if !model.attachments.isEmpty {
        DraftAttachmentStrip(
          attachments: model.attachments,
          disabled: model.writing || model.uploading,
          onRemove: { model.removeAttachment($0) }
        )
      }
      HStack(alignment: .bottom, spacing: 4) {
        Menu {
          Button("照片", systemImage: "photo.on.rectangle") {
            showingPhotoPicker = true
          }
          if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button("拍照", systemImage: "camera") {
              showingCamera = true
            }
          }
          Button("文件", systemImage: "doc") {
            showingFileImporter = true
          }
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(
              (!model.connected || model.writing || model.uploading || model.running)
                ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary)
            )
            .frame(width: 32, height: 32)
            .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 7)
        .padding(.bottom, 7)
        .disabled(!model.connected || model.writing || model.uploading || model.running)
        .accessibilityLabel("添加图片或文件")

        TextField(
          model.connected ? "给 Friday 发消息" : "连接中，暂不可发送",
          text: $model.draft,
          axis: .vertical
        )
        .lineLimit(1...6)
        .padding(.leading, 4)
        .padding(.vertical, 11)
        .disabled(!model.connected || model.writing || model.uploading)
        if model.uploading {
          ProgressView()
            .controlSize(.small)
            .frame(width: 32, height: 32)
            .padding(.trailing, 8)
            .padding(.bottom, 7)
        } else if model.running {
          Button("停止任务", systemImage: "stop.circle.fill") { Task { await model.stop() } }
            .labelStyle(.iconOnly)
            .font(.title)
            .foregroundStyle(.red)
            .padding(.trailing, 6)
            .padding(.bottom, 5)
            .disabled(model.stopping || model.writing)
        } else {
          Button("发送", systemImage: "arrow.up.circle.fill") { Task { await model.send() } }
            .labelStyle(.iconOnly)
            .font(.title)
            .padding(.trailing, 6)
            .padding(.bottom, 5)
            .disabled(!model.canSend)
        }
      }
      .liquidGlass(
        in: RoundedRectangle(cornerRadius: 24, style: .continuous),
        interactive: true,
        fallbackShadowOpacity: 0.08)
    }
    .padding(.horizontal, 14)
    .padding(.top, 4)
    .padding(.bottom, 6)
    .photosPicker(
      isPresented: $showingPhotoPicker,
      selection: $photoItems,
      maxSelectionCount: 9,
      matching: .images,
      photoLibrary: .shared()
    )
    .onChange(of: photoItems) { _, items in
      guard !items.isEmpty else { return }
      photoItems = []
      Task {
        for item in items {
          if let data = try? await item.loadTransferable(type: Data.self) {
            await model.addImage(data: data, suggestedName: nil)
          }
        }
      }
    }
    .fileImporter(
      isPresented: $showingFileImporter,
      allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls):
        for url in urls {
          model.addFile(url: url)
        }
      case .failure:
        model.notice = .init(kind: .warning, text: "无法打开文件选择器，请重试。")
      }
    }
    .fullScreenCover(isPresented: $showingCamera) {
      CameraPicker { data in
        Task { await model.addImage(data: data, suggestedName: nil) }
      }
      .ignoresSafeArea()
    }
    .confirmationDialog(
      "允许在此电脑执行一次？",
      isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
      titleVisibility: .visible, presenting: confirming
    ) { card in
      Button("允许一次") { Task { await model.decide(.allowOnce, card: card) } }
    } message: { card in
      Text(card.command ?? card.fact ?? card.reason ?? card.toolName ?? "请在电脑端核对操作详情")
    }
  }
}

struct ModelPickerSheet: View {
  @Bindable var model: LiveChat
  @Environment(\.dismiss) private var dismiss

  private var canSwitch: Bool {
    model.connected && !model.running && !model.writing && !model.uploading && !model.isSwitchingModel
  }

  var body: some View {
    NavigationStack {
      List {
        if let error = model.modelError {
          Section {
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
              Text(error)
                .font(.footnote)
                .foregroundStyle(.primary)
            }
          }
        }

        if model.running {
          Section {
            Label("当前任务生成中，结束后可切换模型", systemImage: "hourglass")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }

        if let catalog = model.modelCatalog {
          let active = catalog.activeSelection
          let groups = catalog.availableGroups

          if let active,
            let currentItem = catalog.modelItem(for: active),
            let efforts = currentItem.reasoning?.efforts,
            !efforts.isEmpty
          {
            Section("推理强度 · \(currentItem.name)") {
              ForEach(efforts) { effort in
                let spinnerKey = "effort:\(effort.id)"
                let selectedEffort = active.reasoningEffort ?? currentItem.reasoning?.defaultEffort
                let isSelected = selectedEffort == effort.id
                Button {
                  guard !isSelected else { return }
                  let target = ModelSelection(
                    provider: active.provider,
                    model: active.model,
                    reasoningEffort: effort.id)
                  Task {
                    await model.switchModel(to: target, spinnerKey: spinnerKey)
                  }
                } label: {
                  HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                      Text(effort.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                      if let desc = effort.description, !desc.isEmpty {
                        Text(desc)
                          .font(.caption)
                          .foregroundStyle(.secondary)
                          .lineLimit(2)
                      }
                    }
                    Spacer(minLength: 8)
                    if model.switchingModelKey == spinnerKey {
                      ProgressView().controlSize(.small)
                    } else if isSelected {
                      Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                    }
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSwitch)
              }
            }
          }

          if groups.isEmpty {
            Section {
              ContentUnavailableView(
                "暂无可用模型",
                systemImage: "sparkles",
                description: Text("请确认电脑端已配置模型渠道，然后刷新重试。")
              )
              .listRowBackground(Color.clear)
            }
          } else {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
              Section {
                ForEach(group.models) { item in
                  let selection = catalog.resolvedSelection(group: group, model: item)
                  let isSelected = active?.provider == group.id && active?.model == item.id
                  Button {
                    if isSelected {
                      dismiss()
                      return
                    }
                    Task {
                      if await model.switchModel(to: selection) {
                        dismiss()
                      }
                    }
                  } label: {
                    HStack(spacing: 12) {
                      VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                          Text(item.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                          if let efforts = item.reasoning?.efforts, !efforts.isEmpty {
                            Text("推理")
                              .font(.caption2.weight(.medium))
                              .foregroundStyle(.secondary)
                              .padding(.horizontal, 5)
                              .padding(.vertical, 1)
                              .background(Color(.tertiarySystemFill), in: Capsule())
                          }
                        }
                        if let desc = item.description, !desc.isEmpty {
                          Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                      }
                      Spacer(minLength: 8)
                      if model.switchingModelKey == selection.key {
                        ProgressView().controlSize(.small)
                      } else if isSelected {
                        Image(systemName: "checkmark")
                          .font(.subheadline.weight(.semibold))
                          .foregroundStyle(.tint)
                      }
                    }
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .disabled(!canSwitch && !isSelected)
                }
              } header: {
                Text(group.name)
              } footer: {
                if index == groups.count - 1 {
                  Text("切换后立即应用到当前会话；部分宿主版本会同步更新电脑端默认模型。")
                }
              }
            }
          }

          if let failures = catalog.failures, !failures.isEmpty {
            Section("部分渠道暂不可用") {
              ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                VStack(alignment: .leading, spacing: 2) {
                  Text(failure.name ?? failure.id ?? "未知渠道")
                    .font(.subheadline)
                  if let msg = failure.message, !msg.isEmpty {
                    Text(msg)
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      .lineLimit(2)
                  }
                }
              }
            }
          }
        } else if model.loadingModels {
          Section {
            HStack(spacing: 10) {
              ProgressView().controlSize(.small)
              Text("正在加载模型列表…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
          }
        } else {
          Section {
            VStack(spacing: 10) {
              ContentUnavailableView(
                "尚未获取模型列表",
                systemImage: "sparkles",
                description: Text(model.modelError ?? "点击下方按钮重试加载。")
              )
              Button("重新加载") {
                Task { await model.loadModels(fresh: true) }
              }
              .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
          }
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle("切换模型")
      .navigationBarTitleDisplayMode(.inline)
      .refreshable {
        await model.loadModels(fresh: true)
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            Task { await model.loadModels(fresh: true) }
          } label: {
            if model.loadingModels {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .disabled(model.loadingModels)
          .accessibilityLabel("刷新模型列表")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") {
            dismiss()
          }
          .fontWeight(.semibold)
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}
