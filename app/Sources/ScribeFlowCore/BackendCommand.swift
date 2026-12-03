import Foundation

/// 一次转换或重新生成的用户选项（桌面端全程离线，不含在线 API 密钥配置）。
public struct ConversionOptions: Equatable, Sendable {
    public var overwrite = false
    public var fresh = false
    public var profile: PerformanceProfile = .quiet
    public var segmentPages: Int?
    public var pageRange: String?
    public var chapterLevel: Int?
    public var crossPageMerge = true
    public var headingNormalize = true
    public var keepOCROutput = false
    public var language = "ch"
    public var method: OCRMethod = .auto
    public var formulaEnable = true
    public var tableEnable = true
    public var modelSource = "modelscope"
    public var overridesFile: URL?

    public init() {}
}

/// 要交给 Python 后端执行的命令（流式长任务 + 毫秒级 JSON 查询）。
public enum BackendCommand: Equatable, Sendable {
    case convert(input: URL, output: URL, options: ConversionOptions)
    case reprocess(output: URL, options: ConversionOptions)
    case inspect(input: URL, output: URL?)
    case preview(
        output: URL,
        chapterLevel: Int? = nil,
        crossPageMerge: Bool = true,
        headingNormalize: Bool = true,
        overridesFile: URL? = nil,
        useSaved: Bool = false
    )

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

        case let .preview(output, chapterLevel, crossPageMerge, headingNormalize, overridesFile, useSaved):
            arguments += ["preview", output.path]
            if useSaved {
                arguments.append("--use-saved")
            } else {
                if let level = chapterLevel {
                    arguments += ["--chapter-level", String(level)]
                }
                if !crossPageMerge {
                    arguments.append("--no-cross-page-merge")
                }
                if !headingNormalize {
                    arguments.append("--no-heading-normalize")
                }
                if let overridesFile {
                    arguments += ["--overrides-json", overridesFile.path]
                }
            }
        }
        return arguments
    }

    private func appendCleaningArguments(_ options: ConversionOptions, to arguments: inout [String]) {
        if let level = options.chapterLevel { arguments += ["--chapter-level", String(level)] }
        if !options.crossPageMerge { arguments.append("--no-cross-page-merge") }
        if !options.headingNormalize { arguments.append("--no-heading-normalize") }
        if let overrides = options.overridesFile { arguments += ["--overrides-json", overrides.path] }
    }

    public var environment: [String: String] { [:] }
}
