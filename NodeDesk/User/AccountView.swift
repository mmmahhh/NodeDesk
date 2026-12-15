import SwiftUI

/// 我的账户：进度与等级、鸡腿账簿、星辰流水、关注与粉丝（只读）
struct AccountView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: AccountModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Picker("", selection: $model.tab) {
                    ForEach(AccountModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                content
            }
            .padding(20)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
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

    // MARK: - 头部

    @ViewBuilder private var header: some View {
        if let user = app.user {
            let p = app.myProfile
            HStack(spacing: 14) {
                RingAvatar(uid: user.member_id, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(user.member_name).font(.title3.bold())
                        if let rank = p?.rank { LevelBadge(level: rank) }
                    }
                    Text("UID \(String(user.member_id))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 0) {
                    StatItem(value: (p?.coin ?? 0).grouped, label: "鸡腿").frame(width: 80)
                    StatItem(value: (p?.stardust ?? 0).grouped, label: "星辰").frame(width: 80)
                    StatItem(value: (p?.follows ?? 0).grouped, label: "关注").frame(width: 70)
                    StatItem(value: (p?.fans ?? 0).grouped, label: "粉丝").frame(width: 70)
                }
            }
            .card()
        }
    }

    @ViewBuilder private var content: some View {
        if let error = model.error {
            VStack(spacing: 10) {
                Label("加载失败", systemImage: "exclamationmark.triangle").font(.headline)
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { model.load() }
            }
            .frame(maxWidth: .infinity)
            .card(padding: 24)
        }
        switch model.tab {
        case .progress: progress
        case .credit: ledger(model.credit, unit: "鸡腿", paging: true)
        case .stardust: ledger(model.stardust, unit: "星辰", paging: false)
        case .fans: fans
        }
    }

    private var loadingRow: some View {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
    }

    // MARK: - 进度与等级

    @ViewBuilder private var progress: some View {
        if let coin = app.myProfile?.coin {
            let level = LevelProgress(coin: coin, extended: app.prefs.extendedLevel)
            let color = LevelBadge.color(level.level)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Lv\(level.level)")
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [color, color.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前等级").font(.caption).foregroundStyle(.secondary)
                        Text(level.remaining(coin: coin).map { "距 Lv\(level.level + 1) 还差 \($0.grouped) 鸡腿" } ?? "已到最高等级")
                            .font(.callout)
                    }
                    Spacer()
                    Text(level.nextThreshold.map { "\(coin.grouped) / \($0.grouped)" } ?? coin.grouped)
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                LevelBar(fraction: level.fraction, color: color, height: 10)
                ladder(current: level.level)
            }
            .card(padding: 18)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("今日").font(.headline)
            if let p = model.progress {
                HStack(spacing: 12) {
                    quota("发帖奖励", icon: "square.and.pencil", color: .blue, used: p.postBonus, max: p.maxPostBonus)
                    quota("评论奖励", icon: "text.bubble", color: .green, used: p.commentBonus, max: p.maxCommentBonus)
                    quota("免费投喂", icon: "fork.knife", color: .orange, used: p.freeLikeUsed, max: p.maxFreeLike)
                }
            } else if model.isLoading {
                loadingRow
            }
        }
        .card(padding: 18)
    }

    /// 7 级门槛（Lv0 ~ Lv6；续算时跟着当前级往后移），当前级高亮
    private func ladder(current: Int) -> some View {
        let cap = app.prefs.extendedLevel ? LevelProgress.extendedMaxLevel : LevelProgress.maxLevel
        let top = min(max(LevelProgress.maxLevel, current + 1), cap)
        return HStack(spacing: 4) {
            ForEach((top - LevelProgress.maxLevel)...top, id: \.self) { lv in
                let reached = lv <= current
                VStack(spacing: 3) {
                    Text("Lv\(lv)").font(.caption.weight(lv == current ? .bold : .regular))
                        .foregroundStyle(reached ? LevelBadge.color(lv) : Color.secondary)
                    Text(LevelProgress.threshold(lv).grouped).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(lv == current ? LevelBadge.color(lv).opacity(0.12) : .clear))
            }
        }
    }

    private func quota(_ title: String, icon: String, color: Color, used: Int?, max: Int?) -> some View {
        VStack(spacing: 8) {
            if let used, let max, max > 0 {
                Gauge(value: Double(min(used, max)), in: 0...Double(max)) {
                    Image(systemName: icon)
                } currentValueLabel: {
                    Text("\(used)").monospacedDigit()
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(color)
                Text("\(title) \(used)/\(max)").font(.caption).foregroundStyle(.secondary)
            } else {
                IconTile(systemName: icon, color: color, size: 40)
                Text("\(title) \(used.map(String.init) ?? "—")").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.06)))
    }

    // MARK: - 账簿

    private func ledger(_ entries: [LedgerEntry], unit: String, paging: Bool) -> some View {
        VStack(spacing: 0) {
            if !entries.isEmpty {
                let income = entries.filter { $0.delta > 0 }.reduce(0) { $0 + $1.delta }
                let spent = entries.filter { $0.delta < 0 }.reduce(0) { $0 + $1.delta }
                HStack(spacing: 16) {
                    Text(paging ? "本页" : "最近").foregroundStyle(.secondary)
                    Label("+\(income.grouped)", systemImage: "arrow.down.left").foregroundStyle(.green)
                    Label("\(spent.grouped)", systemImage: "arrow.up.right").foregroundStyle(.red)
                    Spacer()
                }
                .font(.callout.monospacedDigit())
                .padding(.horizontal, 10).padding(.vertical, 8)
                Divider()
            }
            LazyVStack(spacing: 0) {
                ForEach(entries) { e in
                    HStack(spacing: 10) {
                        IconTile(systemName: e.delta >= 0 ? "plus" : "minus", color: e.delta >= 0 ? .green : .red, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.reason.isEmpty ? "—" : e.reason).lineLimit(2)
                            if let t = e.createdAt { Text(TimeText.relative(t)).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(e.delta > 0 ? "+\(e.delta.grouped)" : e.delta.grouped)
                                .font(.body.weight(.semibold).monospacedDigit())
                                .foregroundStyle(e.delta > 0 ? Color.green : e.delta < 0 ? Color.red : Color.secondary)
                            if let b = e.balance {
                                Text("余额 \(b.grouped)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .hoverHighlight()
                }
            }
            .padding(.vertical, 4)
            if model.isLoading {
                loadingRow
            } else if entries.isEmpty, model.error == nil {
                Text("暂无\(unit)记录").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
            }
            if paging {
                Divider()
                HStack {
                    Button { model.setCreditPage(model.creditPage - 1) } label: { Label("上一页", systemImage: "chevron.left") }
                        .disabled(model.creditPage <= 1 || model.isLoading)
                    Spacer()
                    Text("第 \(model.creditPage) 页").foregroundStyle(.secondary)
                    Spacer()
                    Button { model.setCreditPage(model.creditPage + 1) } label: {
                        Label("下一页", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle())
                    }
                    .disabled(entries.isEmpty || model.isLoading || model.error != nil)
                }
                .buttonStyle(.borderless)
                .padding(10)
            }
        }
        .card(padding: 6)
    }

    // MARK: - 关注与粉丝

    private var fans: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $model.fanList) {
                ForEach(FanList.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                ForEach(model.fans) { m in
                    Button { app.openUser(m.uid) } label: {
                        HStack(spacing: 10) {
                            Avatar(uid: m.uid, size: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(m.name).fontWeight(.medium).lineLimit(1)
                                    if let rank = m.rank { LevelBadge(level: rank, compact: true) }
                                }
                                if let coin = m.coin { Text("🍗 \(coin.grouped)").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .card(padding: 10)
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 12)
                }
            }
            if model.isLoading {
                loadingRow
            } else if model.fans.isEmpty, model.error == nil {
                Text(model.fanList == .follow ? "还没有关注任何人" : "还没有粉丝")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24).card()
            }
        }
    }
}

/// 文字在前、图标在后（"下一页 >"）
struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}
