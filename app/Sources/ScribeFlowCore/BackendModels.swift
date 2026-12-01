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
    public var hasAICache: Bool

    enum CodingKeys: String, CodingKey {
        case chapters
        case chapterLevel = "chapter_level"
        case createdAt = "created_at"
        case pageRange = "page_range"
        case hasBlocks = "has_blocks"
        case hasAICache = "has_ai_cache"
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

    enum CodingKeys: String, CodingKey {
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
    public var userOverrides: Int

    enum CodingKeys: String, CodingKey {
        case dropped, merged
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
    public var aiModel: String?
    public var headingOverrides: [String: Int]

    enum CodingKeys: String, CodingKey {
        case chapterLevel = "chapter_level"
        case chapterLevelRequested = "chapter_level_requested"
        case crossPageMerge = "cross_page_merge"
        case aiModel = "ai_model"
        case headingOverrides = "heading_overrides"
    }
}

public struct PreviewResult: Codable, Equatable, Sendable {
    public var output: String
    public var document: String
    public var sourcePath: String
    public var pageCount: Int
    public var levelCounts: [String: Int]
    public var autoLevel: Int?
    public var effectiveLevel: Int?
    public var chapters: [ChapterPreview]
    public var headings: [HeadingPreview]
    public var stats: CleaningStats
    public var auditSamples: [AuditSample]
    public var hasAICache: Bool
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
        case levelCounts = "level_counts"
        case autoLevel = "auto_level"
        case effectiveLevel = "effective_level"
        case auditSamples = "audit_samples"
        case hasAICache = "has_ai_cache"
        case savedCleaning = "saved_cleaning"
    }
}

// MARK: - scribeflow test-ai 结果

public struct AITestResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var model: String?
    public var baseURL: String?
    public var latencyMs: Int?
    public var jsonModeSupported: Bool?
    public var error: String?

    public init(
        ok: Bool,
        model: String? = nil,
        baseURL: String? = nil,
        latencyMs: Int? = nil,
        jsonModeSupported: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.model = model
        self.baseURL = baseURL
        self.latencyMs = latencyMs
        self.jsonModeSupported = jsonModeSupported
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case ok, model, error
        case baseURL = "base_url"
        case latencyMs = "latency_ms"
        case jsonModeSupported = "json_mode_supported"
    }
}
