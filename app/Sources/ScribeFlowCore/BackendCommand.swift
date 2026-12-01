import Foundation

public struct AIOptions: Equatable, Sendable {
    public var model: String
    public var baseURL: String
    public var apiKey: String
    public var concurrency: Int

    public init(model: String, baseURL: String = "", apiKey: String, concurrency: Int = 4) {
        self.model = model
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.concurrency = max(1, concurrency)
    }
}

/// 一次转换或重新生成的用户选项。
public struct ConversionOptions: Equatable, Sendable {
    public var overwrite = false
    public var fresh = false
    public var profile: PerformanceProfile = .quiet
    public var segmentPages: Int?
    public var pageRange: String?
    public var chapterLevel: Int?
    public var crossPageMerge = true
    public var keepOCROutput = false
    public var language = "ch"
    public var method: OCRMethod = .auto
    public var formulaEnable = true
    public var tableEnable = true
    public var modelSource = "modelscope"
    public var overridesFile: URL?
    public var ai: AIOptions?

    public init() {}
}

/// 要交给 Python 后端执行的命令（流式长任务 + 毫秒级 JSON 查询）。
public enum BackendCommand: Equatable, Sendable {
    case convert(input: URL, output: URL, options: ConversionOptions)
    case reprocess(output: URL, options: ConversionOptions)
    case inspect(input: URL, output: URL?)
    case preview(
        output: URL,
        chapterLevel: Int?,
        crossPageMerge: Bool,
        overridesFile: URL?,
        useCachedAI: Bool,
        aiModel: String?
    )
    case testAI(AIOptions)

    public var arguments: [String] {
        var arguments = ["-m", "scribeflow"]
        switch self {
        case let .convert(input, output, options):
            arguments += [
                "convert", input.path, "--output", output.path,
                "--profile", options.profile.rawValue,
                "--method", options.method.rawValue,
                "--lang", options.language,
                "--model-source", options.modelSource,
            ]
            if let pages = options.segmentPages {
                arguments += ["--segment-pages", String(pages)]
            }
            if let range = options.pageRange?.trimmingCharacters(in: .whitespacesAndNewlines), !range.isEmpty {
                arguments += ["--page-range", range]
            }
            if !options.formulaEnable { arguments.append("--no-formula") }
            if !options.tableEnable { arguments.append("--no-table") }
            if options.overwrite { arguments.append("--overwrite") }
            if options.fresh { arguments.append("--fresh") }
            if options.keepOCROutput { arguments.append("--keep-ocr-output") }
            appendCleaningArguments(options, to: &arguments)
            arguments += ["--events", "jsonl"]

        case let .reprocess(output, options):
            arguments += ["reprocess", output.path]
            appendCleaningArguments(options, to: &arguments)
            arguments += ["--events", "jsonl"]

        case let .inspect(input, output):
            arguments += ["inspect", input.path]
            if let output {
                arguments += ["--output", output.path]
            }

        case let .preview(output, chapterLevel, crossPageMerge, overridesFile, useCachedAI, aiModel):
            arguments += ["preview", output.path]
            if let level = chapterLevel {
                arguments += ["--chapter-level", String(level)]
            }
            if !crossPageMerge {
                arguments.append("--no-cross-page-merge")
            }
            if let overridesFile {
                arguments += ["--overrides-json", overridesFile.path]
            }
            if useCachedAI {
                arguments.append("--use-cached-ai")
                if let aiModel, !aiModel.isEmpty {
                    arguments += ["--ai-model", aiModel]
                }
            }

        case let .testAI(ai):
            arguments += ["test-ai", "--ai-model", ai.model]
            let baseURL = ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseURL.isEmpty {
                arguments += ["--ai-base-url", baseURL]
            }
        }
        return arguments
    }

    private func appendCleaningArguments(_ options: ConversionOptions, to arguments: inout [String]) {
        if let level = options.chapterLevel { arguments += ["--chapter-level", String(level)] }
        if !options.crossPageMerge { arguments.append("--no-cross-page-merge") }
        if let overrides = options.overridesFile { arguments += ["--overrides-json", overrides.path] }
        if let ai = options.ai {
            arguments += ["--ai", "--ai-model", ai.model]
            let baseURL = ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseURL.isEmpty { arguments += ["--ai-base-url", baseURL] }
            if ai.concurrency != 4 { arguments += ["--ai-concurrency", String(ai.concurrency)] }
        }
    }

    /// 通过环境变量而不是命令行参数传递密钥，避免出现在进程列表里。
    public var environment: [String: String] {
        switch self {
        case let .convert(_, _, options), let .reprocess(_, options):
            guard let ai = options.ai else { return [:] }
            return ["SCRIBEFLOW_AI_API_KEY": ai.apiKey]
        case let .testAI(ai):
            return ["SCRIBEFLOW_AI_API_KEY": ai.apiKey]
        case .inspect, .preview:
            return [:]
        }
    }
}
