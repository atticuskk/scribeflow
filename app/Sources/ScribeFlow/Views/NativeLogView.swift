import AppKit
import SwiftUI

/// 原生 AppKit 只读等宽日志视图：替代 3000 行 SwiftUI LazyVStack，滚动与刷新保持流畅。
struct NativeLogTextView: NSViewRepresentable {
    let store: LogStore

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textColor = NSColor.labelColor
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        sync(context.coordinator, with: store)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        sync(context.coordinator, with: store)
    }

    private func sync(_ coordinator: Coordinator, with store: LogStore) {
        let currentRevision = store.revision
        guard currentRevision != coordinator.lastRevision, let textView = coordinator.textView else { return }
        coordinator.lastRevision = currentRevision

        let wasNearBottom = coordinator.isNearBottom()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]

        if coordinator.lastFullResetRevision != store.fullResetRevision {
            coordinator.lastFullResetRevision = store.fullResetRevision
            coordinator.syncedCursor = store.endCursor
            textView.string = store.snapshotText()
            if wasNearBottom {
                textView.scrollToEndOfDocument(nil)
            }
            return
        }

        let delta = store.lines(since: coordinator.syncedCursor)
        coordinator.syncedCursor = delta.nextCursor
        guard !delta.lines.isEmpty else { return }

        let prefix = textView.string.isEmpty ? "" : "\n"
        let appended = NSAttributedString(string: prefix + delta.lines.joined(separator: "\n"), attributes: attrs)
        textView.textStorage?.append(appended)
        if wasNearBottom {
            textView.scrollToEndOfDocument(nil)
        }
    }

    final class Coordinator {
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var lastRevision = -1
        var lastFullResetRevision = -1
        var syncedCursor = 0

        func isNearBottom() -> Bool {
            guard let scrollView, let docView = scrollView.documentView else { return true }
            let visibleMaxY = scrollView.contentView.bounds.maxY
            let contentHeight = docView.bounds.height
            return contentHeight - visibleMaxY < 60
        }
    }
}

/// 独立的日志弹窗，只订阅 `LogStore`，平时关闭时零渲染开销。
struct LogSheetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let store = model.logStore
        VStack(spacing: 0) {
            HStack {
                Label("运行日志（最近 \(store.lineCount) 行）", systemImage: "terminal")
                    .font(.headline)
                Spacer()
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.snapshotText(), forType: .string)
                }
                .disabled(store.isEmpty)
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            if store.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "text.alignleft", description: Text("开始转换后这里会实时记录 OCR 与清洗日志。"))
            } else {
                NativeLogTextView(store: store)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}
