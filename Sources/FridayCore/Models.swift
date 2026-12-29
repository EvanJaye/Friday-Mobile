import Foundation

/// Selected provider/model pair and optional reasoning effort for a session.
public struct ModelSelection: Codable, Sendable, Equatable {
  public let provider: String
  public let model: String
  public let reasoningEffort: String?

  public init(provider: String, model: String, reasoningEffort: String? = nil) {
    self.provider = provider
    self.model = model
    let trimmed = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.reasoningEffort = trimmed?.isEmpty == false ? trimmed : nil
  }

  public var key: String { "\(provider)/\(model)" }
}

public struct ReasoningEffortOption: Decodable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let description: String?

  public init(id: String, name: String, description: String? = nil) {
    self.id = id
    self.name = name
    self.description = description
  }
}

public struct ModelReasoning: Decodable, Sendable, Equatable {
  public let efforts: [ReasoningEffortOption]
  public let defaultEffort: String?

  public init(efforts: [ReasoningEffortOption], defaultEffort: String? = nil) {
    self.efforts = efforts
    self.defaultEffort = defaultEffort
  }
}

public struct ModelOptionItem: Decodable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let description: String?
  public let reasoning: ModelReasoning?

  public init(
    id: String, name: String, description: String? = nil, reasoning: ModelReasoning? = nil
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.reasoning = reasoning
  }
}

public struct ModelGroup: Decodable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let models: [ModelOptionItem]

  public init(id: String, name: String, models: [ModelOptionItem]) {
    self.id = id
    self.name = name
    self.models = models
  }
}

public struct ModelCatalogFailure: Decodable, Sendable, Equatable {
  public let id: String?
  public let name: String?
  public let message: String?

  public init(id: String? = nil, name: String? = nil, message: String? = nil) {
    self.id = id
    self.name = name
    self.message = message
  }
}

/// Response payload of `GET /api/mobile/v1/session/models`.
public struct SessionModels: Decodable, Sendable, Equatable {
  public let ok: Bool?
  public let current: ModelSelection?
  public let defaultModel: ModelSelection?
  public let routable: Bool?
  public let routableProviders: [String]?
  public let groups: [ModelGroup]?
  public let failures: [ModelCatalogFailure]?
  public let revision: Int?

  public init(
    ok: Bool? = true,
    current: ModelSelection? = nil,
    defaultModel: ModelSelection? = nil,
    routable: Bool? = nil,
    routableProviders: [String]? = nil,
    groups: [ModelGroup]? = nil,
    failures: [ModelCatalogFailure]? = nil,
    revision: Int? = nil
  ) {
    self.ok = ok
    self.current = current
    self.defaultModel = defaultModel
    self.routable = routable
    self.routableProviders = routableProviders
    self.groups = groups
    self.failures = failures
    self.revision = revision
  }

  /// Active model for the session, falling back to host default when unset.
  public var activeSelection: ModelSelection? {
    current ?? defaultModel
  }

  /// Non-empty provider groups matching `routableProviders` when the namespaces overlap.
  /// Mirrors upstream `dsh-mobile-plugin` fallback so ACP groups aren't accidentally hidden.
  public var availableGroups: [ModelGroup] {
    let nonEmpty = (groups ?? []).filter { !$0.models.isEmpty }
    guard let allowed = routableProviders, !allowed.isEmpty else {
      return nonEmpty
    }
    let allowedSet = Set(allowed)
    let filtered = nonEmpty.filter { allowedSet.contains($0.id) }
    return filtered.isEmpty ? nonEmpty : filtered
  }

  public func modelItem(for selection: ModelSelection?) -> ModelOptionItem? {
    guard let selection else { return nil }
    guard let group = (groups ?? []).first(where: { $0.id == selection.provider }) else {
      return nil
    }
    return group.models.first(where: { $0.id == selection.model })
  }

  public func displayName(for selection: ModelSelection? = nil) -> String {
    guard let target = selection ?? activeSelection else { return "模型" }
    if let item = modelItem(for: target), !item.name.isEmpty {
      return item.name
    }
    return target.model
  }

  public func effortDisplayName(for selection: ModelSelection? = nil) -> String? {
    guard let target = selection ?? activeSelection,
      let effort = target.reasoningEffort, !effort.isEmpty
    else { return nil }
    if let matched = modelItem(for: target)?.reasoning?.efforts.first(where: { $0.id == effort }) {
      return matched.name
    }
    return effort
  }

  public func compactLabel(for selection: ModelSelection? = nil) -> String {
    guard let target = selection ?? activeSelection else { return "模型" }
    let name = displayName(for: target)
    if let effort = effortDisplayName(for: target), !effort.isEmpty {
      return "\(name) · \(effort)"
    }
    return name
  }

  /// Computes the selection to submit when switching to `model` in `group`.
  /// Preserves the current reasoning effort if supported by the target model,
  /// otherwise falls back to the model's default effort (or first available effort).
  public func resolvedSelection(group: ModelGroup, model: ModelOptionItem) -> ModelSelection {
    let efforts = model.reasoning?.efforts ?? []
    guard !efforts.isEmpty else {
      return ModelSelection(provider: group.id, model: model.id, reasoningEffort: nil)
    }
    let currentEffort = activeSelection?.reasoningEffort
    let chosen: String?
    if let currentEffort, efforts.contains(where: { $0.id == currentEffort }) {
      chosen = currentEffort
    } else if let defaultEffort = model.reasoning?.defaultEffort,
      efforts.contains(where: { $0.id == defaultEffort })
    {
      chosen = defaultEffort
    } else {
      chosen = efforts.first?.id
    }
    return ModelSelection(provider: group.id, model: model.id, reasoningEffort: chosen)
  }

  /// Returns a copy with `current` updated after a confirmed switch.
  public func updatingCurrent(_ selection: ModelSelection) -> SessionModels {
    SessionModels(
      ok: ok,
      current: selection,
      defaultModel: defaultModel,
      routable: routable,
      routableProviders: routableProviders,
      groups: groups,
      failures: failures,
      revision: revision)
  }
}

public enum ModelSwitchError: Error, LocalizedError, Equatable, Sendable {
  case invalidEnvelope
  case failed(status: Int, code: String?, message: String?)

  public var errorDescription: String? {
    switch self {
    case .invalidEnvelope:
      return "模型信息解析失败，请稍后重试"
    case .failed(let status, let code, let message):
      switch code {
      case "host-unsupported":
        return "这台电脑的宿主暂不支持切换模型，请更新 DSH 后重试"
      case "host-unavailable":
        return message?.isEmpty == false ? message! : "宿主模型服务尚未就绪，请稍后重试"
      case "session/model-unavailable":
        return "所选模型当前不可用，请刷新列表后重试"
      default:
        if let message, !message.isEmpty { return message }
        if status == 401 || status == 403 {
          return "设备授权已失效或无权限切换模型"
        }
        if status == 404 {
          return "当前电脑端插件不支持模型切换接口"
        }
        return "模型操作失败（HTTP \(status)）"
      }
    }
  }
}

extension MobileClient {
  private struct ModelListWrapper: Decodable {
    let env: Envelope?
  }

  private struct ModelWireError: Decodable {
    struct Body: Decodable {
      let code: String?
      let message: String?
    }
    let ok: Bool?
    let error: Body?
  }

  private struct SelectModelResponse: Decodable {
    let ok: Bool
    let selected: ModelSelection?
    let error: ModelWireError.Body?
  }

  private func decodeModelError(
    data: Data, method: String, suffix: String
  ) -> ModelWireError? {
    let decoder = JSONDecoder()
    if let wire = try? decoder.decode(ModelListWrapper.self, from: data).env
      ?? decoder.decode(Envelope.self, from: data),
      let plain = try? wire.open(key: down, aad: "v2|down|\(method)|\(suffix)"),
      let decoded = try? decoder.decode(ModelWireError.self, from: plain)
    {
      return decoded
    }
    return try? decoder.decode(ModelWireError.self, from: data)
  }

  private func modelRequest<T: Decodable>(
    _ endpoint: String,
    query: [URLQueryItem] = [],
    body: Data? = nil,
    timeout: TimeInterval = 20,
    as type: T.Type
  ) async throws -> T {
    let (req, suffix) = try prepare(endpoint, query: query, body: body, timeout: timeout)
    let method = req.httpMethod ?? (body == nil ? "GET" : "POST")
    let (data, response) = try await Self.network.data(for: req)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
      let decoded = decodeModelError(data: data, method: method, suffix: suffix)
      throw ModelSwitchError.failed(
        status: status,
        code: decoded?.error?.code,
        message: decoded?.error?.message)
    }
    let decoder = JSONDecoder()
    let wire =
      try decoder.decode(ModelListWrapper.self, from: data).env
      ?? decoder.decode(Envelope.self, from: data)
    let plain = try wire.open(key: down, aad: "v2|down|\(method)|\(suffix)")
    return try decoder.decode(type, from: plain)
  }

  /// Fetches the session's current model selection and available provider/model catalog.
  public func sessionModels(sessionID: String, fresh: Bool = false) async throws -> SessionModels {
    var query = [URLQueryItem(name: "sessionId", value: sessionID)]
    if fresh {
      query.append(.init(name: "fresh", value: "1"))
    }
    let catalog = try await modelRequest("session/models", query: query, as: SessionModels.self)
    guard catalog.ok != false else {
      throw ModelSwitchError.invalidEnvelope
    }
    return catalog
  }

  /// Switches the active model (and optional reasoning effort) for the session.
  /// Returns the host-confirmed selection when echoed back, otherwise the requested selection.
  @discardableResult
  public func selectModel(
    sessionID: String, selection: ModelSelection
  ) async throws -> ModelSelection {
    var payload: [String: Any] = [
      "sessionId": sessionID,
      "provider": selection.provider,
      "model": selection.model,
    ]
    if let effort = selection.reasoningEffort, !effort.isEmpty {
      payload["reasoningEffort"] = effort
    }
    let body = try JSONSerialization.data(withJSONObject: payload)
    let result = try await modelRequest(
      "session/select-model",
      body: body,
      timeout: 30,
      as: SelectModelResponse.self)
    guard result.ok else {
      throw ModelSwitchError.failed(
        status: 200,
        code: result.error?.code,
        message: result.error?.message)
    }
    return result.selected ?? selection
  }
}
