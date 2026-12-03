import AppKit
import SwiftUI

@main
struct ScribeFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        Preferences.registerDefaults()
    }

    var body: some Scene {
        WindowGroup("ScribeFlow") {
            ContentView()
                .environment(appDelegate.model)
                .frame(minWidth: 840, minHeight: 620)
        }
        .defaultSize(width: 980, height: 740)
        .commands {
            CommandGroup(after: .newItem) {
                Button("打开 PDF…") { appDelegate.model.choosePDF() }
                    .keyboardShortcut("o")
                    .disabled(appDelegate.model.progress.isActive)
                Button("打开已有输出到章节工作台…") { appDelegate.model.chooseOutputToWorkbench() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(appDelegate.model.progress.isActive)
                Divider()
                Button("查看运行日志") { appDelegate.model.showLogSheet = true }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// 支持从 Finder 右键“打开方式 → ScribeFlow”或把 PDF 拖到 Dock 图标直接载入。
    func application(_ application: NSApplication, open urls: [URL]) {
        model.handleOpenURLs(urls)
    }

    /// 转换进行中直接退出会让后端和 MinerU 留在后台占用内存：先停止任务（进度会保存），等后端退出后再退出。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let waiting = model.stopBeforeQuit { sender.reply(toApplicationShouldTerminate: true) }
        return waiting ? .terminateLater : .terminateNow
    }
}
