# 阅读页楼层：等级、注册天数、管理记录

**目标：** 阅读页每层的用户名后显示 `Lv4 | 601天` 徽标和「管理记录」按钮；点按钮弹出该用户的全量管理记录（参考 youbilin/nodeseek-theme 2026-12-05 的 `user-badges.ts`、`user-ruling-modal.ts`，MIT，只借鉴做法）。

**数据来源（已实测）：**
- 等级、注册时间：站点 `GET /api/account/getInfo/<uid>` → `detail.rank`、`detail.created_at`（现有 `SiteClient.userInfo(uid:)`，走隐藏网页视图、已有响应缓存）。
- 管理记录：第三方全量索引 `GET https://nsrule.bulo.top/api/ruling?uid=&mode=exact|related&page=&per_page=20`（**用户 2026-12-16 决定接入**，取代 batch2 计划里的「不接」）。实测返回 `{success, data:[{id, request, admin_member_id/name, target_member_id/name, post_id, comment_id, floor_index, created_at}], exactCount, relatedCount, total, page, perPage, totalPages, index:{totalRecords, backfillComplete, coveragePct, …}}`；`data` 每条字段与官方 `/api/admin/ruling/page-N` 相同。

## 1. 等级和注册天数

- `PostSource` 加 `userInfo(uid:) -> UserProfile`（SiteClient 已有）；FakePostSource 补实现。
- `ReaderModel`：`@Published userBadges: [Int: UserBadge]`（`rank: Int?`、`joinedAt: Date?`），按 uid 记，换帖不清（公开资料，换帖再看同一人不重复请求）；`reset()`（退出 / 换号）清空。`badgeTried: Set<Int>` 记已请求过的 uid（含失败），失败的不自动重试，`refresh()` 时清掉失败项重试。
- 页面加载成功后（和 `loadPolls` 同一处）：取这页未屏蔽楼层的去重 uid，去掉已有 / 已试过的，每页最多 20 个，交给 `loadBadges`：一个 Task，**最多 2 个并发**顺序取；遇到 `rateLimited` / `challenge` 停掉这一批（剩下的不标记 tried，下次还能取）。`resetActions()`（换帖 / 关帖）取消这个 Task，已取到的结果照样写入（与帖子无关）。
- `document()` 把徽标放进 `ReaderFloor`（`rank: Int?`、`joinDays: Int?`，天数 = 现在与 `created_at` 相差的整天数，`TimeText.date` 解析，解析不了不显示天数）。
- `ReaderHTML` 楼层 meta：用户名、楼主标签后加 `<span class="lv-badge"><span class="lv">Lv4</span><span class="days">601天</span></span>`（只有拿到 rank 才显示，天数可缺），以及 `<a class="ruling-link" href="nodedesk://ruling?floor=N">管理记录</a>`。数字都是 Int 插值，无注入面。`reader.css` 加样式（参考截图：蓝色描边胶囊分两段；管理记录是灰色描边小按钮）。

## 2. 管理记录

- `ReaderNavigationPolicy`：host `ruling` → `.ruling(floor:)`（楼层须在本页，和其他 nodedesk 链接一样）。`ReaderView` 查到楼层的 uid / 名字后弹 sheet；uid ≤ 0 不弹。
- `RulingIndexClient`（`Site/RulingIndexClient.swift`）：
  - 独立 ephemeral `URLSession`：不带 / 不收 cookie、不缓存、拒绝所有跳转（同 `NodeImageClient` 的做法），只请求固定的 `https://nsrule.bulo.top/api/ruling`，查询参数只有 `uid`、`mode`、`page`、`per_page`（**不发用户名**，uid 足够）。超时 15 秒。
  - 结果在内存缓存 60 秒（键 = uid+mode+page），「刷新」跳过缓存。
  - 错误：429 →「查询过于频繁，请稍后再试」；其他非 2xx →「管理记录服务响应异常（HTTP n）」；JSON 解析失败 →「管理记录服务返回格式异常」；`success:false` → 它的 message（截断 100 字）；网络错误 →「暂时连不上管理记录服务」。
  - 解析：`data` 复用社区广场的记录解析（把 `SiteClient.parseRulings` 里逐条解析抽成 `parseRulingRecords`），计数和页数夹到合理范围（≥0；totalPages 1…1000）。
- `RulingLookupModel` + `RulingLookupSheet`：标题「名字 的管理记录」，副标题「UID n · 全量管理日志索引（共 N 条）」/ 未同步完时「已索引 N 条（x%）」；两个页签「该用户记录 (n)」「相似/相关 (n)」、刷新、上一页 / 下一页；空状态「✓ 全量管理记录中未发现该用户的处罚记录」，有相关记录时给「查看 n 条相似/相关记录」。记录行复用社区广场的 `RulingCard`（改成非 private，点人 / 点帖子时先关 sheet）。底部注明「数据来自第三方 nsrule.bulo.top」和「站点管理记录」按钮（打开 App 里的社区广场 · 管理记录）。过期结果用 loadToken 丢弃（切页签 / 翻页 / 关闭）。

## 不做

- Lv7+ 扩展等级、等级进度条、角色徽标（脚本有，没要求）。
- 帖子列表里显示等级（脚本也只在打开的帖子里取，避免批量请求）。
- 设置里的开关：只在点开时请求第三方，不点不发。

## 测试（离线，不发真实请求）

- `RulingIndexClient`：用 `StubProtocol` 拦截：URL 只含 uid/mode/page/per_page、host 固定；解析实测样例；429 / 500 / 坏 JSON / success:false / 跳转被拒的错误文案；60 秒缓存命中与「刷新」跳过；uid ≤ 0 不发请求。
- `ReaderModel` 徽标：去重、跳过屏蔽楼层、每页上限、并发不超过 2、已有 / 已试过不再请求、rateLimited 停止、换帖取消后不再发新请求、reset 清空、refresh 重试失败项。
- 天数计算（含解析失败）；`ReaderHTML` 徽标和管理记录链接；导航策略 `ruling`（未知楼层取消）。
- `RulingLookupModel`：页签 / 翻页、过期结果丢弃。

## 风险

- 第三方服务停了或改格式：只影响管理记录弹窗，显示错误和重试。
- 每页最多 20 个资料请求，2 并发，走站点现有的并发许可和缓存；遇限流即停。

## 方案评审（Claude 子代理，7.0 通过；codex 额度用完）后的修订

1. **一批只发布一次**：徽标在 Task 里攒齐（或被限流 / 取消提前结束）后一次 merge 进 `userBadges`，页面一批最多重载一次。
2. **退出 / 换号作废在途结果**：`badgeEpoch` 只在 `clearBadges()`（`reset()` 和 `AppModel.loginPageFinished` 调用）时加一，写入前比对；换帖只取消 Task、不加 epoch。
3. **第三方数据当不可信输入**：响应体超过 1 MB 拒绝；`data` 最多取 per_page 条；名字截 64 字、request 截 2000 字；uid / 帖子号必须在 1…Int32.max，否则当 0（卡片不给跳转）；楼层 0…100000；计数夹到 0…10,000,000。拒绝跳转，固定 Accept，不发 Referer / cookie / 用户名。这些限制同样作用于社区广场的官方记录（共用解析）。
4. **不占共享缓存、不挡用户操作**：徽标用不经 `ResponseCache` 的 `userBadge(uid:)`；**一次只发 1 个**（站点桥并发许可共 2 个，留 1 个给用户的点击、回复、投票）。每页上限仍 20（站点每页 10 楼，一般用不满）。
5. **隐私说明**：弹窗底部固定写「查询会把该用户的 UID 和你的 IP 发给第三方 nsrule.bulo.top」。
6. **请求并发**：弹窗里切页签 / 翻页 / 刷新先取消上一个请求（URLSession 任务真正取消）；收到 429 后 5 秒内禁用刷新和翻页。
7. **边界**：天数 `max(0, …)`；被站点屏蔽或被用户屏蔽（折叠）的楼层不显示徽标和管理记录按钮。

补充测试：一批徽标只发布一次；reset 后晚到结果丢弃；同时只有 1 个资料请求；超大响应 / 超长字段 / 非法 id；负天数。

## 代码评审（codex 额度用完，Claude 子代理代评）

- 第 1 轮 7.8：下载过程不限大小、request 截断弄坏官方长 JSON、冷却可被切页签/重开弹窗绕过、重复 id、换帖取消窗口、旧任务写 badgeFailed、测试靠固定 yield。全部修复（边读边数 + 资源超时；显示时截标签；全局冷却读 Retry-After；去重；批次登记表 + badgeTail 串行；epoch 后写；确定性等待 + 补测试）。
- 第 2 轮 8.3 通过。顺手修了 3 个 low：Retry-After 非有限值、取消后重叠批次重复请求、测试里最后一处固定 yield。留着的 low：按字节异步读最多 1 MB，只有异常响应才会跑满。
- 实机：楼层显示「Lv3 | 172天」和「管理记录」；弹窗显示全量索引 35,206 条、该用户 0 条。
- codex 正式评审（补做）：第 1 轮 7.8（排队批次绕过限流暂停、异常响应当成「未发现」、测试共享桩状态、页数缩小停在越界页、过期测试等待条件矛盾）→ 修复后第 2 轮 9.0 通过。
