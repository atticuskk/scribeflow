import Foundation
import ScribeFlowCore

/// 用户偏好的键和默认值。界面通过 @AppStorage 读写，启动转换时由 `conversionOptions()` 汇总。
enum Preferences {
    static let performanceProfile = "performanceProfile"
    static let language = "ocrLanguage"
    static let ocrMethod = "ocrMethod"
    static let formulaEnable = "formulaEnable"
    static let tableEnable = "tableEnable"
    static let modelSource = "modelSource"
    static let keepOCROutput = "keepOCROutput"
    static let crossPageMerge = "crossPageMerge"
    static let chapterLevel = "chapterLevel"  // 0 表示自动
    static let openWhenDone = "openWhenDone"
    static let developerMode = "developerMode"

    struct Language: Identifiable {
        let id: String
        let name: String
    }

    /// MinerU pipeline 后端支持的常用 OCR 语言。
    static let languages = [
        Language(id: "ch", name: "简体中文 / 英文"),
        Language(id: "chinese_cht", name: "繁体中文"),
        Language(id: "en", name: "英文"),
        Language(id: "japan", name: "日文"),
        Language(id: "korean", name: "韩文"),
        Language(id: "latin", name: "拉丁语系"),
    ]

    static func registerDefaults(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            performanceProfile: PerformanceProfile.quiet.rawValue,
            language: "ch",
            ocrMethod: OCRMethod.auto.rawValue,
            formulaEnable: true,
            tableEnable: true,
            modelSource: "modelscope",
            keepOCROutput: false,
            crossPageMerge: true,
            chapterLevel: 0,
            openWhenDone: false,
            developerMode: false,
        ])
    }

    static func conversionOptions(
        chapterLevel: Int? = nil,
        crossPageMerge: Bool? = nil,
        pageRange: String? = nil,
        overridesFile: URL? = nil,
        defaults: UserDefaults = .standard
    ) -> ConversionOptions {
        var options = ConversionOptions()
        options.profile = PerformanceProfile(rawValue: defaults.string(forKey: performanceProfile) ?? "") ?? .quiet
        options.language = defaults.string(forKey: language) ?? "ch"
        options.method = OCRMethod(rawValue: defaults.string(forKey: ocrMethod) ?? "") ?? .auto
        options.formulaEnable = defaults.bool(forKey: formulaEnable)
        options.tableEnable = defaults.bool(forKey: tableEnable)
        options.modelSource = defaults.string(forKey: modelSource) ?? "modelscope"
        options.keepOCROutput = defaults.bool(forKey: keepOCROutput)
        options.crossPageMerge = crossPageMerge ?? defaults.bool(forKey: Self.crossPageMerge)
        if let explicit = chapterLevel {
            options.chapterLevel = (1...6).contains(explicit) ? explicit : nil
        } else {
            let stored = defaults.integer(forKey: Self.chapterLevel)
            options.chapterLevel = (1...6).contains(stored) ? stored : nil
        }
        options.pageRange = pageRange
        options.overridesFile = overridesFile
        return options
    }
}
