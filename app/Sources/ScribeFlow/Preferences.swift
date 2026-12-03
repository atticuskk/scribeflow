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
    static let headingNormalize = "headingNormalize"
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
            headingNormalize: true,
            openWhenDone: false,
            developerMode: false,
        ])
    }

    /// 将未完成断点保存的 OCR 参数写回用户偏好，以便一键沿用上次参数续跑。
    static func applyOCRSettings(from resume: ResumeInfo, defaults: UserDefaults = .standard) {
        if let lang = resume.savedLanguage {
            defaults.set(lang, forKey: language)
        }
        if let method = resume.savedMethod {
            defaults.set(method.rawValue, forKey: ocrMethod)
        }
        defaults.set(resume.savedFormulaEnable, forKey: formulaEnable)
        defaults.set(resume.savedTableEnable, forKey: tableEnable)
    }

    static func conversionOptions(
        chapterLevel: Int? = nil,
        crossPageMerge: Bool? = nil,
        headingNormalize: Bool? = nil,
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
        options.headingNormalize = headingNormalize ?? defaults.bool(forKey: Self.headingNormalize)
        if let explicit = chapterLevel {
            options.chapterLevel = (1...6).contains(explicit) ? explicit : nil
        } else {
            options.chapterLevel = nil
        }
        options.pageRange = pageRange
        options.overridesFile = overridesFile
        return options
    }
}
