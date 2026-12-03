import Foundation

/// 资源治理性能档位（对应后端 `--profile`）。
public enum PerformanceProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case quiet
    case balanced
    case turbo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .quiet: return "省心后台"
        case .balanced: return "均衡"
        case .turbo: return "全速"
        }
    }

    public var subtitle: String {
        switch self {
        case .quiet: return "8 页/批，后台低优先级，转换厚书时电脑保持流畅"
        case .balanced: return "12 页/批，速度与系统响应兼顾"
        case .turbo: return "16 页/批，离开电脑时满速运行"
        }
    }

    public var defaultSegmentPages: Int {
        switch self {
        case .quiet: return 8
        case .balanced: return 12
        case .turbo: return 16
        }
    }
}

/// MinerU 解析方式（对应 `--method`）。
public enum OCRMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto
    case ocr
    case txt

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动检测（推荐）"
        case .ocr: return "强制全页 OCR"
        case .txt: return "仅提取原生文字"
        }
    }
}

// MARK: - scribeflow inspect 结果

public enum InspectStatus: String, Codable, Equatable, Sendable {
    case ready
    case completed
    case resumable
    case externalConflict = "external_conflict"
    case workspaceConflict = "workspace_conflict"
}

public struct ExistingOutputInfo: Codable, Equatable, Sendable {
    public var chapters: Int
    public var chapterLevel: Int?
    public var createdAt: String?
    public var pageRange: String?
    public var hasBlocks: Bool

    enum CodingKeys: String, CodingKey {
        case chapters
        case chapterLevel = "chapter_level"
        case createdAt = "created_at"
        case pageRange = "page_range"
        case hasBlocks = "has_blocks"
    }
}

public struct ResumeInfo: Codable, Equatable, Sendable {
    public var completedPages: Int
    public var targetPages: Int
    public var completedSegments: Int
    public var totalSegments: Int
    public var startPage: Int
    public var endPage: Int
    public var lastError: String?
    public var ocr: [String: String]?

    public var savedLanguage: String? { ocr?["language"] }

    public var savedMethod: OCRMethod? {
        guard let raw = ocr?["method"] else { return nil }
        return OCRMethod(rawValue: raw)
    }

    public var savedFormulaEnable: Bool {
        ocr?["formula"] != "false"
    }

    public var savedTableEnable: Bool {
        ocr?["table"] != "false"
    }

    /// 对比未完成任务保存的 OCR 指纹与当前界面配置，返回差异项列表（空表示可直接续跑）。
    public func ocrMismatches(
        language: String,
        method: OCRMethod,
        formulaEnable: Bool,
        tableEnable: Bool
    ) -> [String] {
        guard let ocr else { return [] }
        var diffs: [String] = []
        if let saved = ocr["language"], saved != language {
            diffs.append("语言（上次为 \(saved)）")
        }
        if let saved = ocr["method"], saved != method.rawValue {
            diffs.append("解析方式（上次为 \(saved)）")
        }
        if savedFormulaEnable != formulaEnable {
            diffs.append("数学公式识别（上次为\(savedFormulaEnable ? "开" : "关")）")
        }
        if savedTableEnable != tableEnable {
            diffs.append("表格结构识别（上次为\(savedTableEnable ? "开" : "关")）")
        }
        return diffs
    }

    enum CodingKeys: String, CodingKey {
        case ocr
        case completedPages = "completed_pages"
        case targetPages = "target_pages"
        case completedSegments = "completed_segments"
        case totalSegments = "total_segments"
        case startPage = "start_page"
        case endPage = "end_page"
        case lastError = "last_error"
    }
}

public struct InspectResult: Codable, Equatable, Sendable {
    public var input: String
    public var output: String
    public var pageCount: Int
    public var fileSize: Int64
    public var textRatio: Double
    public var pdfKind: String
    public var status: InspectStatus
    public var conflictReason: String?
    public var existing: ExistingOutputInfo?
    public var resume: ResumeInfo?

    public var pdfKindLabel: String {
        switch pdfKind {
        case "scanned": return "扫描版 PDF"
        case "text": return "含文字层 PDF"
        case "mixed": return "图文混合 PDF"
        default: return "PDF"
        }
    }

    enum CodingKeys: String, CodingKey {
        case input, output, status, existing, resume
        case pageCount = "page_count"
        case fileSize = "file_size"
        case textRatio = "text_ratio"
        case pdfKind = "pdf_kind"
        case conflictReason = "conflict_reason"
    }
}

// MARK: - scribeflow preview 结果

public struct ChapterPreview: Codable, Equatable, Identifiable, Sendable {
    public var index: Int
    public var title: String
    public var filename: String
    public var startPage: Int
    public var endPage: Int
    public var blockCount: Int
    public var charCount: Int
    public var excerpt: String

    public var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index, title, filename, excerpt
        case startPage = "start_page"
        case endPage = "end_page"
        case blockCount = "block_count"
        case charCount = "char_count"
    }
}

public struct HeadingPreview: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var page: Int
    public var level: Int
    public var originalLevel: Int
    public var text: String
    public var isSplitPoint: Bool

    enum CodingKeys: String, CodingKey {
        case id, page, level, text
        case originalLevel = "original_level"
        case isSplitPoint = "is_split_point"
    }
}

public struct CleaningStats: Codable, Equatable, Sendable {
    public var ocrBlocks: Int
    public var outputBlocks: Int
    public var dropped: Int
    public var merged: Int
    public var levelsChanged: Int
    public var demoted: Int
    public var userOverrides: Int

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ocrBlocks = try container.decode(Int.self, forKey: .ocrBlocks)
        outputBlocks = try container.decode(Int.self, forKey: .outputBlocks)
        dropped = try container.decode(Int.self, forKey: .dropped)
        merged = try container.decode(Int.self, forKey: .merged)
        levelsChanged = try container.decode(Int.self, forKey: .levelsChanged)
        demoted = try container.decodeIfPresent(Int.self, forKey: .demoted) ?? 0
        userOverrides = try container.decode(Int.self, forKey: .userOverrides)
    }

    enum CodingKeys: String, CodingKey {
        case dropped, merged, demoted
        case ocrBlocks = "ocr_blocks"
        case outputBlocks = "output_blocks"
        case levelsChanged = "levels_changed"
        case userOverrides = "user_overrides"
    }
}

public struct AuditSample: Codable, Equatable, Identifiable, Sendable {
    public var action: String
    public var origin: String
    public var pages: [Int]
    public var reason: String
    public var detail: String
    public var preview: String

    public var id: String { "\(action)-\(origin)-\(pages)-\(preview)" }
}

public struct SavedCleaning: Codable, Equatable, Sendable {
    public var chapterLevel: Int?
    public var chapterLevelRequested: Int?
    public var crossPageMerge: Bool
    public var headingNormalize: Bool
    public var headingOverrides: [String: Int]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapterLevel = try container.decodeIfPresent(Int.self, forKey: .chapterLevel)
        chapterLevelRequested = try container.decodeIfPresent(Int.self, forKey: .chapterLevelRequested)
        crossPageMerge = try container.decodeIfPresent(Bool.self, forKey: .crossPageMerge) ?? true
        headingNormalize = try container.decodeIfPresent(Bool.self, forKey: .headingNormalize) ?? true
        headingOverrides = try container.decodeIfPresent([String: Int].self, forKey: .headingOverrides) ?? [:]
    }

    enum CodingKeys: String, CodingKey {
        case chapterLevel = "chapter_level"
        case chapterLevelRequested = "chapter_level_requested"
        case crossPageMerge = "cross_page_merge"
        case headingNormalize = "heading_normalize"
        case headingOverrides = "heading_overrides"
    }
}

public struct PreviewResult: Codable, Equatable, Sendable {
    public var output: String
    public var document: String
    public var sourcePath: String
    public var pageCount: Int
    public var convertedPages: Int?
    public var pageRange: String?
    public var levelCounts: [String: Int]
    public var autoLevel: Int?
    public var effectiveLevel: Int?
    public var chapters: [ChapterPreview]
    public var headings: [HeadingPreview]
    public var stats: CleaningStats
    public var auditSamples: [AuditSample]
    public var savedCleaning: SavedCleaning

    public var sortedLevels: [(level: Int, count: Int)] {
        levelCounts.compactMap { key, count in
            guard let lv = Int(key) else { return nil }
            return (lv, count)
        }
        .sorted { $0.level < $1.level }
    }

    enum CodingKeys: String, CodingKey {
        case output, document, chapters, headings, stats
        case sourcePath = "source_path"
        case pageCount = "page_count"
        case convertedPages = "converted_pages"
        case pageRange = "page_range"
        case levelCounts = "level_counts"
        case autoLevel = "auto_level"
        case effectiveLevel = "effective_level"
        case auditSamples = "audit_samples"
        case savedCleaning = "saved_cleaning"
    }
}
