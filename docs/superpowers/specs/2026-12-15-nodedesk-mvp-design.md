# NodeDesk 一期设计

日期：2026-12-15
状态：用户已确认设计；第 1 轮方案评审（5.5）后按评审意见修订

## 1. 目标

NodeDesk 是 NodeSeek 论坛（www.nodeseek.com）的非官方原生 macOS 客户端，面向公开分发。
界面风格参考 youbilin/nodeseek-theme（MIT）的 Linear 式三栏工作台：左侧导航、中间讨论流、右侧内嵌阅读。

一期要做到：能每天用它逛帖、回帖、看通知、收发私信。

## 2. 约束

- 最低系统 macOS 14，SwiftUI + Swift 6，不引入第三方依赖。
- 名称与图标不得使用 NodeSeek 官方 logo、字样做 App 名；关于页注明「非官方第三方客户端」。
- 构建：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild`；工程文件用 XcodeGen（`project.yml`）生成，不提交 `.xcodeproj`。
- 写操作（回复、私信、标记已读）只在用户本人账号手动验证，自动测试不发任何写请求。

## 3. 范围

一期包含：

1. 登录：弹窗内可见网页视图打开官方登录页；检测到已登录（页面配置里出现 `user`）后关闭。可退出（清除站点数据）。
2. 左栏：频道（全部、精品 `/award`）、版块（来自页面配置 `allCategory`，取不到时用内置列表）、收件箱入口及未读数、当前用户头像与名字、深浅色切换。
3. 中栏讨论流：标题、作者头像与名字、版块、最后活跃时间、回复数、浏览数、置顶/精华标记、已读变灰；回复/发布排序；滚到底自动加载下一页；刷新。
4. 右栏阅读：标题与元信息、主帖与楼层正文、翻页（加载下一页、直达末页）、只看楼主、上一篇/下一篇、在浏览器打开原帖。
5. 回复框：多行输入，⌘Enter 发送；点楼层的「引用」「回复」插入对应前缀；失败时保留草稿。
6. 收件箱：回复我的、@我、私信三个分页。通知点击跳到对应帖子楼层并标为已读；「全部已读」。私信：会话列表 + 对话气泡 + 发送框。未读数每 90 秒轮询，窗口不在前台时暂停。
7. 键盘：J/K 切换帖子并打开，⌘R 刷新，Esc 关闭阅读，⌘Enter 发送。
8. 深浅色跟随系统，可手动覆盖。

一期不做：发新帖、编辑、表情包、图床上传、站内搜索、热榜、抽奖、签到、本地过滤、个人空间、鸡腿与星辰、回复树、投票、Markdown 导出、多窗口。

## 4. 架构

```
SwiftUI 界面 ──> SiteClient（缓存、合并、业务接口）──> SiteBridge（隐藏 WKWebView）──> www.nodeseek.com
                                                         └─ JS 脚本：fetch + DOMParser → JSON
```

### 4.1 SiteBridge

- 持有一个不显示的 `WKWebView`，使用 `WKWebsiteDataStore.default()`，常驻 `https://www.nodeseek.com/`。
- 对外只有一个方法：`run<T: Decodable>(script: String, args: [String: Any]) async throws -> T`，内部用 `callAsyncJavaScript` 在页面上下文执行，脚本返回 JSON 字符串，Swift 端解码。
- 并发上限 2，超出排队；支持取消。
- 错误分类：
  - `challenge`：返回内容是 Cloudflare 验证页 → 抛错，界面弹出一个窗口显示该网页视图让用户手动通过，通过后重试。
  - `rateLimited(retryAfter)`：HTTP 429 → 按 `Retry-After`（默认 3 秒，最多 30 秒）退避一次后重试，仍失败再抛。
  - `notLoggedIn`：需要登录的接口返回 401/403 → 界面提示登录。
  - `http(status)`、`decoding`、`network`。
- 只允许请求 `https://www.nodeseek.com` 同源地址：拒绝反斜杠和控制字符，解析后核对 origin；GET 跟随重定向后再核对最终 origin，POST 禁止重定向。
- 状态机：loading / ready / challenged / failed，处理导航失败与 WebContent 进程终止；等待 ready 有超时、可取消。
- Cloudflare：收到验证响应后暂停新请求，把同一网页视图顶层导航到出问题的站内地址并显示给用户；页面恢复正常后自动回到 ready，重试原请求一次。
- 会话代次：登录、退出、验证后重建都换新代次，旧代次的结果一律丢弃。退出时先停轮询、清空账号相关状态，等网站数据删除完成后再重建网页视图。
- 实现细节见实施方案第 1 节和 Task 5、9。

### 4.2 JS 脚本（`Resources/Scripts/*.js`，打进 Bundle）

- （已合并为 `Resources/nodedesk.js`，见实施方案 Task 4。）`feed.js`：`fetch(path)` 取 HTML，`DOMParser` 解析 `ul.post-list:not(.topic-carousel-panel) > li.post-list-item`，输出帖子数组与分页（`.nsk-pager .pager-cur`、`.pager-pos`）。同时解出 `script#temp-script`（base64 的 UTF-8 JSON）中的 `user`、`allCategory`。
- `post.js`：取 `/post-{id}-{page}`，从 `#temp-script` 解出 `postData`（标题、版块、分页、楼主、`comments[]`），并按 `data-comment-id` 取 `article.post-content` 的 HTML 回填到每层。
- `api.js`：通用 JSON 请求（GET/POST，`credentials: 'same-origin'`，POST 带 `Content-Type: application/json`，可附加请求头）。
- 选择器与字段名以 youbilin/nodeseek-theme 2.1.4 和 iNod 的实现为准，实现前先抓真实页面核对。

### 4.3 SiteClient

- 业务接口：`feed(category:sort:page:)`、`post(id:page:)`、`reply(postId:content:)`、`unreadCount()`、`replies()`、`mentions()`、`markViewed(kind:ids:)`、`markAllViewed(kind:)`、`conversations()`、`conversation(with:)`、`sendMessage(to:content:)`、`markMessagesViewed(ids:)`。
- 读缓存：内存 LRU，最多 60 条，TTL 45 秒；同 key 进行中的请求复用同一个 Task；写操作成功后使相关缓存失效。
- 鼠标悬停帖子 250ms 后预取第一页（受并发上限约束）。

### 4.4 接口清单

| 功能 | 请求 |
|---|---|
| 讨论流 | GET `/`、`/page-N`、`/categories/{key}`、`/categories/{key}/page-N`、`/award`，发布排序加 `?sortBy=postTime` |
| 帖子 | GET `/post-{id}-{page}` |
| 回复 | POST `/api/content/new-comment` `{content, mode:"new-comment", postId}`，头 `csrf-token: <16位随机>` |
| 未读数 | GET `/api/notification/unread-count` |
| 回复我的 / @我 | GET `/api/notification/reply-to-me/list`、`/api/notification/at-me/list` |
| 标记已读 | POST `/api/notification/reply-to-me/markViewed` `{replys:[id]}`；`/at-me/markViewed` `{atMe:[id]}`；全部已读加 `?all=true` |
| 私信会话 | GET `/api/notification/message/list` |
| 对话 | GET `/api/notification/message/with/{uid}` |
| 私信已读 | POST `/api/notification/message/markViewed` `{messages:[id]}` |
| 发私信 | POST `/api/notification/message/send` `{receiverUid, content, markdown:true}` |

### 4.5 界面

- `NavigationSplitView` 三栏；中栏宽度可拖动（320–560），记住宽度。
- 阅读区正文：一个 `WKWebView` 加载本地模板（`Resources/Reader/reader.html` + `reader.css`），Swift 把帖子数据转成 HTML 片段注入，`baseURL` 设为 `https://www.nodeseek.com/` 以加载站内图片和头像。
  - 安全（四层）：正文在解析时按标签 / 属性 / URL 协议白名单清洗；模板带 CSP（只允许 https 图片和内联样式，禁表单、base、frame）；禁用页面 JS；使用非持久化存储，与登录状态隔离。
  - 导航：只处理用户点击的主框架链接；`nodedesk://quote|reply?floor=N` 校验动作名和楼层存在；站内帖子链接需精确匹配 https + nodeseek 域名 + `/post-{id}-{page}`；其它 http(s) 交给系统浏览器；其余一律拒绝。
- 私信气泡用原生 `Text(AttributedString(markdown:))`，图片显示为链接（一期限制）。
- 配色参考脚本的变量：浅色背景 `#f9fafb/#ffffff`、强调色 `#2f5bea`；深色 `#111317/#16181e`、强调色 `#6e8efb`。

## 5. 错误处理

- 列表、帖子加载失败：在对应栏显示错误信息和「重试」，不清空已有内容。
- Cloudflare 验证：弹窗显示网页，通过后自动重试原请求。
- 未登录：写操作和收件箱提示登录，读帖不受影响。
- 回复、私信发送失败：保留输入内容并提示原因；发送中禁用按钮防重复提交。
- 站点返回格式变化（解析不到预期结构）：报 `decoding` 错误并提示「站点页面结构可能已变化」，不崩溃。

## 6. 测试

- 解析：3 份未登录抓取的真实页面（首页、版块页、多页帖子）加 3 份手写边界样本（空列表、结构变化、XSS 正文），用隔离存储的 `WKWebView` 跑 `parseFeed` / `parsePost` / `sanitizeHTML` / `safeURL`，断言具体字段值。
- 接口：登录后、做收件箱前，实测只读接口并把脱敏响应存为测试数据。
- 并发与状态：许可队列取消、缓存代次失效（旧请求不得写回）、讨论流与阅读区的过期结果丢弃、分页重试与去重，用可控完成顺序的假数据源测试。
- WebKit 集成：页面 JS 不执行、应用注入脚本可执行、CSP 拦截、楼层定位，离线、带超时。
- 模型解码、缓存 TTL / 合并 / 失效、阅读模板转义、导航决策：纯单测。
- 手动验收清单：登录 / 退出（含私信加载中退出并换号）、浏览三个版块、翻页到末页、回复一条、收件箱三类、发一条私信、深浅色、J/K、断网恢复。

## 7. 风险

- 站点改版会让解析失效：选择器集中在两个 JS 文件里，便于修。
- 频繁请求触发 429 或 Cloudflare：并发 2、缓存 45 秒、轮询 90 秒且后台暂停。
- 正文 HTML 来自第三方用户：模板网页视图禁用 JS、拦截所有导航。
