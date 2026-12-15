import AppKit
import SwiftUI

/// 设置：通用 / 过滤 / 阅读 / 图床 / 账号 / 快捷键
struct SettingsView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        TabView {
            GeneralSettings(app: app, prefs: app.prefs).tabItem { Label("通用", systemImage: "gearshape") }
            FilterSettings(feed: app.feed, prefs: app.prefs).tabItem { Label("过滤", systemImage: "line.3.horizontal.decrease.circle") }
            ReadingSettings(app: app, prefs: app.prefs).tabItem { Label("阅读", systemImage: "book") }
            ImageSettings(prefs: app.prefs).tabItem { Label("图床", systemImage: "photo") }
            AccountLinks().tabItem { Label("账号", systemImage: "person.crop.circle") }
            ShortcutList().tabItem { Label("快捷键", systemImage: "keyboard") }
        }
        .frame(width: 560, height: 500)
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

// MARK: - 通用

private struct GeneralSettings: View {
    @ObservedObject var app: AppModel
    @ObservedObject var prefs: Preferences

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $app.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("通知") {
                Toggle("App 在后台时，新回复、@我、私信弹系统通知", isOn: $app.notificationsEnabled)
                if app.notificationsDenied { Hint("系统设置里关闭了 NodeDesk 的通知") }
            }
            Section("每日自动签到") {
                Toggle("打开 NodeDesk 时自动每日签到（随机鸡腿）", isOn: $prefs.autoCheckIn)
                Hint("开启后会在你不操作时向站点发送签到请求：登录后、App 回到前台、电脑唤醒以及每 10 分钟检查一次，"
                     + "按北京时间每个账号每天只试一次（失败不重试）。App 没开或电脑睡眠时不会签到，打开后补签。")
            }
            Section {
                HStack {
                    Hint("恢复默认只重置字号、折叠、等级、导出、图床格式、藏推广和自动签到，不清屏蔽列表和历史。")
                    Spacer()
                    Button("恢复默认") { prefs.resetDisplay() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 过滤

private struct FilterSettings: View {
    @ObservedObject var feed: FeedModel
    @ObservedObject var prefs: Preferences
    @State private var keyword = ""
    @State private var field: FilterRule.Field = .title
    @State private var isRegex = false
    @State private var userName = ""
    @State private var ruleError: String?
    @State private var userError: String?

    var body: some View {
        Form {
            Section("列表") {
                Toggle("隐藏已出 / 已售 / 已满 / 已结的交易帖", isOn: $feed.hideSold)
                Toggle("只看未读（置顶帖保留，热门和搜索不受影响）", isOn: $feed.unreadOnly)
                Toggle("在「全部讨论」里隐藏「推广」版块", isOn: $prefs.hidePromotion)
            }
            Section("关键词屏蔽（\(prefs.rules.count) 条）") {
                HStack {
                    TextField("关键词", text: $keyword, prompt: Text("关键词或正则，如 AFF、发卡"))
                        .labelsHidden().onSubmit(addRule)
                    Picker("", selection: $field) {
                        ForEach(FilterRule.Field.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Toggle(".* 正则", isOn: $isRegex).toggleStyle(.button)
                    Button("添加", action: addRule)
                }
                if let ruleError { Text(ruleError).font(.caption).foregroundStyle(.red) }
                ForEach(prefs.rules) { rule in
                    HStack {
                        Text(rule.isRegex ? "/\(rule.text)/" : rule.text).font(rule.isRegex ? .body.monospaced() : .body)
                        Text(rule.field.title).font(.caption).foregroundStyle(.secondary)
                        if feed.contentFilter.slowRules.contains(rule) {
                            Text("太慢已停用").font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        Button { prefs.removeRule(rule) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("删除")
                    }
                }
                Hint("命中的帖子在列表里不显示（置顶帖也一样）。普通关键词不区分大小写。")
            }
            Section("屏蔽用户（\(prefs.blockedUsers.count) 人）") {
                HStack {
                    TextField("用户名", text: $userName, prompt: Text("要屏蔽的用户名"))
                        .labelsHidden().onSubmit(addUser)
                    Button("添加屏蔽", action: addUser)
                }
                if let userError { Text(userError).font(.caption).foregroundStyle(.red) }
                ForEach(prefs.blockedUsers, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Button { prefs.unblockUser(name) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("取消屏蔽")
                    }
                }
                Hint("只在本机生效：列表里不显示他们发的帖，帖子里他们的回复折叠起来（点开可看）。")
            }
        }
        .formStyle(.grouped)
    }

    private func addRule() {
        do {
            try prefs.addRule(keyword, field: field, isRegex: isRegex)
            keyword = ""
            ruleError = nil
        } catch {
            ruleError = error.localizedDescription
        }
    }

    private func addUser() {
        do {
            try prefs.blockUser(userName)
            userName = ""
            userError = nil
        } catch {
            userError = error.localizedDescription
        }
    }
}

// MARK: - 阅读

private struct ReadingSettings: View {
    @ObservedObject var app: AppModel
    @ObservedObject var prefs: Preferences

    var body: some View {
        Form {
            Section("帖子") {
                Picker("字号", selection: $prefs.textSize) {
                    ForEach(ReaderTextSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("自动折叠超长代码块（超过 \(ReaderHTML.longCodeLines) 行，点开展开）", isOn: $prefs.foldLongCode)
            }
            Section("等级") {
                Toggle("鸡腿超过 Lv6 后继续续算等级（Lv7+）", isOn: $prefs.extendedLevel)
                Hint("按官方公式 100 × Lv² 续算：Lv7 4,900、Lv8 6,400、Lv9 8,100…（站点官方最高 Lv6）")
            }
            Section("导出 Markdown") {
                Picker("默认范围", selection: $prefs.exportScope) {
                    ForEach(ExportScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Hint("打开帖子后按 ⌘S（或命令面板里「导出」），保存时还可以改范围。会自动去掉终端报告里的 ANSI 颜色码。")
            }
            Section("历史") {
                HStack {
                    Text("最近阅读（已记录 \(app.readingHistory.entries.count) 篇）")
                    Spacer()
                    Button("清空") { app.clearReadingHistory() }
                }
                HStack {
                    Text("搜索历史（\(app.searchHistory.entries.count) 条）")
                    Spacer()
                    Button("清空") { app.clearSearchHistory() }
                }
                Hint("都只存在本机，在命令面板（⌘K）里可以快速回看。")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 图床

private struct ImageSettings: View {
    @ObservedObject var prefs: Preferences
    @State private var key = ""
    @State private var hasKey = KeychainItem.nodeImageKey.read() != nil
    @State private var saved: String?

    var body: some View {
        Form {
            Section("NodeImage API Key") {
                SecureField("API Key", text: $key, prompt: Text(hasKey ? "已保存，输入新的 Key 可替换" : "粘贴 API Key"))
                HStack {
                    Button("保存") {
                        hasKey = KeychainItem.nodeImageKey.write(key) && !key.trimmingCharacters(in: .whitespaces).isEmpty
                        saved = hasKey ? "已保存到钥匙串" : "保存失败"
                        key = ""
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("清除") {
                        KeychainItem.nodeImageKey.delete()
                        hasKey = false
                        saved = "已清除"
                    }
                    .disabled(!hasKey)
                    Spacer()
                    Link("获取 API Key", destination: URL(string: "https://www.nodeimage.com/")!)
                }
                if let saved { Hint(saved) }
                Hint("在 nodeimage.com 用 NodeSeek 账号登录后可以拿到 Key。图片会上传到 NodeImage，Key 只存在本机钥匙串。")
            }
            Section("上传") {
                Picker("插入格式", selection: $prefs.imageFormat) {
                    ForEach(ImageInsertFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Hint("回复、发帖、私信框里直接 ⌘V 粘贴截图或复制的图片文件，会自动上传并插入链接；也可以拖进去或点图片按钮选。")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 账号

private struct AccountLinks: View {
    private static let sections: [(String, String)] = [
        ("个人信息", "#introduction"), ("安全与 IP", "#security"), ("双因素 2FA", "#2fa"),
        ("联系方式", "#contact"), ("官方屏蔽", "#block"), ("首页版块", "#homepage"),
    ]

    var body: some View {
        Form {
            Section("NodeSeek 账号与官方设置") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("账号资料、密码、2FA 与官方屏蔽")
                        Hint("在浏览器里打开站点的设置页")
                    }
                    Spacer()
                    Link("打开设置", destination: URL(string: "https://www.nodeseek.com/setting")!)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                    ForEach(Self.sections, id: \.1) { title, hash in
                        Link(title, destination: URL(string: "https://www.nodeseek.com/setting\(hash)")!)
                    }
                }
            }
            Section("官方邮箱") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NodeSeek Mail · seek.li")
                        Hint("社区专属邮箱，支持别名收信与 IMAP / SMTP")
                    }
                    Spacer()
                    Link("打开邮箱", destination: URL(string: "https://seek.li/")!)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 快捷键

private struct ShortcutList: View {
    private static let items: [(String, String)] = [
        ("⌘K", "命令面板：搜索帖子、版块、用户和命令"),
        ("J / K", "列表里下一篇 / 上一篇"),
        ("⌘R", "刷新"),
        ("⌘N", "发新帖"),
        ("⌘L", "打开剪贴板里的帖子链接"),
        ("⌘S", "把正在看的帖子导出为 Markdown"),
        ("⌘V", "在回复 / 发帖 / 私信框里粘贴图片并上传"),
        ("⌘↩", "发送回复或发布新帖"),
        ("⌘⇧P", "我的主页"),
        ("⌘⇧A", "我的账户"),
        ("Esc", "关闭帖子、面板和弹窗"),
    ]

    var body: some View {
        Form {
            Section("键盘快捷键") {
                ForEach(Self.items, id: \.0) { key, text in
                    HStack {
                        Text(key).font(.body.monospaced()).frame(width: 64, alignment: .leading)
                        Text(text)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
