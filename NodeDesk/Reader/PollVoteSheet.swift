import SwiftUI

/// 帖子里的投票：选项 → 确认（提交后不可修改）→ 提交。投完卡片自己重读显示结果
struct PollVoteSheet: View {
    @ObservedObject var reader: ReaderModel
    let id: Int
    /// 打开面板时的 openSerial：换帖 / 换账号后这个面板作废
    let serial: Int
    let onClose: @MainActor () -> Void

    @State private var selected: Set<Int> = []
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if serial != reader.openSerial {
                Text("帖子已切换或重新打开，请关闭后重新投票").foregroundStyle(.secondary)
                HStack { Spacer(); Button("关闭", action: onClose).keyboardShortcut(.defaultAction) }
            } else if let poll = reader.canVote(id) {
                Text(poll.title).font(.headline)
                Text(poll.multiple ? "多选" : "单选").font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(poll.items, id: \.id) { item in
                        Toggle(item.text, isOn: binding(item.id, multiple: poll.multiple))
                            .toggleStyle(.checkbox)
                    }
                }
                .disabled(isVoting)
                footer
            } else if reader.pollChecking.contains(id) {
                Text(reader.pollVoteMessage[id] ?? "正在核实投票结果…").foregroundStyle(.secondary)
                HStack { ProgressView().controlSize(.small); Spacer(); Button("关闭", action: onClose) }
            } else {
                // 投完（重读后已投）、锁了、或卡片已经没了
                Text(reader.pollVoteMessage[id] ?? "这个投票现在不能投了（可能已经投过或已锁定）")
                    .foregroundStyle(.secondary)
                HStack { Spacer(); Button("关闭", action: onClose).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(18)
        .frame(width: 360)
        .interactiveDismissDisabled(isVoting)
        .confirmationDialog("确认提交投票？", isPresented: $confirming) {
            Button("提交") { reader.votePoll(id, itemIds: Array(selected).sorted(), serial: serial, onDone: onClose) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(reader.pollUnknown.contains(id) ? "上次提交没确定是否成功，可能已经投过了。提交后不可修改。" : "提交后不可修改。")
        }
    }

    private var isVoting: Bool { reader.pollVoting == id }

    @ViewBuilder private var footer: some View {
        if let message = reader.pollVoteMessage[id] ?? (reader.pollUnknown.contains(id) ? "上次提交没确定是否成功，可能已经投过了" : nil) {
            Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("取消", action: onClose).disabled(isVoting)
            Button(isVoting ? "提交中…" : "提交投票") { confirming = true }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || isVoting || reader.pollVoting != nil)
        }
    }

    /// 单选：选一个就清掉其他
    private func binding(_ itemId: Int, multiple: Bool) -> Binding<Bool> {
        Binding(get: { selected.contains(itemId) }, set: { on in
            if on { selected = multiple ? selected.union([itemId]) : [itemId] } else { selected.remove(itemId) }
        })
    }
}
