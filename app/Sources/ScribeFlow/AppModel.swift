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

/// 主界面状态协调器。日志流已拆分到独立的 `LogStore`，高频日志不再触发表单与工作台重绘。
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

    // MARK: 运行进度
    private(set) var progress = ConversionProgress()
    private(set) var lastOutput: URL?
    var alertMessage: String?

    // MARK: 章节与清洗预览工作台
    private(set) var workbenchOutput: URL?
    private(set) var preview: PreviewResult?
    private(set) var isLoadingPreview = false
    private(set) var previewError: String?
    var workbenchChapterLevel = 0  // 0 表示自动
    var workbenchCrossPageMerge = true
    var workbenchHeadingOverrides: [String: Int] = [:]
    var workbenchUseCachedAI = false
    private(set) var workbenchDirty = false

    // MARK: 弹窗与 AI 状态
    var showLogSheet = false
    var showAIConfigSheet = false
    var pendingAITriggerAfterConfig = false
    private(set) var cachedAPIKey = ""
    private(set) var isTestingAI = false
    private(set) var aiTestResult: AITestResult?

    @ObservationIgnored private var process: BackendProcess?
    @ObservationIgnored private var lastCommand: BackendCommand?
    @ObservationIgnored private var openWhenDone = false
    @ObservationIgnored private var onBackendExit: (() -> Void)?
    @ObservationIgnored private var inspectTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var tempOverridesURL: URL?

    init() {
        cachedAPIKey = KeychainStore.loadAPIKey()
    }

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

    var isAIConfigured: Bool {
        Preferences.currentAIOptions(apiKey: cachedAPIKey) != nil
    }

    var aiSummaryBadge: String {
        let model = (UserDefaults.standard.string(forKey: Preferences.aiModel) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAIConfigured, !model.isEmpty else { return "未配置" }
        return model
    }

    // MARK: 选择文件（全部异步非阻塞）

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

    func choosePDF() {
        let panel = NSOpenPanel()
        panel.title = "选择扫描版 PDF"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.selectInput(url) }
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
            } catch {
                guard !Task.isCancelled else { return }
                self.inspectResult = nil
                self.inspectError = error.localizedDescription
                self.isInspecting = false
            }
        }
    }

    // MARK: 章节与清洗预览工作台（preview）

    func openWorkbench(for outputURL: URL) {
        workbenchOutput = outputURL
        lastOutput = outputURL
        workbenchHeadingOverrides = [:]
        workbenchDirty = false
        screen = .workbench
        loadInitialPreview(for: outputURL)
    }

    private func loadInitialPreview(for outputURL: URL) {
        previewTask?.cancel()
        isLoadingPreview = true
        previewError = nil
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let runtime = try BackendRuntime.locate()
                let initial = try await BackendQuery.runJSON(
                    .preview(
                        output: outputURL,
                        chapterLevel: nil,
                        crossPageMerge: true,
                        overridesFile: nil,
                        useCachedAI: false,
                        aiModel: nil
                    ),
                    runtime: runtime,
                    as: PreviewResult.self
                )
                guard !Task.isCancelled else { return }
                let saved = initial.savedCleaning
                self.workbenchChapterLevel = saved.chapterLevelRequested ?? 0
                self.workbenchCrossPageMerge = saved.crossPageMerge
                self.workbenchHeadingOverrides = saved.headingOverrides
                self.workbenchUseCachedAI = saved.aiModel != nil && initial.hasAICache

                // 如果已保存的清洗配置与默认不同，按已保存配置再同步一次预览
                let needsSync = self.workbenchChapterLevel != 0
                    || !self.workbenchCrossPageMerge
                    || !self.workbenchHeadingOverrides.isEmpty
                    || self.workbenchUseCachedAI
                if needsSync {
                    self.preview = initial
                    await self.performPreviewRefresh(output: outputURL, markDirty: false)
                } else {
                    self.preview = initial
                    self.isLoadingPreview = false
                    self.workbenchDirty = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.previewError = error.localizedDescription
                self.isLoadingPreview = false
            }
        }
    }

    func updateWorkbenchChapterLevel(_ level: Int) {
        workbenchChapterLevel = level
        schedulePreviewRefresh()
    }

    func updateWorkbenchCrossPageMerge(_ enabled: Bool) {
        workbenchCrossPageMerge = enabled
        schedulePreviewRefresh()
    }

    func setHeadingOverride(blockID: String, level: Int, originalLevel: Int) {
        if level == originalLevel {
            workbenchHeadingOverrides.removeValue(forKey: blockID)
        } else {
            workbenchHeadingOverrides[blockID] = level
        }
        schedulePreviewRefresh()
    }

    func resetHeadingOverrides() {
        guard !workbenchHeadingOverrides.isEmpty else { return }
        workbenchHeadingOverrides.removeAll()
        schedulePreviewRefresh()
    }

    private func schedulePreviewRefresh() {
        guard let output = workbenchOutput else { return }
        workbenchDirty = true
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            await self?.performPreviewRefresh(output: output, markDirty: true)
        }
    }

    private func performPreviewRefresh(output: URL, markDirty: Bool) async {
        isLoadingPreview = true
        previewError = nil
        do {
            let runtime = try BackendRuntime.locate()
            let overridesURL = try writeTempOverridesIfNeeded(workbenchHeadingOverrides)
            defer { if let overridesURL { try? FileManager.default.removeItem(at: overridesURL) } }
            let level = (1...6).contains(workbenchChapterLevel) ? workbenchChapterLevel : nil
            let aiModel = UserDefaults.standard.string(forKey: Preferences.aiModel)
            let result = try await BackendQuery.runJSON(
                .preview(
                    output: output,
                    chapterLevel: level,
                    crossPageMerge: workbenchCrossPageMerge,
                    overridesFile: overridesURL,
                    useCachedAI: workbenchUseCachedAI,
                    aiModel: aiModel
                ),
                runtime: runtime,
                as: PreviewResult.self
            )
            guard !Task.isCancelled else { return }
            preview = result
            isLoadingPreview = false
            if !markDirty { workbenchDirty = false }
        } catch {
            guard !Task.isCancelled else { return }
            previewError = error.localizedDescription
            isLoadingPreview = false
        }
    }

    // MARK: 运行转换与重新生成

    func startConversion(overwrite: Bool = false, fresh: Bool = false) {
        guard let input = inputPDF, let output = proposedOutput else { return }
        do {
            var options = try Preferences.conversionOptions(
                includeAI: false,
                apiKey: cachedAPIKey,
                chapterLevel: nil,
                pageRange: effectivePageRange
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
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func retry(_ change: (inout ConversionOptions) -> Void = { _ in }) {
        guard case let .convert(input, output, options)? = lastCommand else { return }
        var updated = options
        change(&updated)
        run(.convert(input: input, output: output, options: updated))
    }

    func applyWorkbenchChanges(withAI: Bool = false) {
        guard let target = workbenchOutput else { return }
        if withAI && !isAIConfigured {
            pendingAITriggerAfterConfig = true
            showAIConfigSheet = true
            return
        }
        do {
            let overridesURL = try writeTempOverridesIfNeeded(workbenchHeadingOverrides)
            cleanupTempOverrides()
            tempOverridesURL = overridesURL
            let level = (1...6).contains(workbenchChapterLevel) ? workbenchChapterLevel : nil
            let options = try Preferences.conversionOptions(
                includeAI: withAI,
                apiKey: cachedAPIKey,
                chapterLevel: level,
                crossPageMerge: workbenchCrossPageMerge,
                overridesFile: overridesURL
            )
            run(.reprocess(output: target, options: options))
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func cancel() {
        guard let process, process.isRunning else { return }
        progress.beginCancelling()
        process.cancel()
    }

    func stopBeforeQuit(_ done: @escaping () -> Void) -> Bool {
        guard let process, process.isRunning else { return false }
        onBackendExit = done
        if progress.phase != .cancelling { cancel() }
        return true
    }

    // MARK: AI 配置与连通性测试

    func saveAPIKey(_ value: String) -> String? {
        do {
            try KeychainStore.saveAPIKey(value)
            cachedAPIKey = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func testAIConnection(model: String, baseURL: String, apiKey: String) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = AIProviderPreset.match(baseURL: trimmedURL)
        let effectiveKey = trimmedKey.isEmpty && !preset.requiresAPIKey ? "ollama" : trimmedKey

        isTestingAI = true
        aiTestResult = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let runtime = try BackendRuntime.locate()
                let result = try await BackendQuery.runJSON(
                    .testAI(AIOptions(model: trimmedModel, baseURL: trimmedURL, apiKey: effectiveKey)),
                    runtime: runtime,
                    as: AITestResult.self,
                    allowNonZeroExit: true
                )
                self.aiTestResult = result
                self.isTestingAI = false
            } catch {
                self.aiTestResult = AITestResult(
                    ok: false, model: trimmedModel, baseURL: trimmedURL,
                    latencyMs: nil, jsonModeSupported: nil, error: error.localizedDescription
                )
                self.isTestingAI = false
            }
        }
    }

    func clearAITestResult() {
        aiTestResult = nil
    }

    // MARK: 内部执行

    private func run(_ command: BackendCommand) {
        guard !progress.isActive else { return }
        logStore.clear()
        lastCommand = command
        openWhenDone = UserDefaults.standard.bool(forKey: Preferences.openWhenDone)
        progress.begin(message: "正在启动…")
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
            progress.apply(.failed(Failure(code: "internal", message: error.localizedDescription, resumable: false, log: nil)))
        }
    }

    private func handle(_ output: BackendOutput) {
        switch output {
        case let .event(event):
            progress.apply(event)
            if case let .completed(result) = event {
                let url = URL(fileURLWithPath: result.output, isDirectory: true)
                lastOutput = url
                let title = inputPDF?.deletingPathExtension().lastPathComponent
                    ?? url.lastPathComponent.replacingOccurrences(of: "-Markdown", with: "")
                recents.record(
                    title: title,
                    inputPath: inputPDF?.path ?? preview?.sourcePath ?? "",
                    outputPath: url.path,
                    pageCount: progress.pageCount > 0 ? progress.pageCount : (preview?.pageCount ?? 0),
                    chapters: result.chapters,
                    isCompleted: true
                )
                if openWhenDone { NSWorkspace.shared.open(url) }
                // 转换或重新生成完成后自动进入/刷新章节预览工作台
                openWorkbench(for: url)
            }
        case let .log(line):
            logStore.append(line)
        case let .exited(status):
            logStore.flushNow()
            progress.processExited(status: status)
            process = nil
            cleanupTempOverrides()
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
