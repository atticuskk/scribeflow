import Foundation

/// 内置 OpenAI 兼容服务商预设，选中后自动填好接口地址和推荐模型，用户只需粘贴 API 密钥。
struct AIProviderPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let baseURL: String
    let defaultModel: String
    let suggestedModels: [String]
    let requiresAPIKey: Bool
    let keyPlaceholder: String
    let note: String

    static let all: [AIProviderPreset] = [
        AIProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            suggestedModels: ["deepseek-chat", "deepseek-reasoner"],
            requiresAPIKey: true,
            keyPlaceholder: "sk-...",
            note: "性价比高，中文长书排版清洗稳定"
        ),
        AIProviderPreset(
            id: "openai",
            name: "OpenAI",
            baseURL: "",
            defaultModel: "gpt-4.1-mini",
            suggestedModels: ["gpt-4.1-mini", "gpt-4o-mini", "gpt-4.1"],
            requiresAPIKey: true,
            keyPlaceholder: "sk-...",
            note: "使用 OpenAI 官方默认接口"
        ),
        AIProviderPreset(
            id: "zhipu",
            name: "智谱 GLM",
            baseURL: "https://open.bigmodel.cn/api/paas/v4",
            defaultModel: "glm-4-flash",
            suggestedModels: ["glm-4-flash", "glm-4-plus", "glm-4-air"],
            requiresAPIKey: true,
            keyPlaceholder: "输入智谱 API Key",
            note: "国内直连，glm-4-flash 速度快"
        ),
        AIProviderPreset(
            id: "siliconflow",
            name: "硅基流动",
            baseURL: "https://api.siliconflow.cn/v1",
            defaultModel: "deepseek-ai/DeepSeek-V3",
            suggestedModels: ["deepseek-ai/DeepSeek-V3", "Qwen/Qwen2.5-72B-Instruct"],
            requiresAPIKey: true,
            keyPlaceholder: "sk-...",
            note: "聚合多种开源模型，国内访问稳定"
        ),
        AIProviderPreset(
            id: "dashscope",
            name: "通义千问",
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            defaultModel: "qwen-plus",
            suggestedModels: ["qwen-plus", "qwen-turbo", "qwen-max"],
            requiresAPIKey: true,
            keyPlaceholder: "sk-...",
            note: "阿里云百炼 OpenAI 兼容接口"
        ),
        AIProviderPreset(
            id: "ollama",
            name: "本地 Ollama",
            baseURL: "http://127.0.0.1:11434/v1",
            defaultModel: "qwen2.5:14b",
            suggestedModels: ["qwen2.5:14b", "qwen2.5:7b", "llama3.1:8b"],
            requiresAPIKey: false,
            keyPlaceholder: "本地无需真实密钥（留空即可）",
            note: "完全离线运行，内容不离开本机"
        ),
        AIProviderPreset(
            id: "custom",
            name: "自定义接口",
            baseURL: "",
            defaultModel: "",
            suggestedModels: [],
            requiresAPIKey: true,
            keyPlaceholder: "输入 API 密钥",
            note: "任意 OpenAI 兼容中转或自建服务"
        ),
    ]

    static func find(id: String) -> AIProviderPreset {
        all.first(where: { $0.id == id }) ?? all.last!
    }

    static func match(baseURL: String) -> AIProviderPreset {
        let normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalized.isEmpty { return find(id: "openai") }
        for preset in all where !preset.baseURL.isEmpty {
            let target = preset.baseURL.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if normalized == target { return preset }
        }
        return find(id: "custom")
    }
}
