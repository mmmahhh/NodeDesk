import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var app: AppModel
    @State private var key = ""
    @State private var hasKey = KeychainItem.nodeImageKey.read() != nil
    @State private var saved: String?

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $app.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("通知") {
                Toggle("App 在后台时，新回复、@我、私信弹系统通知", isOn: $app.notificationsEnabled)
                if app.notificationsDenied {
                    Text("系统设置里关闭了 NodeDesk 的通知").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("图床（NodeImage）") {
                SecureField(hasKey ? "已保存（输入新的 Key 可替换）" : "API Key", text: $key)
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
                if let saved { Text(saved).font(.caption).foregroundStyle(.secondary) }
                Text("在 nodeimage.com 用 NodeSeek 账号登录后可以拿到 Key。图片会上传到 NodeImage，Key 只存在本机钥匙串。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}
