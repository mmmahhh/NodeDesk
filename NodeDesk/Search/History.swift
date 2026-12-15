import Foundation

/// 搜索历史：本机保存，最新在前，同一搜索词 + 范围只留一条
@MainActor
struct SearchHistory {
    struct Entry: Codable, Equatable, Hashable, Sendable {
        let query: String
        /// 版块 key；nil 表示全站
        let scope: String?
    }

    static let key = "searchHistory"
    static let limit = 20
    let defaults: UserDefaults

    var entries: [Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list
    }

    func record(_ query: String, scope: String?) {
        guard let q = SiteClient.normalizedQuery(query) else { return }
        let entry = Entry(query: q, scope: scope)
        save([entry] + entries.filter { $0 != entry })
    }

    func remove(_ entry: Entry) { save(entries.filter { $0 != entry }) }
    func clear() { defaults.removeObject(forKey: Self.key) }

    private func save(_ list: [Entry]) {
        defaults.set(try? JSONEncoder().encode(Array(list.prefix(Self.limit))), forKey: Self.key)
    }
}

/// 最近阅读：本机保存，同一帖子上移到最前
struct ReadingHistory {
    struct Entry: Codable, Equatable, Sendable, Identifiable {
        let postId: Int
        let title: String
        let categoryName: String
        let author: String
        let readAt: Date
        var id: Int { postId }
    }

    static let key = "readingHistory"
    static let limit = 50
    let defaults: UserDefaults

    var entries: [Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list
    }

    func record(_ entry: Entry) {
        save([entry] + entries.filter { $0.postId != entry.postId })
    }

    func clear() { defaults.removeObject(forKey: Self.key) }

    private func save(_ list: [Entry]) {
        defaults.set(try? JSONEncoder().encode(Array(list.prefix(Self.limit))), forKey: Self.key)
    }
}
