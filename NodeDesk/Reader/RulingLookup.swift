import SwiftUI

/// 某个用户的管理记录（第三方全量索引）：页签、翻页、刷新；新请求先取消上一个，429 后冷却 5 秒
@MainActor
final class RulingLookupModel: ObservableObject, Identifiable {
    enum State: Equatable {
        case loading
        case loaded(RulingIndexClient.Page)
        case failed(String)
    }

    let uid: Int
    let name: String
    nonisolated var id: Int { uid }
    @Published private(set) var mode: RulingIndexClient.Mode = .exact
    @Published private(set) var page = 1
    @Published private(set) var state: State = .loading
    @Published private(set) var isCoolingDown = false
    /// 最近一次成功的结果：切页签时计数和索引信息不闪
    @Published private(set) var last: RulingIndexClient.Page?
    private let fetch: @MainActor (Int, RulingIndexClient.Mode, Int, Bool) async throws -> RulingIndexClient.Page
    /// 当前的加载任务（测试用来等过期请求处理完）
    private(set) var loadTask: Task<Void, Never>?
    private var cooldownTask: Task<Void, Never>?

    init(uid: Int, name: String,
         fetch: @escaping @MainActor (Int, RulingIndexClient.Mode, Int, Bool) async throws -> RulingIndexClient.Page) {
        self.uid = uid
        self.name = name
        self.fetch = fetch
    }

    convenience init(uid: Int, name: String, service: RulingIndexService) {
        self.init(uid: uid, name: name) { try await service.page(uid: $0, mode: $1, page: $2, force: $3) }
    }

    var totalPages: Int { last?.totalPages ?? 1 }
    var isLoading: Bool { state == .loading }

    func load(force: Bool = false) {
        guard !isCoolingDown else { return }
        loadTask?.cancel()
        state = .loading
        let (mode, page) = (mode, page)
        loadTask = Task {
            do {
                let result = try await fetch(uid, mode, page, force)
                guard !Task.isCancelled else { return }
                last = result
                // 刷新后总页数变少：回到最后一页重新取，不停在越界的空页
                if page > result.totalPages {
                    self.page = result.totalPages
                    load(force: force)
                    return
                }
                state = .loaded(result)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                state = .failed((error as? LocalizedError)?.errorDescription ?? "查询管理记录失败")
                if let f = error as? RulingIndexClient.Failure, f.isRateLimited {
                    startCooldown(seconds: f.retryAfter ?? RulingIndexService.cooldown)
                }
            }
        }
    }

    func select(_ mode: RulingIndexClient.Mode) {
        guard !isCoolingDown, mode != self.mode else { return }
        self.mode = mode
        page = 1
        load()
    }

    func go(to page: Int) {
        guard !isCoolingDown, (1...totalPages).contains(page), page != self.page else { return }
        self.page = page
        load()
    }

    /// 当前页签的总条数
    func count(in p: RulingIndexClient.Page) -> Int { mode == .exact ? p.exactCount : p.relatedCount }

    func cancel() {
        loadTask?.cancel()
        cooldownTask?.cancel()
    }

    private func startCooldown(seconds: TimeInterval) {
        isCoolingDown = true
        cooldownTask?.cancel()
        cooldownTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            isCoolingDown = false
        }
    }
}

struct RulingLookupSheet: View {
    let app: AppModel
    @ObservedObject var model: RulingLookupModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 560, height: 560)
        .onDisappear { model.cancel() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Avatar(uid: model.uid, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.name) 的管理记录").font(.title3.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("", selection: Binding(get: { model.mode }, set: { model.select($0) })) {
                    Text("该用户记录 (\(model.last.map { String($0.exactCount) } ?? "…"))").tag(RulingIndexClient.Mode.exact)
                    Text("相似/相关 (\(model.last.map { String($0.relatedCount) } ?? "…"))").tag(RulingIndexClient.Mode.related)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(model.isCoolingDown)
                Spacer()
                Button("刷新") { model.load(force: true) }
                    .disabled(model.isLoading || model.isCoolingDown)
                Button("主页") { onClose(); app.openUser(model.uid) }
                    .buttonStyle(.link)
            }
        }
        .padding(16)
    }

    private var subtitle: String {
        guard let p = model.last, let total = p.indexTotal else { return "UID \(model.uid) · 历史管理记录查询" }
        return p.indexComplete
            ? "UID \(model.uid) · 全量管理日志索引（共 \(total.formatted()) 条）"
            : "UID \(model.uid) · 已索引 \(total.formatted()) 条（\(p.coveragePct)%，历史同步中）"
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView("正在查询「\(model.name)」的管理记录…")
        case .failed(let message):
            ContentUnavailableView {
                Label(message, systemImage: "exclamationmark.triangle")
            } actions: {
                Button("重新加载") { model.load(force: true) }.disabled(model.isCoolingDown)
            }
        case .loaded(let p) where p.records.isEmpty:
            VStack(spacing: 12) {
                if model.count(in: p) > 0 {
                    Text("这一页没有记录").foregroundStyle(.secondary)   // 计数和数据对不上：不说「未发现」
                } else if model.mode == .exact {
                    Label(p.indexComplete ? "全量管理记录中未发现该用户的处罚记录" : "已索引的管理记录中未发现该用户",
                          systemImage: "checkmark")
                        .foregroundStyle(.green)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.green.opacity(0.12)))
                    if p.relatedCount > 0 {
                        Button("查看 \(p.relatedCount) 条相似/相关记录") { model.select(.related) }
                    }
                } else {
                    Text("暂无匹配的记录").foregroundStyle(.secondary)
                }
            }
        case .loaded(let p):
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(p.records) { RulingCard(app: app, record: $0, onNavigate: onClose) }
                }
                .padding(16)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.totalPages > 1 {
                    Button("上一页") { model.go(to: model.page - 1) }
                        .disabled(model.isLoading || model.isCoolingDown || model.page <= 1)
                    Text("第 \(model.page) / \(model.totalPages) 页").monospacedDigit()
                    Button("下一页") { model.go(to: model.page + 1) }
                        .disabled(model.isLoading || model.isCoolingDown || model.page >= model.totalPages)
                }
                Spacer()
                Button("站点管理记录") { onClose(); app.perform(.community(.ruling)) }
                    .buttonStyle(.link)
            }
            Text("查询会把该用户的 UID 和你的 IP 发给第三方 nsrule.bulo.top，数据由它提供。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }
}
