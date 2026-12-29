import Foundation
import Testing

@testable import FridayCore

@Test func sessionModelsDecodingAndLabels() throws {
  let json = """
    {
      "ok": true,
      "current": { "provider": "deepseek", "model": "deepseek-reasoner", "reasoningEffort": "high" },
      "defaultModel": { "provider": "deepseek", "model": "deepseek-chat" },
      "routable": true,
      "routableProviders": ["deepseek", "openai"],
      "groups": [
        {
          "id": "deepseek",
          "name": "DeepSeek",
          "models": [
            {
              "id": "deepseek-chat",
              "name": "DeepSeek V3",
              "description": "Fast general model"
            },
            {
              "id": "deepseek-reasoner",
              "name": "DeepSeek R1",
              "reasoning": {
                "defaultEffort": "medium",
                "efforts": [
                  { "id": "low", "name": "低" },
                  { "id": "medium", "name": "中" },
                  { "id": "high", "name": "高", "description": "深度推理" }
                ]
              }
            }
          ]
        },
        {
          "id": "hidden-provider",
          "name": "Hidden",
          "models": [
            { "id": "x", "name": "X" }
          ]
        },
        {
          "id": "openai",
          "name": "OpenAI",
          "models": []
        }
      ],
      "failures": [
        { "id": "broken", "name": "Broken", "message": "timeout" }
      ],
      "revision": 7
    }
    """
  let catalog = try JSONDecoder().decode(SessionModels.self, from: Data(json.utf8))
  #expect(catalog.availableGroups.map(\.id) == ["deepseek"])
  #expect(catalog.displayName() == "DeepSeek R1")
  #expect(catalog.effortDisplayName() == "高")
  #expect(catalog.compactLabel() == "DeepSeek R1 · 高")
  #expect(catalog.revision == 7)
  #expect(catalog.failures?.first?.message == "timeout")
}

@Test func sessionModelsFallsBackWhenRoutableNamespaceDiffers() {
  let catalog = SessionModels(
    current: ModelSelection(provider: "codex", model: "gpt-5"),
    routableProviders: ["deepseek"],
    groups: [
      ModelGroup(
        id: "codex",
        name: "Codex",
        models: [ModelOptionItem(id: "gpt-5", name: "GPT-5")])
    ])
  #expect(catalog.availableGroups.map(\.id) == ["codex"])
}

@Test func resolvedSelectionHandlesReasoningEfforts() {
  let reasoning = ModelReasoning(
    efforts: [
      ReasoningEffortOption(id: "low", name: "低"),
      ReasoningEffortOption(id: "medium", name: "中"),
    ],
    defaultEffort: "medium")
  let group = ModelGroup(
    id: "p",
    name: "Provider",
    models: [
      ModelOptionItem(id: "m-effort", name: "Effort Model", reasoning: reasoning),
      ModelOptionItem(id: "m-plain", name: "Plain Model"),
    ])

  let catalogHigh = SessionModels(
    current: ModelSelection(provider: "other", model: "r1", reasoningEffort: "high"),
    groups: [group])
  #expect(
    catalogHigh.resolvedSelection(group: group, model: group.models[0])
      == ModelSelection(provider: "p", model: "m-effort", reasoningEffort: "medium"))
  #expect(
    catalogHigh.resolvedSelection(group: group, model: group.models[1])
      == ModelSelection(provider: "p", model: "m-plain", reasoningEffort: nil))

  let catalogLow = SessionModels(
    current: ModelSelection(provider: "other", model: "r1", reasoningEffort: "low"),
    groups: [group])
  #expect(
    catalogLow.resolvedSelection(group: group, model: group.models[0])
      == ModelSelection(provider: "p", model: "m-effort", reasoningEffort: "low"))

  let updated = catalogLow.updatingCurrent(
    ModelSelection(provider: "p", model: "m-plain"))
  #expect(updated.activeSelection == ModelSelection(provider: "p", model: "m-plain"))
  #expect(updated.compactLabel() == "Plain Model")
}

@Test func modelSwitchErrorDescriptionsAndFailoverRules() {
  let unsupported = ModelSwitchError.failed(status: 400, code: "host-unsupported", message: nil)
  let serverDown = ModelSwitchError.failed(status: 502, code: nil, message: nil)
  #expect(unsupported.errorDescription?.contains("暂不支持切换模型") == true)
  #expect(!RouteSelector.shouldFailover(for: unsupported))
  #expect(RouteSelector.shouldFailover(for: serverDown))
  #expect(!RouteSelector.shouldFailover(for: ModelSwitchError.invalidEnvelope))
}
