import ScribeFlowCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            OCRSettings().tabItem { Label("性能与 OCR", systemImage: "gauge.with.dots.needle.33percent") }
            GeneralSettings().tabItem { Label("通用与高级", systemImage: "gearshape") }
        }
        .frame(width: 500)
        .padding(20)
    }
}

private struct OCRSettings: View {
    @AppStorage(Preferences.performanceProfile) private var profileRaw = PerformanceProfile.quiet.rawValue
    @AppStorage(Preferences.language) private var language = "ch"
    @AppStorage(Preferences.ocrMethod) private var methodRaw = OCRMethod.auto.rawValue
    @AppStorage(Preferences.formulaEnable) private var formulaEnable = true
    @AppStorage(Preferences.tableEnable) private var tableEnable = true
    @AppStorage(Preferences.modelSource) private var modelSource = "modelscope"

    var body: some View {
        Form {
            Picker("默认性能档位", selection: $profileRaw) {
                ForEach(PerformanceProfile.allCases) { item in
                    Text("\(item.displayName)（\(item.defaultSegmentPages) 页/批）").tag(item.rawValue)
                }
            }
            Text("省心后台档位会自动限制 MinerU 线程与显存预算、降低进程优先级并在内存超阈值时平滑重启服务，16 GB 内存 Mac 推荐保持默认。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("默认识别语言", selection: $language) {
                ForEach(Preferences.languages) { Text($0.name).tag($0.id) }
            }

            Picker("PDF 解析方式", selection: $methodRaw) {
                ForEach(OCRMethod.allCases) { Text($0.displayName).tag($0.rawValue) }
            }

            Toggle("识别数学公式（人文社科书可关闭以省内存）", isOn: $formulaEnable)
            Toggle("识别表格结构", isOn: $tableEnable)

            Picker("模型下载源", selection: $modelSource) {
                Text("ModelScope（国内推荐）").tag("modelscope")
                Text("Hugging Face").tag("huggingface")
                Text("本地模型").tag("local")
            }
        }
        .formStyle(.grouped)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Preferences.headingNormalize) private var headingNormalize = true
    @AppStorage(Preferences.crossPageMerge) private var crossPageMerge = true
    @AppStorage(Preferences.openWhenDone) private var openWhenDone = false
    @AppStorage(Preferences.keepOCROutput) private var keepOCROutput = false
    @AppStorage(Preferences.developerMode) private var developerMode = false

    var body: some View {
        Form {
            Toggle("默认按书籍编号智能推断标题层级（编 / 章 / 节 / 一、）", isOn: $headingNormalize)
            Toggle("默认合并被分页截断的中文句子", isOn: $crossPageMerge)
            Toggle("完成后自动在 Finder 中打开输出文件夹", isOn: $openWhenDone)
            Toggle("在输出目录中额外保留 MinerU 原始结果（会增加磁盘占用，不影响重新生成）", isOn: $keepOCROutput)
            Toggle("开发者模式（显示 OCR 详细诊断信息）", isOn: $developerMode)
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                LabeledContent("版本", value: version)
            }
        }
        .formStyle(.grouped)
    }
}
