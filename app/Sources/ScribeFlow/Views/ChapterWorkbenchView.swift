import ScribeFlowCore
import SwiftUI

private enum WorkbenchTab: String, CaseIterable, Identifiable {
    case chapters
    case headings
    case audit

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chapters: return "章节目录预览"
        case .headings: return "标题层级校对"
        case .audit: return "清洗审计摘要"
        }
    }
}

/// 交互式章节切分与清洗预览工作台：所见即所得切换切分层级、单条微调/降格/删除误标标题并秒级重新生成。
struct ChapterWorkbenchView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: WorkbenchTab = .chapters
    @State private var headingSearch = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.progress.isActive {
                RunningView(progress: model.progress)
            }
            if case let .failed(failure) = model.progress.phase {
                FailureView(failure: failure)
            }
            if let notice = model.workbenchSavedBanner, let preview = model.preview, !model.progress.isActive {
                savedConfirmationBanner(notice: notice, preview: preview)
            }

            if let preview = model.preview {
                headerBar(preview: preview)
                levelSelectorBar(preview: preview)
                toolbarTabs(preview: preview)

                Group {
                    switch tab {
                    case .chapters:
                        chaptersList(preview: preview)
                    case .headings:
                        headingsCalibrationList(preview: preview)
                    case .audit:
                        auditSummaryList(preview: preview)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))

                bottomActionBar(preview: preview)
            } else if model.isLoadingPreview {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在分析已识别的内容块与章节结构…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = model.previewError {
                ContentUnavailableView {
                    Label("无法加载预览", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button("返回转换页") { model.screen = .convert }
                }
            } else {
                ContentUnavailableView {
                    Label("尚未打开任何转换结果", systemImage: "book.pages")
                } description: {
                    Text("完成一次 PDF 转换，或选择已有的 ScribeFlow 输出目录后，可在这里实时预览并微调章节切分。")
                } actions: {
                    Button("打开已有输出目录…") { model.chooseOutputToWorkbench() }
                }
            }
        }
        .padding(20)
    }

    // MARK: 顶部信息、保存反馈与层级切换条

    private func savedConfirmationBanner(notice: String, preview: PreviewResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.title3)
            Text(notice)
                .font(.subheadline.weight(.medium))
            Spacer()
            let tocPath = URL(fileURLWithPath: preview.output).appendingPathComponent("TOC.md").path
            if FileManager.default.fileExists(atPath: tocPath) {
                Button("打开目录 TOC.md") { model.open(path: tocPath) }
                    .controlSize(.small)
            }
            Button("关闭") { model.dismissWorkbenchSavedBanner() }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.green.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.green.opacity(0.28)))
    }

    private func headerBar(preview: PreviewResult) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(URL(fileURLWithPath: preview.output).lastPathComponent)
                        .font(.title3.bold())
                        .lineLimit(1)
                    if model.isLoadingPreview {
                        ProgressView().controlSize(.small)
                    }
                    if model.workbenchDirty {
                        Text("预览未应用")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }
                let pageSummary: String = {
                    if let range = preview.pageRange, !range.isEmpty {
                        return "试转第 \(range) 页（全书 \(preview.pageCount) 页）"
                    }
                    return "共 \(preview.pageCount) 页"
                }()
                let activeHeadingCount = preview.headings.filter { $0.level > 0 }.count
                Text("\(pageSummary) · 将生成 \(preview.chapters.count) 个章节 · \(activeHeadingCount) 个标题 · 清洗后 \(preview.stats.outputBlocks) 块")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("打开文件夹") { model.open(path: preview.output) }
            Button("打开完整文档") { model.open(path: preview.document) }
        }
    }

    private func levelSelectorBar(preview: PreviewResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("按标题层级切分：").font(.subheadline.weight(.medium))

                // 自动推荐
                let autoHint = preview.autoLevel.map { "自动（H\($0)）" } ?? "自动（全文）"
                levelChip(title: autoHint, selected: model.workbenchChapterLevel == 0) {
                    model.updateWorkbenchChapterLevel(0)
                }

                // 实际检测到的各层级标题数量（不再靠猜！）
                ForEach(preview.sortedLevels, id: \.level) { item in
                    levelChip(
                        title: "第 \(item.level) 级 · \(item.count) 处",
                        selected: model.workbenchChapterLevel == item.level
                    ) {
                        model.updateWorkbenchChapterLevel(item.level)
                    }
                }

                Spacer()
            }

            HStack(spacing: 16) {
                Toggle(
                    "智能推断标题层级",
                    isOn: Binding(
                        get: { model.workbenchHeadingNormalize },
                        set: { model.updateWorkbenchHeadingNormalize($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .help("按“编 / 章 / 节 / 一、 / 1.1”等常见书籍编号模式自动区分平级标题，不改写正文")
                .disabled(model.progress.isActive)

                Toggle(
                    "合并跨页中文断句",
                    isOn: Binding(
                        get: { model.workbenchCrossPageMerge },
                        set: { model.updateWorkbenchCrossPageMerge($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .disabled(model.progress.isActive)

                if preview.stats.userOverrides > 0 {
                    Label("已手动微调 \(preview.stats.userOverrides) 处标题", systemImage: "pencil.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Button("还原微调") { model.resetHeadingOverrides() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(model.progress.isActive)
                }

                Spacer()
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func levelChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .background(selected ? Color.accentColor : Color.secondary.opacity(0.14))
        .foregroundStyle(selected ? .white : .primary)
        .clipShape(Capsule())
        .disabled(model.progress.isActive)
    }

    private func toolbarTabs(preview: PreviewResult) -> some View {
        HStack {
            Picker("", selection: $tab) {
                Text("章节目录预览（\(preview.chapters.count)）").tag(WorkbenchTab.chapters)
                Text("标题层级校对（\(preview.headings.count)）").tag(WorkbenchTab.headings)
                Text("清洗审计（删 \(preview.stats.dropped) / 并 \(preview.stats.merged)）").tag(WorkbenchTab.audit)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 520)

            Spacer()

            if tab == .headings {
                TextField("搜索标题文字…", text: $headingSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
        }
    }

    // MARK: Tab 1: 章节目录预览

    private func chaptersList(preview: PreviewResult) -> some View {
        let outputRoot = URL(fileURLWithPath: preview.output, isDirectory: true)
        return List(preview.chapters) { chapter in
            let chapterURL = outputRoot.appendingPathComponent("chapters").appendingPathComponent(chapter.filename)
            let canOpen = !model.workbenchDirty && FileManager.default.fileExists(atPath: chapterURL.path)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(format: "%03d", chapter.index))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(chapter.title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Text("第 \(chapter.startPage)–\(chapter.endPage) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(formatChars(chapter.charCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .trailing)
                    if canOpen {
                        Button("打开") { model.open(path: chapterURL.path) }
                            .controlSize(.mini)
                    }
                }
                if !chapter.excerpt.isEmpty {
                    Text(chapter.excerpt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text("chapters/\(chapter.filename)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
        .listStyle(.inset)
    }

    // MARK: Tab 2: 标题层级校对（支持调级 / 降为正文 / 删除误标块）

    private func headingsCalibrationList(preview: PreviewResult) -> some View {
        let filtered = headingSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? preview.headings
            : preview.headings.filter { $0.text.localizedCaseInsensitiveContains(headingSearch) }

        return List(filtered) { heading in
            HStack(spacing: 10) {
                Text("P.\(heading.page)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)

                if heading.isSplitPoint {
                    Text("切分点")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.18))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                } else if heading.level == 0 {
                    Text("正文")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                } else if heading.level == -1 {
                    Text("已删")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.16))
                        .foregroundStyle(.red)
                        .clipShape(Capsule())
                } else {
                    Color.clear.frame(width: 46, height: 1)
                }

                Text(heading.text)
                    .font(heading.isSplitPoint ? .body.weight(.semibold) : .body)
                    .foregroundStyle(heading.level <= 0 ? .secondary : .primary)
                    .strikethrough(heading.level == -1)
                    .lineLimit(2)

                Spacer()

                if heading.level != heading.originalLevel {
                    Text("原 H\(heading.originalLevel)")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }

                Picker(
                    "",
                    selection: Binding(
                        get: { heading.level },
                        set: { newLevel in
                            model.setHeadingOverride(
                                blockID: heading.id,
                                level: newLevel,
                                originalLevel: heading.originalLevel
                            )
                        }
                    )
                ) {
                    ForEach(1...6, id: \.self) { lv in
                        Text("H\(lv)").tag(lv)
                    }
                    Divider()
                    Text("降为正文").tag(0)
                    Text("删除此块").tag(-1)
                }
                .labelsHidden()
                .frame(width: 96)
                .disabled(model.progress.isActive)
            }
            .padding(.vertical, 2)
        }
        .listStyle(.inset)
    }

    // MARK: Tab 3: 清洗审计摘要

    private func auditSummaryList(preview: PreviewResult) -> some View {
        List {
            Section("汇总统计") {
                LabeledContent("原始 OCR 块数", value: "\(preview.stats.ocrBlocks)")
                LabeledContent("清洗后保留块数", value: "\(preview.stats.outputBlocks)")
                LabeledContent("已删除页眉 / 页码 / 广告 / 误标块", value: "\(preview.stats.dropped) 处")
                LabeledContent("已合并断行 / 跨页断句", value: "\(preview.stats.merged) 处")
                LabeledContent("标题层级调整", value: "\(preview.stats.levelsChanged) 处（含手动微调 \(preview.stats.userOverrides) 处）")
                if preview.stats.demoted > 0 {
                    LabeledContent("误标标题降格为正文", value: "\(preview.stats.demoted) 处")
                }
            }

            if !preview.auditSamples.isEmpty {
                Section("部分清洗记录抽样（最多 30 条）") {
                    ForEach(preview.auditSamples) { sample in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(actionLabel(sample.action))
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(actionColor(sample.action).opacity(0.16))
                                    .foregroundStyle(actionColor(sample.action))
                                    .clipShape(Capsule())
                                Text(sample.reason).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if let first = sample.pages.first {
                                    Text("第 \(first) 页").font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            if !sample.preview.isEmpty {
                                Text(sample.preview)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    // MARK: 底部应用栏

    private func bottomActionBar(preview: PreviewResult) -> some View {
        HStack {
            Text("调整切分层级、降格或删除误标标题仅复用已有 OCR 块，绝不改写正文，秒级完成。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                model.applyWorkbenchChanges()
            } label: {
                Label(
                    model.workbenchDirty ? "应用预览并更新 Markdown" : "按当前设置重新生成",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.progress.isActive)
        }
    }

    private func formatChars(_ count: Int) -> String {
        if count >= 10000 {
            return String(format: "%.1f 万字", Double(count) / 10000.0)
        }
        return "\(count) 字"
    }

    private func actionLabel(_ action: String) -> String {
        switch action {
        case "drop": return "删除"
        case "merge": return "合并"
        case "set_level": return "调级"
        case "demote": return "降格"
        default: return action
        }
    }

    private func actionColor(_ action: String) -> Color {
        switch action {
        case "drop": return .red
        case "merge": return .blue
        case "set_level": return .purple
        case "demote": return .orange
        default: return .secondary
        }
    }
}
