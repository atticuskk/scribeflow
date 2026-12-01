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

/// 交互式章节切分与清洗预览工作台：所见即所得切换切分层级、单条微调误标标题、一键 AI 清洗并秒级重新生成。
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

    // MARK: 顶部信息与层级切换条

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
                Text("共 \(preview.pageCount) 页 · 将生成 \(preview.chapters.count) 个章节 · \(preview.headings.count) 个标题 · 清洗后 \(preview.stats.outputBlocks) 块")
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
                    "合并跨页中文断句",
                    isOn: Binding(
                        get: { model.workbenchCrossPageMerge },
                        set: { model.updateWorkbenchCrossPageMerge($0) }
                    )
                )
                .toggleStyle(.checkbox)

                if preview.stats.userOverrides > 0 {
                    Label("已手动微调 \(preview.stats.userOverrides) 处标题", systemImage: "pencil.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Button("还原微调") { model.resetHeadingOverrides() }
                        .buttonStyle(.link)
                        .font(.caption)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        model.showAIConfigSheet = true
                    } label: {
                        Label("AI：\(model.aiSummaryBadge)", systemImage: "sparkles")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        model.applyWorkbenchChanges(withAI: true)
                    } label: {
                        Label(preview.hasAICache ? "使用 AI 清洗（有缓存）" : "运行 AI 清洗", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.progress.isActive)
                }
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
        List(preview.chapters) { chapter in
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

    // MARK: Tab 2: 标题层级校对（修正 OCR 错标层级）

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
                } else {
                    Color.clear.frame(width: 46, height: 1)
                }

                Text(heading.text)
                    .font(heading.isSplitPoint ? .body.weight(.semibold) : .body)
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
                }
                .labelsHidden()
                .frame(width: 72)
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
                LabeledContent("已删除页眉 / 页码 / 广告", value: "\(preview.stats.dropped) 处")
                LabeledContent("已合并断行 / 跨页断句", value: "\(preview.stats.merged) 处")
                LabeledContent("标题层级调整", value: "\(preview.stats.levelsChanged) 处（含手动微调 \(preview.stats.userOverrides) 处）")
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
            Text("调整切分层级和标题微调仅复用已有 OCR 块，无需重新识别，秒级完成。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                model.applyWorkbenchChanges(withAI: false)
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
        default: return action
        }
    }

    private func actionColor(_ action: String) -> Color {
        switch action {
        case "drop": return .red
        case "merge": return .blue
        case "set_level": return .purple
        default: return .secondary
        }
    }
}
