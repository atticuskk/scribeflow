import ScribeFlowCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var bindable = model
        NavigationSplitView {
            RecentSidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            Group {
                switch model.screen {
                case .convert:
                    ConvertWorkspaceView()
                case .workbench:
                    ChapterWorkbenchView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $bindable.screen) {
                    Text("转换 PDF").tag(WorkspaceScreen.convert)
                    Text("章节工作台").tag(WorkspaceScreen.workbench)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.showLogSheet = true
                } label: {
                    Label("运行日志", systemImage: "terminal")
                }
                .help("查看 MinerU 与后端运行日志")
            }
        }
        .sheet(isPresented: $bindable.showLogSheet) {
            LogSheetView()
                .environment(model)
        }
        .alert(
            "提示",
            isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } }),
            actions: { Button("好") { model.alertMessage = nil } },
            message: { Text(model.alertMessage ?? "") }
        )
        .onOpenURL { url in
            model.handleOpenURLs([url])
        }
    }
}

/// 左侧最近书籍列表：厚书中断续跑或事后重调章节一键直达，不用在 Finder 中翻找目录。
private struct RecentSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("快捷入口") {
                Button {
                    model.screen = .convert
                    model.choosePDF()
                } label: {
                    Label("选择新 PDF…", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
                .disabled(model.progress.isActive)

                Button {
                    model.chooseOutputToWorkbench()
                } label: {
                    Label("打开已有输出目录…", systemImage: "folder.badge.gearshape")
                }
                .buttonStyle(.plain)
                .disabled(model.progress.isActive)
            }

            if !model.recents.items.isEmpty {
                Section("最近处理") {
                    ForEach(model.recents.items) { book in
                        Button {
                            model.openRecent(book)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Image(systemName: book.isCompleted ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                                        .font(.caption)
                                        .foregroundStyle(book.isCompleted ? .green : .orange)
                                    Text(book.title)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                }
                                HStack(spacing: 6) {
                                    if book.pageCount > 0 {
                                        Text("\(book.pageCount) 页")
                                    }
                                    if let chapters = book.chapters {
                                        Text("\(chapters) 章")
                                    } else if !book.isCompleted {
                                        Text("未完成")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.progress.isActive)
                        .contextMenu {
                            Button("在 Finder 中显示输出") { model.reveal(path: book.outputPath) }
                            Button("从列表移除", role: .destructive) {
                                model.recents.remove(outputPath: book.outputPath)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

/// 极简厚书转换主工作区：拖入即探测状态（支持单本或多本队列），只需关注性能档位与识别语言，章节切分放到转后工作台所见即所得调整。
private struct ConvertWorkspaceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SourceCard()
                if !model.batchQueue.isEmpty {
                    BatchQueueCard()
                }
                PreflightBanner()
                QuickSettingsCard()
                ActionBar()
                StatusSection()
                DiagnosticsSection()
            }
            .padding(24)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct SourceCard: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: model.inputPDF == nil ? "arrow.down.doc" : "doc.richtext.fill")
                .font(.system(size: 34))
                .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

            if let pdf = model.inputPDF {
                Text(pdf.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.isInspecting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在探测 PDF 页数与已有进度…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if let info = model.inspectResult {
                    HStack(spacing: 10) {
                        Label("\(info.pageCount) 页", systemImage: "doc.on.doc")
                        Label(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file), systemImage: "internaldrive")
                        Label(info.pdfKindLabel, systemImage: info.pdfKind == "text" ? "text.alignleft" : "viewfinder")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(pdf.deletingLastPathComponent().path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("把扫描版 PDF 拖到这里（支持多选排队）").font(.headline)
                Text("专为数百页厚书优化：后台限流不卡顿 · 转换防休眠 · 按页断点续跑 · 转完后可视化切分章节")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button(model.inputPDF == nil ? "选择 PDF…" : "更换 / 添加 PDF…") { model.choosePDF() }
                    .disabled(model.progress.isActive)
                if model.inputPDF != nil {
                    Button("更改输出位置…") { model.chooseOutputParent() }
                        .disabled(model.progress.isActive)
                }
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 148)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isTargeted ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.32),
                    style: StrokeStyle(lineWidth: 1.5, dash: [7])
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.progress.isActive else { return false }
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            guard !pdfs.isEmpty else { return false }
            model.handleOpenURLs(pdfs)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

/// 多 PDF 顺序转换队列卡片：拖入或选择多本 PDF 时出现，按当前档位依次自动转换。
private struct BatchQueueCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.batchQueue) { item in
                    HStack(spacing: 8) {
                        statusIcon(for: item.status)
                        Text(item.title)
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        statusTrailing(for: item)
                    }
                    .padding(.vertical, 2)
                }

                Divider()

                HStack {
                    Text("批量队列将按当前性能档位与 OCR 设置依次转换，期间自动防止系统休眠。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空队列") { model.clearQueue() }
                        .disabled(model.progress.isActive)
                    Button("开始批量转换") { model.startBatchQueue() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.progress.isActive || !model.hasPendingBatchItems)
                }
            }
            .padding(6)
        } label: {
            Label("批量转换队列（\(model.batchQueue.count) 本）", systemImage: "list.bullet.rectangle")
        }
    }

    @ViewBuilder
    private func statusIcon(for status: BatchItemStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func statusTrailing(for item: QueuedBook) -> some View {
        switch item.status {
        case .pending:
            Text("等待中").font(.caption).foregroundStyle(.secondary)
            if !model.progress.isActive {
                Button {
                    model.removeFromQueue(id: item.id)
                } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        case .running:
            Text("转换中…").font(.caption).foregroundStyle(.blue)
        case let .completed(chapters, output):
            Text("\(chapters) 章").font(.caption).foregroundStyle(.secondary)
            Button("进工作台") { model.openWorkbench(for: output) }
                .controlSize(.mini)
                .disabled(model.progress.isActive)
        case let .failed(reason):
            Text(reason)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .trailing)
        }
    }
}

/// 前置状态感知条：把“撞目录 / 有未完成进度 / 参数不匹配 / 仅试转部分页”提前展示为清晰可执行的操作。
private struct PreflightBanner: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.language) private var language = "ch"
    @AppStorage(Preferences.ocrMethod) private var methodRaw = OCRMethod.auto.rawValue
    @AppStorage(Preferences.formulaEnable) private var formulaEnable = true
    @AppStorage(Preferences.tableEnable) private var tableEnable = true

    private var currentMethod: OCRMethod {
        OCRMethod(rawValue: methodRaw) ?? .auto
    }

    var body: some View {
        if let err = model.inspectError {
            banner(color: .orange, icon: "exclamationmark.triangle") {
                Text(err).font(.caption)
                Spacer()
            }
        } else if let info = model.inspectResult, !model.progress.isActive {
            switch info.status {
            case .ready:
                EmptyView()
            case .resumable:
                if let resume = info.resume {
                    let mismatches = resume.ocrMismatches(
                        language: language,
                        method: currentMethod,
                        formulaEnable: formulaEnable,
                        tableEnable: tableEnable
                    )
                    if !mismatches.isEmpty {
                        banner(color: .orange, icon: "exclamationmark.triangle.fill") {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("未完成进度（已识别 \(resume.completedPages)/\(resume.targetPages) 页）与当前 OCR 设置不一致")
                                    .font(.subheadline.weight(.medium))
                                Text("差异项：\(mismatches.joined(separator: "、"))。沿用上次参数可直接续跑，或放弃旧进度重新开始。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("重新开始") { model.startConversion(fresh: true) }
                            Button("沿用上次参数继续") { model.restoreResumeOCRSettingsAndContinue() }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        banner(color: .blue, icon: "arrow.clockwise.circle.fill") {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("检测到未完成进度：已识别 \(resume.completedPages)/\(resume.targetPages) 页")
                                    .font(.subheadline.weight(.medium))
                                Text("点击“继续转换”将自动跳过已完成页面；切换性能档位也不会丢失进度。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("重新开始") { model.startConversion(fresh: true) }
                            Button("继续转换") { model.startConversion() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            case .completed:
                banner(color: .green, icon: "checkmark.circle.fill") {
                    VStack(alignment: .leading, spacing: 2) {
                        let chapters = info.existing?.chapters ?? 0
                        if let range = info.existing?.pageRange, !range.isEmpty {
                            Text("该位置已有试转结果（第 \(range) 页，\(chapters) 个章节）")
                                .font(.subheadline.weight(.medium))
                            Text("可先去章节工作台确认排版效果，满意后再转换全书。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("该位置已有转换结果（\(chapters) 个章节）")
                                .font(.subheadline.weight(.medium))
                            Text("可以直接进入章节工作台微调切分与标题层级，无需重跑 OCR。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let range = info.existing?.pageRange, !range.isEmpty {
                        Button("转换全书") { model.startConversion(overwrite: true, forceFullRange: true) }
                    } else {
                        Button("覆盖重转") { model.startConversion(overwrite: true) }
                    }
                    Button("调整章节") {
                        model.openWorkbench(for: URL(fileURLWithPath: info.output, isDirectory: true))
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .externalConflict:
                banner(color: .orange, icon: "folder.badge.questionmark") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同名输出文件夹已存在（非 ScribeFlow 生成）")
                            .font(.subheadline.weight(.medium))
                        Text("为保护原有文件不会被覆盖，请更改输出位置。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("更改输出位置…") { model.chooseOutputParent() }
                }
            case .workspaceConflict:
                banner(color: .orange, icon: "exclamationmark.triangle.fill") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.conflictReason ?? "输出位置存在冲突的旧任务记录")
                            .font(.subheadline.weight(.medium))
                        Text("可以放弃旧的未完成记录并重新开始转换。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("放弃旧记录并开始") { model.startConversion(fresh: true) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func banner<Content: View>(color: Color, icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
            content()
        }
        .padding(12)
        .background(color.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.28)))
    }
}

private struct QuickSettingsCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.performanceProfile) private var profileRaw = PerformanceProfile.quiet.rawValue
    @AppStorage(Preferences.language) private var language = "ch"
    @AppStorage(Preferences.formulaEnable) private var formulaEnable = true
    @State private var showMore = false

    private var profile: PerformanceProfile {
        PerformanceProfile(rawValue: profileRaw) ?? .quiet
    }

    var body: some View {
        @Bindable var bindable = model
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    Text("性能档位").frame(width: 72, alignment: .leading)
                    Picker("", selection: $profileRaw) {
                        ForEach(PerformanceProfile.allCases) { item in
                            Text(item.displayName).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    Spacer()
                }
                Text(profile.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 76)

                HStack {
                    Text("识别语言").frame(width: 72, alignment: .leading)
                    Picker("", selection: $language) {
                        ForEach(Preferences.languages) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 190)

                    Spacer()

                    Toggle("识别数学公式", isOn: $formulaEnable)
                        .toggleStyle(.checkbox)
                        .help("纯文科 / 法学 / 社科厚书关闭公式识别可显著降低内存占用并加快速度")
                }

                DisclosureGroup("页码范围与输出路径", isExpanded: $showMore) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("转换范围").frame(width: 72, alignment: .leading)
                            Picker("", selection: $bindable.pageRangeMode) {
                                ForEach(PageRangeMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 300)

                            if model.pageRangeMode == .custom {
                                TextField("如 1-30", text: $bindable.customPageRange)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)
                            }
                            Spacer()
                        }
                        if let output = model.proposedOutput {
                            HStack {
                                Text("输出目录").frame(width: 72, alignment: .leading)
                                Text(output.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("更改…") { model.chooseOutputParent() }
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline)
            }
            .padding(6)
            .disabled(model.progress.isActive)
        } label: {
            Label("转换设置", systemImage: "slider.horizontal.3")
        }
    }
}

private struct ActionBar: View {
    @Environment(AppModel.self) private var model

    private var primaryButtonTitle: String {
        switch model.inspectResult?.status {
        case .resumable: return "继续转换"
        case .completed: return "覆盖重新转换"
        case .workspaceConflict: return "放弃旧记录并开始"
        default:
            return model.pageRangeMode == .trial10 ? "试转前 10 页" : "开始转换"
        }
    }

    var body: some View {
        HStack {
            if model.progress.isActive {
                Button("停止并保存进度", role: .destructive) { model.cancel() }
                    .disabled(model.progress.phase == .cancelling)
            } else {
                Text("转换完成后自动进入章节工作台，可所见即所得调整章节切分。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                let status = model.inspectResult?.status
                model.startConversion(
                    overwrite: status == .completed,
                    fresh: status == .workspaceConflict
                )
            } label: {
                Label(primaryButtonTitle, systemImage: "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canStart || model.inspectResult?.status == .externalConflict)
        }
    }
}
