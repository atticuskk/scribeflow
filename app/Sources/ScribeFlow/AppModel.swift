import AppKit
import Observation
import ScribeFlowCore
import UniformTypeIdentifiers

enum WorkspaceScreen: String, CaseIterable {
    case convert
    case workbench
}

enum PageRangeMode: String, CaseIterable, Identifiable {
    case full
    case trial10
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "全书"
        case .trial10: return "试转前 10 页"
        case .custom: return "指定页码"
        }
    }
}

enum BatchItemStatus: Equatable {
    case pending
    case running
    case completed(chapters: Int, output: URL)
    case failed(String)
}

struct QueuedBook: Identifiable, Equatable {
    var id: String { inputURL.path }
    var inputURL: URL
    var outputURL: URL
    var status: BatchItemStatus = .pending

    var title: String {
        inputURL.deletingPathExtension().lastPathComponent
    }
}

/// 主界面状态协调器（纯本地离线流程）。日志流拆分到独立 `LogStore`，不触发主界面重绘。
@MainActor
@Observable
final class AppModel {
    let logStore = LogStore()
    let recents = RecentStore()

    var screen: WorkspaceScreen = .convert

    // MARK: 转换页状态
    var inputPDF: URL?
    var outputParent: URL?
    var pageRangeMode: PageRangeMode = .full
    var customPageRange = ""
    private(set) var inspectResult: InspectResult?
    private(set) var isInspecting = false
    private(set) var inspectError: String?

    // MARK: 多书批量队列
    private(set) var batchQueue: [QueuedBook] = []
    private(set) var activeBatchID: String?

    // MARK: 运行进度
    private(set) var progress = ConversionProgress()
    private(set) var currentStepStartedAt: Date?
    private(set) var lastOutput: URL?
    var alertMessage: String?

    // MARK: 章节与清洗预览工作台
    private(set) var workbenchOutput: URL?
    private(set) var preview: PreviewResult?
    private(set) var isLoadingPreview = false
    private(set) var previewError: String?
    var workbenchChapterLevel = 0  // 0 表示自动
    var workbenchCrossPageMerge = true
    var workbenchHeadingNormalize = true
    var workbenchHeadingOverrides: [String: Int] = [:]
    private(set) var workbenchSavedBanner: String?

    // MARK: 日志弹窗
    var showLogSheet = false

    @ObservationIgnored private var process: BackendProcess?
    @ObservationIgnored private var lastCommand: BackendCommand?
    @ObservationIgnored private var openWhenDone = false
    @ObservationIgnored private var onBackendExit: (() -> Void)?
    @ObservationIgnored private var inspectTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var tempOverridesURL: URL?
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?
    @ObservationIgnored private var stopBatchAfterCurrent = false

    var proposedOutput: URL? {
        guard let inputPDF, let outputParent else { return nil }
        let stem = inputPDF.deletingPathExtension().lastPathComponent
        return outputParent.appendingPathComponent("\(stem)-Markdown", isDirectory: true)
    }

    var effectivePageRange: String? {
        switch pageRangeMode {
        case .full: return nil
        case .trial10:
            if let total = inspectResult?.pageCount, total <= 10 { return nil }
            return "1-10"
        case .custom:
            let trimmed = customPageRange.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    var canStart: Bool {
        proposedOutput != nil && !progress.isActive
    }

    var hasPendingBatchItems: Bool {
        batchQueue.contains { $0.status == .pending }
    }

    /// 精确比对工作台当前编辑状态与已保存配置，改回原值自动消除“预览未应用”标记。
    var workbenchDirty: Bool {
        guard let saved = preview?.savedCleaning else { return false }
        let savedLevel = saved.chapterLevelRequested ?? 0
        return workbenchChapterLevel != savedLevel
            || workbenchCrossPageMerge != saved.crossPageMerge
            || workbenchHeadingNormalize != saved.headingNormalize
            || workbenchHeadingOverrides != saved.headingOverrides
    }

    // MARK: 选择文件与批量入队（全部异步非阻塞）

    func selectInput(_ url: URL, customOutputParent: URL? = nil) {
        guard url.pathExtension.lowercased() == "pdf" else {
            alertMessage = "请选择 PDF 文件。"
            return
        }
        inputPDF = url
        outputParent = customOutputParent ?? url.deletingLastPathComponent()
        pageRangeMode = .full
        customPageRange = ""
        screen = .convert
        if !progress.isActive {
            progress = ConversionProgress()
        }
        runInspect()
    }

    func handleOpenURLs(_ urls: [URL]) {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else { return }
        if pdfs.count == 1 && batchQueue.isEmpty && !progress.isActive {
            selectInput(pdfs[0])
        } else {
            enqueuePDFs(pdfs)
        }
    }

    func enqueuePDFs(_ urls: [URL]) {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else {
            alertMessage = "请选择 PDF 文件。"
            return
        }
        if pdfs.count == 1 && batchQueue.isEmpty && !progress.isActive {
            selectInput(pdfs[0])
            return
        }
        let existingPaths = Set(batchQueue.map(\.id))
        var added = false
        for url in pdfs where !existingPaths.contains(url.path) {
            let parent = outputParent ?? url.deletingLastPathComponent()
            let stem = url.deletingPathExtension().lastPathComponent
            let out = parent.appendingPathComponent("\(stem)-Markdown", isDirectory: true)
            batchQueue.append(QueuedBook(inputURL: url, outputURL: out))
            added = true
        }
        if added && inputPDF == nil, let first = batchQueue.first {
            selectInput(first.inputURL, customOutputParent: first.outputURL.deletingLastPathComponent())
        }
        screen = .convert
    }

    func removeFromQueue(id: String) {
        guard activeBatchID != id else { return }
        batchQueue.removeAll { $0.id == id }
    }

    func clearQueue() {
        guard !progress.isActive else { return }
        batchQueue.removeAll()
        activeBatchID = nil
    }

    func startBatchQueue() {
        guard !progress.isActive, hasPendingBatchItems else { return }
        stopBatchAfterCurrent = false
        startNextBatchItem()
    }

    private func startNextBatchItem() {
        guard !stopBatchAfterCurrent,
              let index = batchQueue.firstIndex(where: { $0.status == .pending })
        else {
            activeBatchID = nil
            return
        }
        let item = batchQueue[index]
        batchQueue[index].status = .running
        activeBatchID = item.id
        inputPDF = item.inputURL
        outputParent = item.outputURL.deletingLastPathComponent()
        pageRangeMode = .full
        customPageRange = ""

        var options = Preferences.conversionOptions(pageRange: nil)
        options.overwrite = false
        options.fresh = false
        recents.record(
            title: item.title,
            inputPath: item.inputURL.path,
            outputPath: item.outputURL.path,
            pageCount: 0,
            isCompleted: false
        )
        run(.convert(input: item.inputURL, output: item.outputURL, options: options))
    }

    func choosePDF() {
        let panel = NSOpenPanel()
        panel.title = "选择扫描版 PDF（可多选加入批量队列）"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor in self?.handleOpenURLs(panel.urls) }
        }
    }

    func chooseOutputParent() {
        let panel = NSOpenPanel()
        panel.title = "选择输出位置"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.outputParent = url
                self?.runInspect()
            }
        }
    }

    func chooseOutputToWorkbench() {
        let panel = NSOpenPanel()
        panel.title = "选择 ScribeFlow 生成的输出文件夹"
        panel.prompt = "打开工作台"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.openWorkbench(for: url) }
        }
    }

    func openRecent(_ book: RecentBook) {
        guard !progress.isActive else { return }
        let outURL = URL(fileURLWithPath: book.outputPath, isDirectory: true)
        let inURL = URL(fileURLWithPath: book.inputPath)
        if FileManager.default.fileExists(atPath: outURL.appendingPathComponent(".scribeflow/blocks.jsonl").path) {
            if FileManager.default.fileExists(atPath: inURL.path) {
                inputPDF = inURL
                outputParent = outURL.deletingLastPathComponent()
            }
            openWorkbench(for: outURL)
        } else if FileManager.default.fileExists(atPath: inURL.path) {
            selectInput(inURL, customOutputParent: outURL.deletingLastPathComponent())
        } else {
            alertMessage = "找不到原 PDF 或输出目录，可能已被移动或删除。"
            recents.remove(outputPath: book.outputPath)
        }
    }

    // MARK: 前置探测（inspect）

    func runInspect() {
        inspectTask?.cancel()
        inspectError = nil
        guard let input = inputPDF else {
            inspectResult = nil
            return
        }
        let output = proposedOutput
        isInspecting = true
        inspectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let runtime = try BackendRuntime.locate()
                let result = try await BackendQuery.runJSON(
                    .inspect(input: input, output: output),
                    runtime: runtime,
                    as: InspectResult.self
                )
                guard !Task.isCancelled else { return }
                self.inspectResult = result
                self.isInspecting = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.inspectResult = nil
                self.inspectError = error.localizedDescription
                self.isInspecting = false
            }
        }
    }

    func restoreResumeOCRSettingsAndContinue() {
        guard let resume = inspectResult?.resume else { return }
        Preferences.applyOCRSettings(from: resume)
        startConversion()
    }

    // MARK: 章节与清洗预览工作台（preview）

    func openWorkbench(for outputURL: URL, savedNotice: String? = nil) {
        workbenchOutput = outputURL
        lastOutput = outputURL
        workbenchHeadingOverrides = [:]
        workbenchSavedBanner = savedNotice
        screen = .workbench
        loadInitialPreview(for: outputURL)
    }

    func dismissWorkbenchSavedBanner() {
        workbenchSavedBanner = nil
    }

    /// 通过 `--use-saved` 一次查询加载已保存配置与完整预览，省去二次冷启动开销。
    private func loadInitialPreview(for outputURL: URL) {
        previewTask?.cancel()
        isLoadingPreview = true
        previewError = nil
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let runtime = try BackendRuntime.locate()
                let initial = try await BackendQuery.runJSON(
                    .preview(output: outputURL, useSaved: true),
                    runtime: runtime,
                    as: PreviewResult.self
                )
                guard !Task.isCancelled else { return }
                let saved = initial.savedCleaning
                self.workbenchChapterLevel = saved.chapterLevelRequested ?? 0
                self.workbenchCrossPageMerge = saved.crossPageMerge
                self.workbenchHeadingNormalize = saved.headingNormalize
                self.workbenchHeadingOverrides = saved.headingOverrides
                self.preview = initial
                self.isLoadingPreview = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.previewError = error.localizedDescription
                self.isLoadingPreview = false
            }
        }
    }

    func updateWorkbenchChapterLevel(_ level: Int) {
        workbenchChapterLevel = level
        workbenchSavedBanner = nil
        schedulePreviewRefresh()
    }

    func updateWorkbenchCrossPageMerge(_ enabled: Bool) {
        workbenchCrossPageMerge = enabled
        workbenchSavedBanner = nil
        schedulePreviewRefresh()
    }

    func updateWorkbenchHeadingNormalize(_ enabled: Bool) {
        workbenchHeadingNormalize = enabled
        workbenchSavedBanner = nil
        schedulePreviewRefresh()
    }

    func setHeadingOverride(blockID: String, level: Int, originalLevel: Int) {
        if level == originalLevel {
            workbenchHeadingOverrides.removeValue(forKey: blockID)
        } else {
            workbenchHeadingOverrides[blockID] = level
        }
        workbenchSavedBanner = nil
        schedulePreviewRefresh()
    }

    func resetHeadingOverrides() {
        guard !workbenchHeadingOverrides.isEmpty else { return }
        workbenchHeadingOverrides.removeAll()
        workbenchSavedBanner = nil
        schedulePreviewRefresh()
    }

    private func schedulePreviewRefresh() {
        guard let output = workbenchOutput else { return }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            await self?.performPreviewRefresh(output: output)
        }
    }

    private func performPreviewRefresh(output: URL) async {
        isLoadingPreview = true
        previewError = nil
        do {
            let runtime = try BackendRuntime.locate()
            let overridesURL = try writeTempOverridesIfNeeded(workbenchHeadingOverrides)
            defer { if let overridesURL { try? FileManager.default.removeItem(at: overridesURL) } }
            let level = (1...6).contains(workbenchChapterLevel) ? workbenchChapterLevel : nil
            let result = try await BackendQuery.runJSON(
                .preview(
                    output: output,
                    chapterLevel: level,
                    crossPageMerge: workbenchCrossPageMerge,
                    headingNormalize: workbenchHeadingNormalize,
                    overridesFile: overridesURL,
                    useSaved: false
                ),
                runtime: runtime,
                as: PreviewResult.self
            )
            guard !Task.isCancelled else { return }
            preview = result
            isLoadingPreview = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            previewError = error.localizedDescription
            isLoadingPreview = false
        }
    }

    // MARK: 运行转换与重新生成

    func startConversion(overwrite: Bool = false, fresh: Bool = false, forceFullRange: Bool = false) {
        guard let input = inputPDF, let output = proposedOutput else { return }
        if forceFullRange {
            pageRangeMode = .full
            customPageRange = ""
        }
        var options = Preferences.conversionOptions(
            chapterLevel: nil,
            pageRange: forceFullRange ? nil : effectivePageRange
        )
        options.overwrite = overwrite
        options.fresh = fresh
        recents.record(
            title: input.deletingPathExtension().lastPathComponent,
            inputPath: input.path,
            outputPath: output.path,
            pageCount: inspectResult?.pageCount ?? 0,
            isCompleted: false
        )
        run(.convert(input: input, output: output, options: options))
    }

    func retry(_ change: (inout ConversionOptions) -> Void = { _ in }) {
        switch lastCommand {
        case let .convert(input, output, options)?:
            var updated = options
            change(&updated)
            run(.convert(input: input, output: output, options: updated))
        case let .reprocess(output, options)?:
            var updated = options
            change(&updated)
            run(.reprocess(output: output, options: updated))
        default:
            return
        }
    }

    func applyWorkbenchChanges() {
        guard let target = workbenchOutput else { return }
        do {
            let overridesURL = try writeTempOverridesIfNeeded(workbenchHeadingOverrides)
            cleanupTempOverrides()
            tempOverridesURL = overridesURL
            let level = (1...6).contains(workbenchChapterLevel) ? workbenchChapterLevel : nil
            let options = Preferences.conversionOptions(
                chapterLevel: level,
                crossPageMerge: workbenchCrossPageMerge,
                headingNormalize: workbenchHeadingNormalize,
                overridesFile: overridesURL
            )
            run(.reprocess(output: target, options: options))
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func cancel() {
        stopBatchAfterCurrent = true
        guard let process, process.isRunning else { return }
        progress.beginCancelling()
        process.cancel()
    }

    func stopBeforeQuit(_ done: @escaping () -> Void) -> Bool {
        stopBatchAfterCurrent = true
        guard let process, process.isRunning else { return false }
        onBackendExit = done
        if progress.phase != .cancelling { cancel() }
        return true
    }

    // MARK: 内部执行与防休眠

    private func beginSleepPrevention() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
            reason: "ScribeFlow 正在转换 PDF"
        )
    }

    private func endSleepPrevention() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    private func run(_ command: BackendCommand) {
        guard !progress.isActive else { return }
        logStore.clear()
        lastCommand = command
        openWhenDone = UserDefaults.standard.bool(forKey: Preferences.openWhenDone)
        currentStepStartedAt = Date()
        progress.begin(message: "正在启动…")
        beginSleepPrevention()
        do {
            let process = BackendProcess(runtime: try BackendRuntime.locate(), command: command)
            let stream = try process.start()
            self.process = process
            Task { [weak self] in
                for await output in stream {
                    self?.handle(output)
                }
            }
        } catch {
            endSleepPrevention()
            currentStepStartedAt = nil
            progress.apply(.failed(Failure(code: "internal", message: error.localizedDescription, resumable: false, log: nil)))
        }
    }

    private func handle(_ output: BackendOutput) {
        let isReprocess: Bool
        if case .reprocess? = lastCommand { isReprocess = true } else { isReprocess = false }

        switch output {
        case let .event(event):
            switch event {
            case .stage:
                currentStepStartedAt = Date()
            case let .segment(seg) where seg.state == .running:
                currentStepStartedAt = Date()
            default:
                break
            }
            progress.apply(event)

            if case let .completed(result) = event {
                let url = URL(fileURLWithPath: result.output, isDirectory: true)
                lastOutput = url
                let title = inputPDF?.deletingPathExtension().lastPathComponent
                    ?? url.lastPathComponent.replacingOccurrences(of: "-Markdown", with: "")
                let fullPageCount = isReprocess
                    ? (preview?.pageCount ?? progress.pageCount)
                    : (inspectResult?.pageCount ?? progress.pageCount)
                recents.record(
                    title: title,
                    inputPath: inputPDF?.path ?? preview?.sourcePath ?? "",
                    outputPath: url.path,
                    pageCount: fullPageCount,
                    chapters: result.chapters,
                    isCompleted: true
                )

                if let batchID = activeBatchID,
                   let idx = batchQueue.firstIndex(where: { $0.id == batchID }) {
                    batchQueue[idx].status = .completed(chapters: result.chapters, output: url)
                } else {
                    if !isReprocess && openWhenDone {
                        NSWorkspace.shared.open(url)
                    }
                    let notice = isReprocess
                        ? "已更新 \(result.chapters) 个章节 Markdown 与目录索引（TOC.md）。"
                        : nil
                    openWorkbench(for: url, savedNotice: notice)
                }

                if !NSApp.isActive && !hasPendingBatchItems {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            } else if case let .failed(failure) = event {
                if let batchID = activeBatchID,
                   let idx = batchQueue.firstIndex(where: { $0.id == batchID }) {
                    batchQueue[idx].status = failure.errorCode == .cancelled ? .pending : .failed(failure.message)
                }
                if failure.errorCode != .cancelled && !NSApp.isActive {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }

        case let .log(line):
            logStore.append(line)

        case let .exited(status):
            logStore.flushNow()
            progress.processExited(status: status)
            process = nil
            currentStepStartedAt = nil
            endSleepPrevention()
            cleanupTempOverrides()

            if let batchID = activeBatchID {
                if let idx = batchQueue.firstIndex(where: { $0.id == batchID }),
                   batchQueue[idx].status == .running {
                    batchQueue[idx].status = .failed("后端异常退出（代码 \(status)）")
                }
                if !stopBatchAfterCurrent && hasPendingBatchItems {
                    startNextBatchItem()
                    return
                }
                activeBatchID = nil
                if !NSApp.isActive {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }

            if inputPDF != nil { runInspect() }
            onBackendExit?()
            onBackendExit = nil
        }
    }

    private func writeTempOverridesIfNeeded(_ overrides: [String: Int]) throws -> URL? {
        guard !overrides.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribeflow-overrides-\(UUID().uuidString).json")
        let data = try JSONEncoder().encode(overrides)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func cleanupTempOverrides() {
        if let url = tempOverridesURL {
            try? FileManager.default.removeItem(at: url)
            tempOverridesURL = nil
        }
    }

    // MARK: 打开文件

    func open(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
