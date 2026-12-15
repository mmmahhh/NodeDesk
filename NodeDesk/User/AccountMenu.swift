import AppKit
import SwiftUI

/// 点侧栏账户卡片弹出的菜单：资料与等级、签到、账户功能、站点链接、退出
struct AccountMenu: View {
    @ObservedObject var app: AppModel
    let user: CurrentUser
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            CheckInCard(account: app.account, uid: user.member_id)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            Divider()
            VStack(spacing: 1) {
                row("个人空间", icon: "person.fill", color: .blue) { app.openUser(user.member_id) }
                row("今日进度与等级", icon: "chart.bar.fill", color: .orange) { app.openAccount(.progress) }
                row("鸡腿与星辰账簿", icon: "list.bullet.rectangle.fill", color: .brown) { app.openAccount(.credit) }
                row("关注与粉丝", icon: "person.2.fill", color: .pink) { app.openAccount(.fans) }
            }
            .padding(6)
            Divider()
            HStack(spacing: 0) {
                link("主页", icon: "safari", "https://www.nodeseek.com/space/\(user.member_id)")
                link("设置", icon: "gearshape", "https://www.nodeseek.com/setting")
                link("邀请", icon: "gift", "https://www.nodeseek.com/invite")
                link("邮箱", icon: "envelope", "https://seek.li/")
            }
            .padding(.vertical, 8)
            Divider()
            row("退出登录", icon: "rectangle.portrait.and.arrow.right", color: .red) { Task { await app.signOut() } }
                .disabled(app.isSigningOut)
                .padding(6)
        }
        .frame(width: 300)
    }

    // MARK: - 头部：头像、等级、进度、鸡腿 / 星辰

    private var header: some View {
        let p = app.myProfile
        let level = p?.coin.map { LevelProgress(coin: $0, extended: app.prefs.extendedLevel) }
        let color = LevelBadge.color(p?.rank ?? level?.level ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RingAvatar(uid: user.member_id, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(user.member_name).font(.headline).lineLimit(1)
                        if let rank = p?.rank { LevelBadge(level: rank) }
                    }
                    Text("UID \(String(user.member_id))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let level, let coin = p?.coin {
                VStack(alignment: .leading, spacing: 4) {
                    LevelBar(fraction: level.fraction, color: color)
                    Text(level.remaining(coin: coin).map { "距 Lv\(level.level + 1) 还差 \($0.grouped) 鸡腿" } ?? "已到最高等级")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let p {
                HStack(spacing: 0) {
                    StatItem(value: (p.coin ?? 0).grouped, label: "🍗 鸡腿")
                    Divider().frame(height: 28)
                    StatItem(value: (p.stardust ?? 0).grouped, label: "✦ 星辰")
                }
            }
        }
        .padding(14)
        .background(LinearGradient(colors: [color.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom))
    }

    // MARK: - 行

    private func row(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 10) {
                IconTile(systemName: icon, color: color)
                Text(title).foregroundStyle(color == .red ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                Spacer()
                if color != .red { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
    }

    /// 站点外链：一排小图标，点了用默认浏览器打开
    private func link(_ title: String, icon: String, _ address: String) -> some View {
        Button {
            dismiss()
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15)).frame(height: 18)
                Text(title).font(.caption2)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help(address)
    }
}

/// 签到卡片：今天签过就显示已签到；点了不关菜单，结果显示在卡片里
private struct CheckInCard: View {
    @ObservedObject var account: AccountModel
    let uid: Int

    var body: some View {
        let done = account.isCheckedInToday(uid: uid)
        HStack(spacing: 10) {
            IconTile(systemName: done ? "checkmark" : "calendar", color: done ? .green : .orange, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(done ? "今日已签到" : "每日签到").font(.system(size: 13, weight: .semibold))
                Text(account.checkInMessage ?? (done ? "明天再来" : "领取今天的鸡腿"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if !done {
                if account.isCheckingIn {
                    ProgressView().controlSize(.small)
                } else {
                    HStack(spacing: 6) {
                        Button("随机") { account.checkIn(random: true, uid: uid) }
                            .buttonStyle(.borderedProminent)
                            .help("随机获得鸡腿")
                        Button("+5") { account.checkIn(random: false, uid: uid) }
                            .help("固定获得 5 个鸡腿")
                    }
                    .controlSize(.small)
                }
            }
        }
        .card(padding: 10)
    }
}
