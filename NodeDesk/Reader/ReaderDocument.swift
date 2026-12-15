import Foundation

/// 阅读模板的输入。和 Models.swift 解耦，由 ReaderModel 负责从 PostPage / Comment 转换。
struct ReaderDocument: Sendable, Equatable {
    let postId: Int
    let title: String
    let categoryName: String
    let opUid: Int
    let floors: [ReaderFloor]
}

struct ReaderFloor: Sendable, Equatable {
    let floor: Int
    let page: Int
    let uid: Int
    let name: String
    let avatarPath: String
    let isOp: Bool
    let timeText: String
    /// 已经过 bridge 白名单清洗（R5），模板原样输出。
    let html: String
    var upvotes = 0
    var likes = 0
    var upvoted = false
    var liked = false
    var upvotePending = false
    var likePending = false
    /// 屏蔽的评论不显示赞和鸡腿
    var canVote = true
}
