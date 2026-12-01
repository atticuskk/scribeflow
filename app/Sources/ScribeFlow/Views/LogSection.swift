import SwiftUI

struct DiagnosticsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.developerMode) private var developerMode = false

    var body: some View {
        if developerMode, !model.progress.diagnostics.isEmpty {
            DisclosureGroup("开发者诊断") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.progress.diagnostics.keys.sorted(), id: \.self) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(section.uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
                            let values = model.progress.diagnostics[section] ?? [:]
                            ForEach(values.keys.sorted(), id: \.self) { key in
                                HStack(alignment: .top) {
                                    Text(key).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                                    Text(values[key] ?? "").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
    }
}
