import Foundation
import Observation

struct RecentBook: Codable, Equatable, Identifiable, Sendable {
    var id: String { outputPath }
    var title: String
    var inputPath: String
    var outputPath: String
    var pageCount: Int
    var chapters: Int?
    var isCompleted: Bool
    var updatedAt: Date
}

/// 保存最近处理过的书籍列表，便于厚书续跑或再次打开章节切分工作台，无需在 Finder 中翻找目录。
@MainActor
@Observable
final class RecentStore {
    private static let defaultsKey = "recentBooksV1"
    private static let limit = 15

    private(set) var items: [RecentBook] = []

    init() {
        load()
    }

    func record(
        title: String,
        inputPath: String,
        outputPath: String,
        pageCount: Int,
        chapters: Int? = nil,
        isCompleted: Bool
    ) {
        let entry = RecentBook(
            title: title,
            inputPath: inputPath,
            outputPath: outputPath,
            pageCount: pageCount,
            chapters: chapters,
            isCompleted: isCompleted,
            updatedAt: Date()
        )
        items.removeAll { $0.outputPath == outputPath }
        items.insert(entry, at: 0)
        if items.count > Self.limit {
            items = Array(items.prefix(Self.limit))
        }
        save()
    }

    func remove(outputPath: String) {
        items.removeAll { $0.outputPath == outputPath }
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([RecentBook].self, from: data)
        else { return }
        items = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
