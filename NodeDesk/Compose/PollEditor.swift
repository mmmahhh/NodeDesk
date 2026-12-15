import SwiftUI

/// 发起投票的弹窗（同站点编辑器）：标题、选项、单选、公开投票 → 确认 → 交给 PollModel 创建并插入
struct PollEditor: View {
    @ObservedObject var model: PollModel
    let editor: String
    let isStillValid: @MainActor () -> Bool
    let insert: @MainActor (String) -> Void
    let onDone: @MainActor () -> Void

    @State private var draft = PollDraft()
    @State private var confirming = false
    @State private var validation: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("插入投票").font(.headline)
            TextField("标题", text: $draft.title, prompt: Text("请输入标题"))
                .textFieldStyle(.roundedBorder)
            Text("选项").font(.subheadline).foregroundStyle(.secondary)
            ForEach(draft.items.indices, id: \.self) { i in
                HStack(spacing: 4) {
                    TextField("选项 \(i + 1)", text: item(i)).textFieldStyle(.roundedBorder)
                    Button { draft.items.insert("", at: i + 1) } label: { Image(systemName: "plus.circle") }
                        .help("在下面加一个选项")
                    Button { draft.items.remove(at: i) } label: { Image(systemName: "minus.circle") }
                        .help("删除这个选项")
                        .disabled(draft.items.count <= 1)
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Toggle("单选", isOn: $draft.single)
                Toggle("公开投票", isOn: $draft.isPublic)
                    .help("关闭后是匿名投票，别人看不到谁投了什么")
            }
            .toggleStyle(.checkbox)
            if let validation {
                Text(validation).font(.caption).foregroundStyle(.red)
            } else if let message = model.message(for: editor) {
                Text(message.text).font(.caption).foregroundStyle(message.isWarning ? .orange : .red).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("取消", action: onDone).disabled(model.isCreating)
                Button(model.isCreating ? "创建中…" : "生成投票") {
                    validation = draft.validationMessage
                    if validation == nil { confirming = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isCreating)
            }
        }
        .padding(14)
        .frame(width: 340)
        .interactiveDismissDisabled(model.isCreating)
        .confirmationDialog("确认创建投票？", isPresented: $confirming) {
            Button("创建") {
                model.submit(draft, editor: editor, isStillValid: isStillValid, insert: insert, onInserted: onDone)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.isUnknown(for: editor) ? "上次没确定是否创建成功，可能已经有一个了。创建后不可修改。" : "创建后不可修改。")
        }
    }

    /// 按下标绑定会在删除选项那一刻越界，这里兜一下
    private func item(_ i: Int) -> Binding<String> {
        Binding(get: { draft.items.indices.contains(i) ? draft.items[i] : "" },
                set: { if draft.items.indices.contains(i) { draft.items[i] = $0 } })
    }
}
