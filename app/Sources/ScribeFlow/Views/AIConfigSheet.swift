import ScribeFlowCore
import SwiftUI

/// 可复用的 AI 服务配置表单：内置服务商预设、修改即保存钥匙串、一键真实连通性测试。
struct AIConfigEditor: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.aiProvider) private var providerID = "deepseek"
    @AppStorage(Preferences.aiModel) private var aiModel = ""
    @AppStorage(Preferences.aiBaseURL) private var baseURL = ""
    @AppStorage(Preferences.aiConcurrency) private var concurrency = 4

    @State private var apiKey = ""
    @State private var keySaveError: String?

    private var currentPreset: AIProviderPreset {
        AIProviderPreset.find(id: providerID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("选择服务商预设").font(.subheadline.weight(.medium))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), spacing: 8)], spacing: 8) {
                    ForEach(AIProviderPreset.all) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            Text(preset.name)
                                .font(.callout)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(providerID == preset.id ? .accentColor : .secondary)
                    }
                }
                Text(currentPreset.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField("模型名称", text: $aiModel, prompt: Text(currentPreset.defaultModel.isEmpty ? "例如 deepseek-chat" : currentPreset.defaultModel))
                    .onChange(of: aiModel) { _, _ in model.clearAITestResult() }

                if !currentPreset.suggestedModels.isEmpty {
                    HStack(spacing: 6) {
                        Text("常用模型").font(.caption).foregroundStyle(.secondary)
                        ForEach(currentPreset.suggestedModels, id: \.self) { candidate in
                            Button(candidate) {
                                aiModel = candidate
                                model.clearAITestResult()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }

                TextField("接口地址（Base URL）", text: $baseURL, prompt: Text("使用 OpenAI 官方接口时留空"))
                    .onChange(of: baseURL) { _, _ in model.clearAITestResult() }

                SecureField("API 密钥", text: $apiKey, prompt: Text(currentPreset.keyPlaceholder))
                    .onChange(of: apiKey) { _, newValue in
                        keySaveError = model.saveAPIKey(newValue)
                        model.clearAITestResult()
                    }

                Stepper("并发请求数：\(concurrency) 路", value: $concurrency, in: 1...8)
            }
            .formStyle(.grouped)

            if let keySaveError {
                Label(keySaveError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 12) {
                Button {
                    _ = model.saveAPIKey(apiKey)
                    model.testAIConnection(model: aiModel, baseURL: baseURL, apiKey: apiKey)
                } label: {
                    if model.isTestingAI {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在测试连接…")
                        }
                    } else {
                        Label("测试连接", systemImage: "bolt.horizontal.circle")
                    }
                }
                .disabled(model.isTestingAI || aiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let result = model.aiTestResult {
                    if result.ok {
                        let ms = result.latencyMs.map { "\($0) ms" } ?? ""
                        let mode = (result.jsonModeSupported ?? true) ? "JSON 模式" : "兼容模式"
                        Label("连接成功（\(ms)，\(mode)）", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Label(result.error ?? "测试失败", systemImage: "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
                Spacer()
            }

            Text("密钥自动加密存储在 macOS 钥匙串中，不写入日志。AI 仅能返回删除/合并/调整标题层级三类块级操作，正文不会被改写。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            apiKey = model.cachedAPIKey
            if aiModel.isEmpty && baseURL.isEmpty {
                applyPreset(AIProviderPreset.find(id: providerID))
            }
        }
    }

    private func applyPreset(_ preset: AIProviderPreset) {
        providerID = preset.id
        if preset.id != "custom" {
            baseURL = preset.baseURL
            if !preset.defaultModel.isEmpty {
                aiModel = preset.defaultModel
            }
        }
        model.clearAITestResult()
    }
}

/// 从工作台或工具栏就地弹出的 AI 配置弹窗，配完测通可直接触发 AI 清洗。
struct AIConfigSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("AI 清洗服务配置", systemImage: "sparkles")
                    .font(.title3.bold())
                Spacer()
                Button("完成") {
                    finish()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }

            AIConfigEditor()
        }
        .padding(20)
        .frame(width: 540)
    }

    private func finish() {
        let shouldRunAI = model.pendingAITriggerAfterConfig && model.isAIConfigured
        model.pendingAITriggerAfterConfig = false
        dismiss()
        if shouldRunAI {
            model.applyWorkbenchChanges(withAI: true)
        }
    }
}
