import SwiftUI

/// 我的账户：进度与等级、鸡腿账簿、星辰流水、关注与粉丝（只读）
struct AccountView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: AccountModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.tab) {
                ForEach(AccountModel.Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("我的账户")
        .toolbar {
            ToolbarItemGroup {
                Button { app.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(model.isLoading)
                Button { app.closeDetail() } label: { Label("关闭", systemImage: "xmark") }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .progress: progress
        case .credit: ledger(model.credit, unit: "鸡腿", paging: true)
        case .stardust: ledger(model.stardust, unit: "星辰", paging: false)
        case .fans: fans
        }
    }

    @ViewBuilder private var overlay: some View {
        if let error = model.error {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: { Text(error) } actions: {
                Button("重试") { model.load() }
            }
            .background(.background)
        } else if model.isLoading {
            ProgressView()
        }
    }

    // MARK: - 进度与等级

    private var progress: some View {
        Form {
            Section("等级") {
                if let coin = app.myProfile?.coin {
                    let level = LevelProgress(coin: coin)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Lv\(level.level)").font(.system(size: 34, weight: .bold, design: .rounded))
                            Spacer()
                            Text("🍗 \(coin)").font(.title3).foregroundStyle(.secondary)
                        }
                        ProgressView(value: level.fraction)
                        if let next = level.nextThreshold, let remaining = level.remaining(coin: coin) {
                            Text("升到 Lv\(level.level + 1) 需要 \(next) 鸡腿，还差 \(remaining)")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("已到最高等级").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Text("还没读到鸡腿数").foregroundStyle(.secondary)
                }
            }
            Section("今日") {
                if let p = model.progress {
                    quotaRow("发帖奖励", used: p.postBonus, max: p.maxPostBonus)
                    quotaRow("评论奖励", used: p.commentBonus, max: p.maxCommentBonus)
                    quotaRow("免费投喂", used: p.freeLikeUsed, max: p.maxFreeLike)
                }
            }
        }
        .formStyle(.grouped)
        .overlay { overlay }
    }

    private func quotaRow(_ title: String, used: Int?, max: Int?) -> some View {
        LabeledContent(title) {
            if let used, let max {
                HStack(spacing: 8) {
                    ProgressView(value: Double(min(used, max)), total: Double(Swift.max(max, 1))).frame(width: 80)
                    Text("\(used) / \(max)").monospacedDigit()
                }
            } else {
                Text(used.map(String.init) ?? "—")
            }
        }
    }

    // MARK: - 账簿

    /// 提示层只盖列表；翻页和切换列表留在外面，出错时还能回上一页或换列表
    private func ledger(_ entries: [LedgerEntry], unit: String, paging: Bool) -> some View {
        VStack(spacing: 0) {
            List {
                ForEach(entries) { e in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.reason.isEmpty ? "—" : e.reason).lineLimit(2)
                            if let t = e.createdAt { Text(TimeText.relative(t)).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(e.delta > 0 ? "+\(e.delta)" : "\(e.delta)")
                                .fontWeight(.semibold).monospacedDigit()
                                .foregroundStyle(e.delta > 0 ? Color.green : e.delta < 0 ? Color.red : Color.secondary)
                            if let b = e.balance { Text("余额 \(b)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                    .padding(.vertical, 2)
                }
                if entries.isEmpty, !model.isLoading, model.error == nil {
                    Text("暂无\(unit)记录").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            .listStyle(.inset)
            .overlay { overlay }
            if paging {
                Divider()
                HStack {
                    Button("上一页") { model.setCreditPage(model.creditPage - 1) }
                        .disabled(model.creditPage <= 1 || model.isLoading)
                    Spacer()
                    Text("第 \(model.creditPage) 页").foregroundStyle(.secondary)
                    Spacer()
                    Button("下一页") { model.setCreditPage(model.creditPage + 1) }
                        .disabled(entries.isEmpty || model.isLoading || model.error != nil)
                }
                .padding(10)
            }
        }
    }

    // MARK: - 关注与粉丝

    private var fans: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.fanList) {
                ForEach(FanList.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 8)
            List {
                ForEach(model.fans) { m in
                    Button { app.openUser(m.uid) } label: {
                        HStack(spacing: 10) {
                            Avatar(uid: m.uid, size: 28)
                            Text(m.name)
                            if let rank = m.rank { Tag(text: "Lv\(rank)", color: .accentColor) }
                            Spacer()
                            if let coin = m.coin { Text("🍗 \(coin)").font(.caption).foregroundStyle(.secondary) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if model.fans.isEmpty, !model.isLoading, model.error == nil {
                    Text("暂无").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            .listStyle(.inset)
            .overlay { overlay }
        }
    }
}
