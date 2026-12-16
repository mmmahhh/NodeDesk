# 阅读页显示帖子里的投票

> **已被取代（2026-12-16）**：本文是「只读卡片、投票交给网页」的旧方案。实际做法改为 App 内直接投票、请求带 `x-dynamic-sign` 签名，见 [2026-12-15-composer.md](2026-12-15-composer.md) 的「改回 App 内直接做，带签名」一节。下面的站点协议核对仍可参考。

帖子正文里可以嵌投票（` nsapp://vote?id=N `），但阅读页不认识这种链接：只剩一段文字。本方案把它显示成卡片，投票交给网页。

## 0. 站点协议（2026-12-15 核对）

来源：官网公开脚本 `static/js/vote.88e0511fb187a45a164d.js`、`assets/markdownEditor-*.js`（内置浏览器只读、未登录）。

- 正文渲染：markdown-it linkify 认 `nsapp:`；`link_open` 改成 `<a href="javascript://void(0)" data-href="nsapp://vote?id=N">…</a>`。链接文字可以是任何东西，只能看 `data-href`。
- 站点前端：`.post-content a[data-href^="nsapp://"]` **先取整页前 5 个再分类型**；`/^nsapp:\/\/(\w+)(\?\S+)$/`，类型 `vote`，`id` 要 `/^\d+$/`。
- 读取：`GET /api/vote/info/<id>` → `{success, vote:{id,title,uid,isPublic,multiple,locked,items:[{vote_item_id,text,count,voted,voters}]}}`（按脚本核对；`count||0`）。**未登录且不带签名时一律 403 `{"success":false}`**，能不能读要登录后实测。
- 投票：`POST /api/vote/voteforitem {ids:[…]}`（没有发过）。
- **签名**：vote.js 的 api client 在 `beforeRequest` 给每个请求加 `x-dynamic-sign`（反自动化校验）。我们不伪造它 → **App 内不做投票提交**，卡片上给「在网页中投票」。读取不带签名，读不到就退化成占位卡片。
- 显示规则（站点）：`hasVoted = items.some(voted)`，投过才显示计数 / 百分比 / 条形。

## 1. 清洗时保留投票位置（nodedesk.js）

- `parsePost` 清洗前按站点规则取本页 `.content-item[data-comment-id] article.post-content a[data-href^="nsapp://"]` 前 5 个，挑出投票（`Number.isSafeInteger && > 0`）记进 `Map<元素, id>`。
- `sanitize(root, polls)` 清洗完、`buildTabs` 前，把还在 root 里的这些 `<a>` 换成 `<span class="nd-poll-<id>">nsapp://vote?id=<id></span>`（textContent）。
- 防伪造：清洗时删掉所有 HTML 注释；去掉原文里 `nd-` 开头的类名；文本和属性值里的 `<`、`"` 序列化时会被转义。占位只可能来自上一步，每页最多 5 个；Swift 侧每页再兜底取前 5 个。

## 2. 接口（Models / SiteClient）

- `PollInfo`：手写解码。布尔用 `decodeFlexibleBool`；`count` 缺失 / null → 0，夹到 0…1_000_000_000；`voted` 缺失 → false。外层 `PollInfoEnvelope { vote }`。
- 派生：`hasVoted`；`total`（溢出检查加法，溢出封顶）；`percent(item)`（Double 计算、四舍五入、0…100，零票为 0）。
- `SiteClient.pollInfo(id:)`：`GET /api/vote/info/<id>`，`id > 0` 否则 badPath；不缓存。`PostSource` 加这个方法。

## 3. 阅读状态（ReaderModel + ReaderModel+Polls.swift）

- `@Published var polls: [Int: PollState]`，`enum PollState { loading; loaded(PollInfo); failed(String) }`；`pollReads: [Int: Int]` + `pollReadSeq`：每个投票只认最后一次发出的读取。
- 页面加载成功后，从这页（未屏蔽）评论的 html 里找占位，每页前 5 个，没在 `polls` 里的发起读取（置 loading、记序号、挂在 `actionTasks` 上，open/close 取消）；返回时 `openSerial` 和序号都对得上才写入。
- `refresh()`：不清空 `polls`（刷新失败时旧卡片仍在），对已知投票立即重读（新序号让旧读取作废，保留当前显示）。`resetActions()` 清空。
- 失败文字：`notLoggedIn` → 「App 里读不到（需要登录，或站点不接受 App 的请求）」；其他 → 「读取失败：…」。静默错误不改状态。

## 4. 卡片（ReaderHTML，JS 关闭）

- `Options.polls`；渲染每层时把占位换成卡片，所有站点文字用 `ReaderHTML.escape`。`pollIds(in:)` 和替换共用一个正则。
- loaded：📊 标题；标签「单选 / 多选 · 公开 / 匿名 · 已锁定」；选项（投过的打 ✓）；`hasVoted` 时每项「票数 · 百分比」和条形（`style="width:NN%"`）、底部「共 N 票」。
- loading：「投票 #N 加载中…」；failed：「投票 #N」+ 原因。
- 每张卡片底部都有「在网页中投票 / 查看」→ `nodedesk://webpoll?floor=F`（复用 floor 校验）→ `ReaderAction.openInBrowser(floor:)` → 系统浏览器打开 `https://www.nodeseek.com/post-<id>-<page>#<floor>`。
- reader.css 加 `.nd-poll` 样式。

## 5. 测试（全部离线）

- SanitizeTests：投票锚点 → 占位；第 6 个起不转（非投票 nsapp 也占名额）；伪造类名 / 注释里的伪占位被去掉；`id=abc`、非 vote 不转。
- SiteClientTests：`pollInfo` 路径、嵌套解码（0/1、缺 count/voted、null、负数）、缺 vote / success:false 抛错、id≤0。
- PollInfo：percent 零票、溢出、夹值。
- ReaderNavigationPolicyTests：`nodedesk://webpoll?floor=3` → `.openInBrowser(floor: 3)`；未知楼层 cancel。
- ReaderHTMLTests：三种状态卡片、转义、只有投过才显示计数、pollIds 每页前 5。
- ReaderModelTests：加载后读取；换帖后晚到结果丢弃；刷新后旧读取作废、旧卡片保留；notLoggedIn 文案。

## 不做

- App 内投票提交（需要站点签名，不伪造）。
- 公开投票的投票人头像、排序、锁定 / 删除、`nsapp://stardust-receive`、发帖预览里的卡片。

## 验收

- `xcodebuild test` 全部通过、无新警告。
- 实机（用户登录后）：带投票的帖子出卡片；读不到时退化卡片仍能点「在网页中投票」。
