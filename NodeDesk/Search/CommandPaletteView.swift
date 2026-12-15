import SwiftUI

/// ⌘K 命令面板：搜索帖子 / 版块 / 用户 / 命令，带搜索历史和最近阅读
struct CommandPaletteView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var scope: String?
    /// 按条目 id 记选中：删除 / 清空历史后条目变了，选中的还在就留着，不在就回到第一条
    @State private var selectedID: String?
    @State private var isTooLong = false
    @FocusState private var focused: Bool

    private var input: Palette.Input {
        Palette.Input(query: query, scope: scope, history: app.searchHistory.entries, reading: app.readingHistory.entries,
                      loaded: feed.items, categories: app.categories, isLoggedIn: app.user != nil,
                      isReadingPost: app.detail == .post && app.reader.info != nil,
                      checkedInToday: app.user.map { app.account.isCheckedInToday(uid: $0.member_id) } ?? false,
                      scopeName: app.categoryName)
    }

    var body: some View {
        let sections = Palette.sections(input)
        let items = Palette.flat(sections)
        VStack(spacing: 0) {
            searchRow(items)
            scopeBar
            Divider()
            list(sections, items: items)
        }
        .frame(width: 660, height: 540)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selectedID = nil; isTooLong = false }
        .onChange(of: scope) { _, _ in selectedID = nil }
    }

    // MARK: 输入框和范围

    private func searchRow(_ items: [PaletteItem]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
            TextField("搜索帖子、拼音首字母（如 bwg）、用户、版块或命令…", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focused)
                .onSubmit {
                    let index = Palette.selectedIndex(selectedID, in: items)
                    if items.indices.contains(index) { run(items[index]) }
                }
                // 挂在输入框上：焦点在输入框时上下键先到这里，不会被文本框拿去移动光标
                .onKeyPress(.downArrow) { selectedID = Palette.moved(selectedID, by: 1, in: items); return .handled }
                .onKeyPress(.upArrow) { selectedID = Palette.moved(selectedID, by: -1, in: items); return .handled }
            if isTooLong {
                Text("最多 \(SiteClient.maxQueryLength) 字").font(.caption).foregroundStyle(.red)
            }
            Button { app.showPalette = false } label: {
                Text("ESC").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("关闭")
            .accessibilityLabel("关闭命令面板")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var scopeBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("搜索范围").font(.caption).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                chip("全站", isOn: scope == nil) { scope = nil }
                ForEach(app.categories) { c in chip(c.cn_text, isOn: scope == c.key) { scope = c.key } }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035))
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .foregroundStyle(isOn ? Color.accentColor : .primary)
                .background(RoundedRectangle(cornerRadius: 7).fill(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isOn ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: 列表

    private func list(_ sections: [PaletteSection], items: [PaletteItem]) -> some View {
        let selectedIndex = Palette.selectedIndex(selectedID, in: items)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        if section.kind == .commands, query.trimmingCharacters(in: .whitespaces).isEmpty { quickJump }
                        sectionHeader(section)
                        ForEach(section.items) { item in
                            let isSelected = items.indices.contains(selectedIndex) && items[selectedIndex].id == item.id
                            Button { run(item) } label: { row(item, isSelected: isSelected) }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .overlay(alignment: .trailing) { deleteButton(item) }
                                .id(item.id)
                                // 不跟随鼠标悬停改选中：面板弹出时鼠标正好停在某行上，回车会执行那一行而不是搜索
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            // 选中重置（nil）时回到第一条，免得回车执行看不见的条目
            .onChange(of: selectedID) { _, id in
                if let target = id ?? items.first?.id { proxy.scrollTo(target) }
            }
        }
    }

    private func sectionHeader(_ section: PaletteSection) -> some View {
        HStack {
            Text(section.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
            switch section.kind {
            case .history: Button("清空") { app.clearSearchHistory() }.buttonStyle(.link).font(.caption)
            case .reading: Button("清空") { app.clearReadingHistory() }.buttonStyle(.link).font(.caption)
            default: EmptyView()
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var quickJump: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快速跳转").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(Palette.channels(input), id: \.key) { c in
                    chip(c.title, isOn: false) { run(PaletteItem(id: "jump", title: c.title, icon: .symbol(""), action: .channel(c.key))) }
                }
                chip("社区广场", isOn: false) { run(PaletteItem(id: "jump", title: "", icon: .symbol(""), action: .community(.ruling))) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
    }

    private func row(_ item: PaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                switch item.icon {
                case .symbol(let name): Image(systemName: name)
                case .history: Image(systemName: "magnifyingglass")
                case .reading: Image(systemName: "clock.arrow.circlepath")
                }
            }
            .frame(width: 18)
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            Text(item.title).lineLimit(1).foregroundStyle(isSelected ? Color.accentColor : .primary)
            Spacer(minLength: 12)
            Text(item.hint).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if item.historyEntry != nil { Color.clear.frame(width: 18, height: 1) }   // 给删除按钮留位置
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.12) : .clear))
        .contentShape(Rectangle())
    }

    /// 搜索历史的删除按钮：放在行按钮外面（叠加），不嵌套在行按钮里
    @ViewBuilder
    private func deleteButton(_ item: PaletteItem) -> some View {
        if let entry = item.historyEntry {
            Button { app.removeSearchHistory(entry) } label: { Image(systemName: "xmark").font(.caption) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .padding(.trailing, 10)
                .help("删除这条搜索历史")
                .accessibilityLabel("删除搜索历史「\(entry.query)」")
        }
    }

    // MARK: 执行

    private func run(_ item: PaletteItem) {
        if case .search(let q, _) = item.action, SiteClient.normalizedQuery(q) == nil {
            isTooLong = true
            return
        }
        if item.action == .compose {
            app.showPalette = false
            openWindow(id: "compose")
            return
        }
        // 面板收起后（sheet 的 onDismiss）再执行：登录、验证等弹窗要等这个 sheet 收起才能弹出
        app.closePalette(then: item.action)
    }
}

/// 自动换行的横排布局（范围条、快速跳转）
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.last.map { $0.x + $0.size.width } ?? 0 }.max() ?? 0
        let height = rows.last.flatMap { $0.map { $0.y + $0.size.height }.max() } ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var index = 0
        for row in arrange(width: bounds.width, subviews: subviews) {
            for cell in row {
                subviews[index].place(at: CGPoint(x: bounds.minX + cell.x, y: bounds.minY + cell.y), proposal: .unspecified)
                index += 1
            }
        }
    }

    private struct Cell { let x: CGFloat; let y: CGFloat; let size: CGSize }

    private func arrange(width: CGFloat, subviews: Subviews) -> [[Cell]] {
        var rows: [[Cell]] = [[]]
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append([])
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rows[rows.count - 1].append(Cell(x: x, y: y, size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return rows
    }
}
