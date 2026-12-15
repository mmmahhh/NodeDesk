# NodeDesk 一期 Implementation Plan

> **For agentic workers:** 先读第 1 节全局规则，再按任务顺序执行，每个任务完成后跑该任务的验证命令再提交。步骤用 `- [ ]` 记录进度。

**Goal:** 做出 NodeSeek 非官方 macOS 客户端 NodeDesk 一期：三栏浏览、阅读、回复、收件箱（回复我的 / @我 / 私信）。

**Architecture:** SwiftUI 三栏界面 → `SiteClient`（缓存与业务接口）→ `SiteBridge`（隐藏 WKWebView，在隔离 JS 环境里 `fetch` + 解析，返回 JSON）。阅读区正文用禁用 JS 的 WKWebView 渲染本地模板。

**Tech Stack:** Swift 6、SwiftUI、WebKit、Swift Testing / XCTest，macOS 14+，XcodeGen 生成工程，无第三方依赖。

设计文档：`docs/superpowers/specs/2026-12-15-nodedesk-mvp-design.md`

参考实现（均为 MIT，只借鉴做法和接口字段，不整段复制代码）：tyrad/nodeseek（NS Connect，iOS，UIKit + Kanna）、chentyke/iNod（隐藏网页视图联网）、youbilin/nodeseek-theme（界面与选择器）。

---

## 0. 已核实的站点事实（2026-12-15 实测）

- 列表项：`ul.post-list:not(.topic-carousel-panel) > li.post-list-item`。标题链接 `.post-title a[href^="/post-"]`；作者 `.info-author a`（`/space/{uid}`）；头像 `img.avatar-normal`（`data-uid`）；浏览 `.info-views span`；回复 `.info-comments-count span`；最后回复人 `.info-last-commenter a`；时间 `.info-last-comment-time time`（`datetime` ISO、文本如 `16h 58min ago`）；版块 `a.post-category`（`/categories/{key}`）；置顶 `.post-title [title="置顶"]`；精华 `.post-title [title="精华"]` 或 `use[href="#diamonds"]`。
- 分页：`.nsk-pager .pager-cur`（当前页）、`.nsk-pager .pager-pos`（最大页取所有数字最大值）。
- 数据块：原始 HTML 里 `<script id="temp-script" type="application/json">BASE64</script>`，base64 → UTF-8 → JSON。站点 JS 加载后会删除它，所以只能从 `fetch` 回来的原始 HTML 取。**在站点页面上下文里 `querySelector('script#temp-script')` 取不到，必须用正则提取**（`getElementById` 可作备用）。
- 配置键：`pageType, user, allCategory, rotateTopics, commmentPerPage(注意三个 m), enableCustomedStyle`。`allCategory[]`：`key, cn_text, adminOnly, showInNav`。
- `postData` 键：`category, categoryWord, categoryLink, postId, postPage, rank, title, views, postPageCount, collectionCount, collected, op{name,uid}, locked, award, comments[]`。
- 评论：`commentId, hot, pined, floorIndex, poster{name,uid,avatar,isOp,isMe,roles[]}, time{createdDate, createdDateFormated, createdDateRel, editedDate...}, markdown, liked, disliked, upvoted, likeCount, dislikeCount, upvoteCount, signature, blocked`。
- 楼层 HTML：`.content-item[data-comment-id]` 内 `article.post-content`；`.content-item` 的 `id` 是楼层号。
- 接口清单见设计文档 4.4。路径来自 youbilin/nodeseek-theme 2.1.4，**响应字段以 NS Connect（tyrad/nodeseek，MIT，已上架的 iOS 客户端，2026-12-14 仍在更新）的模型为准**，Task 10 登录后实测并替换样例：
  - `GET /api/notification/unread-count` → `{success, unreadCount:{message, atMe, reply, all}}`，缺字段按 0，`all` 缺省为三者之和。
  - `GET /api/notification/reply-to-me/list`、`/at-me/list` → `{success, data:[{id, viewed, comment_id, floor_id, created_at, commenter_id, commenter_name, title, post_id, first_comment_id}], message?}`。
  - `GET /api/notification/message/list` → `{success, msgArray:[{max_id, sender_id, sender_name, receiver_id, receiver_name, content, created_at, viewed}], message?}`。
  - `GET /api/notification/message/with/{uid}` → `{success, talkTo:{member_id, member_name}, msgArray:[{id, sender_id, receiver_id, content, created_at, viewed, is_markdown}]}`。
  - `POST /api/notification/message/send` `{receiverUid, content, markdown:true}`；`markViewed` 三种体 `{atMe:[]}` / `{replys:[]}` / `{messages:[]}`，全部已读是 `?all=true` 且无请求体。写接口统一看 `{success, message}`。
  - `csrf-token`：网页前端也是随机生成的 16 位字符串（NS Connect 注释证实）。
- Cloudflare / 登录判定（借鉴 NS Connect `ChallengeDetector`）：先认「可用页面」标记（`class="post-list"`、`class="post-content"`、`temp-script`），有则不算验证页；否则响应头 `cf-mitigated: challenge` 或 HTML 含验证页特征 → `challenge`；正文含「需要注册用户才能查看」→ `notLoggedIn`；其余 403/503 → `http`。**不能凭 `Server: cloudflare` 判断**，正常页面也带这个头。

## 1. 贯穿全局的规则（第 1 轮方案评审后补充）

这几条每个任务都要遵守，后面各任务只引用不重复。

**R1 会话代次。** `AppModel` 持有 `sessionID: UUID`。登录成功、退出登录、Cloudflare 验证通过后重建网页视图时都换新值。所有读写请求发出时记下当时的 `sessionID`；结果回来时，如果当前值已经变了，就丢弃结果，不更新界面也不写缓存。

**R2 选择代次。** `FeedModel` 和 `ReaderModel` 各有 `loadToken: UInt64`。切换频道、排序或帖子时加一。异步结果返回时先核对 token，对不上就丢弃。旧任务同时 `cancel()`，但正确性不依赖取消一定生效。

**R3 只访问同源。** JS 端统一用 `NodeDesk.safeURL(path)` 构造请求地址：
- 先拒绝含 `\`、控制字符（`\x00-\x1f\x7f`）或不以单个 `/` 开头的路径；
- 再用 `new URL(path, 'https://www.nodeseek.com')` 解析，要求 `url.origin === 'https://www.nodeseek.com'`；
- GET 请求 `redirect: 'follow'`，返回后要求 `new URL(res.url).origin` 仍是站点 origin，否则报 `BAD_PATH`；
- POST 请求 `redirect: 'error'`，有重定向就失败，避免请求体被转发到别处；
- 隐藏网页视图的顶层导航也只允许站点 origin。登录窗口例外，见 Task 9。

**R4 脚本是常量。** 交给 `callAsyncJavaScript` 的源码都写成 Swift 里的 `static let` 常量。路径、HTML、正文内容一律通过 `arguments` 传入，不拼进源码。

**R5 正文 HTML 不可信。** 正文先在 bridge 里过一遍白名单清洗（Task 4 的 `sanitize`），再交给阅读模板。阅读模板另有三道限制：CSP、禁用页面 JS、使用非持久化存储（Task 11、12）。

## 文件结构

```
NodeDesk/
├── project.yml
├── NodeDesk/
│   ├── NodeDesk.entitlements
│   ├── App/NodeDeskApp.swift            入口、窗口、菜单命令
│   ├── App/AppModel.swift               sessionID、用户、选中项、未读轮询、主题
│   ├── Site/SiteError.swift
│   ├── Site/Models.swift                全部 Decodable 模型
│   ├── Site/BridgeScripts.swift         callAsyncJavaScript 用的常量脚本（R4）
│   ├── Site/SiteBridge.swift            隐藏 WKWebView：状态机、许可队列、HTTP 调用
│   ├── Site/PermitQueue.swift           可取消的并发许可（上限 2）
│   ├── Site/ResponseCache.swift         LRU + TTL + 合并在途请求 + 代次失效
│   ├── Site/SiteClient.swift            业务接口 + 失效规则
│   ├── Resources/nodedesk.js            safeURL、request、parseFeed、parsePost、sanitize
│   ├── Resources/reader.css
│   ├── Login/WebSheet.swift             登录窗口 / Cloudflare 验证窗口
│   ├── Feed/SidebarView.swift
│   ├── Feed/FeedModel.swift
│   ├── Feed/FeedListView.swift
│   ├── Reader/ReaderHTML.swift          帖子 → HTML 字符串（纯函数）
│   ├── Reader/ReaderNavigationPolicy.swift  导航决策（纯函数）
│   ├── Reader/ReaderWebView.swift
│   ├── Reader/ReaderModel.swift
│   ├── Reader/ReaderView.swift
│   ├── Reader/ComposerView.swift
│   ├── Inbox/InboxModel.swift
│   ├── Inbox/InboxListView.swift
│   └── Inbox/ConversationView.swift
└── NodeDeskTests/
    ├── Fixtures/                        真实脱敏样本 + 手写边界样本
    ├── TestSupport/JSRunner.swift       隔离存储的 WKWebView，带超时
    ├── ModelDecodingTests.swift
    ├── ParserTests.swift
    ├── SanitizeTests.swift
    ├── SafeURLTests.swift
    ├── PermitQueueTests.swift
    ├── ResponseCacheTests.swift
    ├── SiteClientTests.swift            路径构造 + 失效规则
    ├── FeedModelTests.swift
    ├── ReaderModelTests.swift
    ├── ReaderHTMLTests.swift
    ├── ReaderNavigationPolicyTests.swift
    └── WebKitIntegrationTests.swift     页面 JS 禁用、应用脚本可执行、CSP、滚动定位
```

下文 `$BUILD`、`$TEST` 指以下命令：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
BUILD='xcodebuild -project NodeDesk.xcodeproj -scheme NodeDesk -destination platform=macOS build'
TEST='xcodebuild -project NodeDesk.xcodeproj -scheme NodeDesk -destination platform=macOS test'
```

所有 WebKit 测试使用 `WKWebsiteDataStore.nonPersistent()`，单次等待不超过 10 秒，不访问网络，也不碰真实登录数据。

---

## Chunk 1：数据层

### Task 1：工程骨架

**文件：** `project.yml`、`NodeDesk/NodeDesk.entitlements`、`NodeDesk/App/NodeDeskApp.swift`、`.gitignore`

- [ ] `project.yml`：

```yaml
name: NodeDesk
options:
  bundleIdPrefix: app.nodedesk
  deploymentTarget: { macOS: "14.0" }
settings:
  base:
    SWIFT_VERSION: "6.0"
    SWIFT_STRICT_CONCURRENCY: complete
    MARKETING_VERSION: "0.1.0"
    CURRENT_PROJECT_VERSION: "1"
targets:
  NodeDesk:
    type: application
    platform: macOS
    sources: [NodeDesk]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: app.nodedesk.NodeDesk
        GENERATE_INFOPLIST_FILE: YES
        INFOPLIST_KEY_CFBundleDisplayName: NodeDesk
        INFOPLIST_KEY_NSHumanReadableCopyright: "非官方第三方 NodeSeek 客户端"
        ENABLE_HARDENED_RUNTIME: YES
        CODE_SIGN_ENTITLEMENTS: NodeDesk/NodeDesk.entitlements
  NodeDeskTests:
    type: bundle.unit-test
    platform: macOS
    sources: [NodeDeskTests]
    dependencies: [{ target: NodeDesk }]
    settings:
      base:
        TEST_HOST: "$(BUILT_PRODUCTS_DIR)/NodeDesk.app/Contents/MacOS/NodeDesk"
        BUNDLE_LOADER: "$(TEST_HOST)"
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: app.nodedesk.NodeDeskTests
schemes:
  NodeDesk:
    build: { targets: { NodeDesk: all, NodeDeskTests: [test] } }
    test: { targets: [NodeDeskTests] }
```

- [ ] entitlements：开启 App Sandbox 和 `com.apple.security.network.client`。
- [ ] `.gitignore`：`NodeDesk.xcodeproj/`、`build/`、`DerivedData/`、`.DS_Store`。
- [ ] `NodeDeskApp.swift`：一个 `WindowGroup`，显示 `Text("NodeDesk")`，默认尺寸 1280×820。
- [ ] 验证：`$BUILD` 输出 `BUILD SUCCEEDED`。
- [ ] 提交：`chore: scaffold NodeDesk project`

### Task 2：真实样本

**文件：** `NodeDeskTests/Fixtures/home.html`、`category-tech.html`、`post-multipage.html`、`README.md`

- [ ] 执行者用浏览器窗格（未登录状态）打开 www.nodeseek.com，在页面里 `fetch` 以下三页的原始 HTML：`/`、`/categories/tech`、一个至少 3 页评论的帖子的第 2 页。
- [ ] 裁剪：
  - 列表页保留 `<head>` 和 `temp-script`、前 5 个 `li.post-list-item`（含置顶）、轮播 `ul.topic-carousel-panel`、分页条，删掉统计脚本和其它外链脚本；
  - 帖子页保留 `temp-script` 和全部 `.content-item`。
  - 未登录页面里没有个人信息，公开用户名和帖子内容照原样保留。
- [ ] `README.md` 记下每个文件的抓取日期和来源 URL。
- [ ] 另外手写三个边界样本：
  - `feed-empty.html`：有 `ul.post-list`（无条目）和合法的 `temp-script`（从 home.html 复制），这是合法的空页面；
  - `item-changed.html`：容器和 `temp-script` 都在，但条目里没有 `.post-title a` 和 `.info-author`，应抛 `STRUCTURE`；
  - `structure-changed.html`：普通 HTML，没有 `post-list`，也没有 `temp-script`；
  - `post-xss.html`：一层正文里放 `<script>`、`<img onerror>`、`<iframe>`、`<form>`、`<style>`、`<a href="javascript:">`、`<base>`、`<meta http-equiv=refresh>`、`style="position:fixed"`。
- [ ] 提交：`test: add page fixtures`

### Task 3：模型（先写测试）

**文件：** `NodeDesk/Site/Models.swift`、`NodeDeskTests/ModelDecodingTests.swift`、`NodeDeskTests/Fixtures/api/*.json`

- [ ] 模型全部是 `Decodable, Sendable, Hashable`，字段按第 0 节：
  - 讨论流：`FeedItem{postId, title, authorUid, authorName, views, comments, lastCommenter?, lastActiveISO?, lastActiveText, categoryKey, categoryName, isPinned, isAward}`、`FeedPage{items, currentPage, maxPage, config: SiteConfig?}`；
  - 站点配置：`SiteConfig{pageType?, user: CurrentUser?, allCategory: [Category]?, commmentPerPage?}`、`Category{key, cn_text, adminOnly?}`、`CurrentUser{member_id, member_name}`；
  - 帖子：`PostPage{postId, title, category, categoryWord, page, pageCount, perPage, views, locked, op: PostOp, comments: [Comment], user: CurrentUser?}`、`Comment{commentId, floor, pinned, hot, poster: Poster, createdISO?, createdText, markdown, html, upvotes, likes, blocked}`、`Poster{uid, name, avatar, isOp, isMe}`；
  - 通知与私信：`UnreadCounts`（自定义 `init(from:)`，缺字段按 0，`all` 缺省为三者之和）、`UnreadEnvelope`、`NotificationItem`、`NotificationList`（`data` 缺省为空数组）、`ConversationSummary`、`ConversationList`、`Message`、`ConversationHistory`；
  - 写操作：`ActionResult{success, message?}`；
  - HTTP 层：`HTTPRaw{status, retryAfter?, challenge, loginRequired, text}`。
- [ ] `created_at` 先存成字符串，显示时用 `ISO8601DateFormatter`；解析失败就显示原文。
- [ ] 样例 JSON 按第 0 节手写，`Fixtures/api/` 下每个接口一份。Task 10 拿到真实响应后替换。
- [ ] 测试：
  - 每份样例都能解码；
  - `UnreadCounts` 缺字段时取默认值；
  - `data` / `msgArray` 缺失时得到空数组；
  - `success:false` 加 `message` 能解码成 `ActionResult`；
  - （Task 7）HTTP 200 + `success:false` + 无列表字段的读接口响应抛错，不会变成空列表或 0 未读。
- [ ] `$TEST` 先失败再通过。提交：`feat: add site models`

### Task 4：页面脚本（先写测试）

**文件：** `NodeDesk/Resources/nodedesk.js`、`NodeDeskTests/TestSupport/JSRunner.swift`、`ParserTests.swift`、`SanitizeTests.swift`、`SafeURLTests.swift`

- [ ] `JSRunner`：
  - 使用 `nonPersistent` 存储，用 `loadHTMLString("<html></html>", baseURL: https://www.nodeseek.com/)` 起页，`.defaultClient` 世界注入 `nodedesk.js`；
  - `call<T: Decodable>(_ body: String, args:)` 加 10 秒超时，JS 异常转成 Swift 错误并带上 message。
- [ ] 先写失败测试：
  - **ParserTests**（用真实样本）：
    - `home.html` 解析出的条数等于样本里非轮播 `li` 的条数；置顶排在最前；
    - 第一条的 `postId/title/authorUid/views/comments/categoryKey/lastActiveISO` 与样本完全一致（具体值写进断言）；
    - `maxPage` 正确；`config.allCategory` 不为空；
    - `category-tech.html` 的 `categoryKey` 都是 `tech`；
    - `post-multipage.html` 的 `page/pageCount/perPage/postId` 正确，每层 `html` 都不为空，且等于对应 `article.post-content` 清洗后的结果；
    - `feed-empty.html` 返回空列表，不报错；`item-changed.html` 抛 `STRUCTURE`；
    - `structure-changed.html` 交给 `parseFeed` 和 `parsePost` 都抛 `STRUCTURE`；
    - `parsePost(html, expectedPostId)` 帖子 id 对不上时抛 `STRUCTURE`；
    - 某层未屏蔽（`blocked == false`）却找不到正文时，抛 `STRUCTURE`。
  - **SanitizeTests**：`post-xss.html` 清洗后不含 `script/iframe/form/style/base/meta/object/embed`，不含任何 `on*` 和 `style` 属性，不含 `javascript:` / `data:`（`data:image/` 除外）链接；保留 `p, a[href], img[src], pre, code, blockquote, ul, ol, li, table` 系列、`h1-h6, strong, em, del, br, hr, span, div` 这些标签。
  - **SafeURLTests**：`safeURL` 接受 `/`、`/post-1-2`、`/api/notification/unread-count`、`/categories/tech?sortBy=postTime`；拒绝 `//evil.com`、`/\evil.com`、`\\evil.com`、`https://evil.com`、`/a\u0000b`、空串、`post-1`。
- [ ] 实现 `nodedesk.js`：

```js
(() => {
  const ORIGIN = 'https://www.nodeseek.com';
  const fail = (code) => { throw new Error(code); };

  function safeURL(path) {
    if (typeof path !== 'string' || !/^\/(?!\/)/.test(path) || /[\\\x00-\x1f\x7f]/.test(path)) fail('BAD_PATH');
    const url = new URL(path, ORIGIN);
    if (url.origin !== ORIGIN) fail('BAD_PATH');
    return url.href;
  }

  const decodeConfig = (html) => {
    const m = /<script id="temp-script" type="application\/json">([^<]+)<\/script>/.exec(html);
    if (!m) return null;
    const bytes = Uint8Array.from(atob(m[1].trim()), c => c.charCodeAt(0));
    return JSON.parse(new TextDecoder().decode(bytes));
  };
  const num = (s) => parseInt(String(s ?? '').replace(/[^\d]/g, ''), 10) || 0;

  const ALLOWED = new Set(['P','A','IMG','PRE','CODE','BLOCKQUOTE','UL','OL','LI','TABLE','THEAD','TBODY','TR','TH','TD',
    'H1','H2','H3','H4','H5','H6','STRONG','EM','B','I','DEL','S','BR','HR','SPAN','DIV','SUP','SUB','DETAILS','SUMMARY','VIDEO','SOURCE']);
  const DROP = new Set(['SCRIPT','STYLE','IFRAME','FRAME','OBJECT','EMBED','FORM','INPUT','BUTTON','TEXTAREA','SELECT','BASE','META','LINK','SVG','MATH','TEMPLATE','NOSCRIPT']);
  const ATTRS = { A: ['href','title'], IMG: ['src','alt','title','width','height','class'], VIDEO: ['src','controls','poster'],
    SOURCE: ['src','type'], TD: ['colspan','rowspan'], TH: ['colspan','rowspan'], CODE: ['class'], PRE: ['class'], SPAN: ['class'], DIV: ['class'] };
  const okURL = (v, isImg) => {
    try { const u = new URL(v, ORIGIN); return u.protocol === 'https:' || u.protocol === 'http:' || (isImg && /^data:image\//.test(v)); }
    catch { return false; }
  };
  function sanitize(root) {
    for (const el of [...root.querySelectorAll('*')]) {
      if (!el.isConnected) continue;
      if (DROP.has(el.tagName)) { el.remove(); continue; }
      if (!ALLOWED.has(el.tagName)) { el.replaceWith(...el.childNodes); continue; }
      const keep = ATTRS[el.tagName] || [];
      for (const a of [...el.attributes]) {
        const name = a.name.toLowerCase();
        if (!keep.includes(name)) { el.removeAttribute(a.name); continue; }
        if ((name === 'href' || name === 'src' || name === 'poster') && !okURL(a.value, el.tagName !== 'A')) el.removeAttribute(a.name);
        if (name === 'class') el.setAttribute('class', a.value.split(/\s+/).filter(c => /^[\w-]{1,40}$/.test(c)).join(' '));
      }
    }
    return root.innerHTML;
  }

  function parseFeed(html) {
    const doc = new DOMParser().parseFromString(html, 'text/html');
    const lists = doc.querySelectorAll('ul.post-list:not(.topic-carousel-panel)');
    const config = decodeConfig(html);
    if (!lists.length || !config) fail('STRUCTURE');
    const seen = new Set(), pinned = [], normal = [];
    lists.forEach(ul => ul.querySelectorAll(':scope > li.post-list-item').forEach(li => {
      const a = li.querySelector('.post-title a[href^="/post-"]');
      const id = /\/post-(\d+)-/.exec(a?.getAttribute('href') || '')?.[1];
      const author = li.querySelector('.info-author a');
      if (!id || !author) fail('STRUCTURE'); // 有条目但关键结构变了，不能静默变成空列表
      if (seen.has(id)) return; seen.add(id);
      const cat = li.querySelector('a.post-category');
      const time = li.querySelector('.info-last-comment-time time');
      const title = li.querySelector('.post-title');
      const item = {
        postId: num(id), title: a.textContent.trim(),
        authorUid: num(/\/space\/(\d+)/.exec(author?.getAttribute('href') || '')?.[1] ?? li.querySelector('img[data-uid]')?.getAttribute('data-uid')),
        authorName: (author?.textContent || '').trim(),
        views: num(li.querySelector('.info-views span')?.textContent),
        comments: num(li.querySelector('.info-comments-count span')?.textContent),
        lastCommenter: li.querySelector('.info-last-commenter a')?.textContent.trim() || null,
        lastActiveISO: time?.getAttribute('datetime') || null,
        lastActiveText: (time?.textContent || '').trim(),
        categoryKey: /\/categories\/([^/?#]+)/.exec(cat?.getAttribute('href') || '')?.[1] || '',
        categoryName: (cat?.textContent || '').trim(),
        isPinned: !!title?.querySelector('[title="置顶"]'),
        isAward: !!title?.querySelector('[title="精华"], use[href="#diamonds"]'),
      };
      (item.isPinned ? pinned : normal).push(item);
    }));
    let maxPage = 1, currentPage = 1;
    doc.querySelectorAll('.nsk-pager .pager-pos').forEach(e => { maxPage = Math.max(maxPage, num(e.textContent)); });
    const cur = doc.querySelector('.nsk-pager .pager-cur'); if (cur) currentPage = num(cur.textContent) || 1;
    return { items: [...pinned, ...normal], currentPage, maxPage,
      config: { pageType: config.pageType ?? null, user: config.user ?? null, allCategory: config.allCategory ?? null, commmentPerPage: config.commmentPerPage ?? null } };
  }

  function parsePost(html, expectedPostId) {
    const cfg = decodeConfig(html);
    const p = cfg?.postData;
    if (!p || !Array.isArray(p.comments) || !p.op) fail('STRUCTURE');
    if (expectedPostId && p.postId !== expectedPostId) fail('STRUCTURE');
    const doc = new DOMParser().parseFromString(html, 'text/html');
    const byId = new Map();
    doc.querySelectorAll('.content-item[data-comment-id]').forEach(el => {
      const art = el.querySelector('article.post-content');
      if (art) byId.set(num(el.getAttribute('data-comment-id')), sanitize(art));
    });
    const comments = p.comments.map(c => {
      const body = byId.get(c.commentId);
      if (body === undefined && !c.blocked) fail('STRUCTURE');
      return {
        commentId: c.commentId, floor: c.floorIndex, pinned: !!c.pined, hot: !!c.hot,
        poster: { uid: c.poster.uid, name: c.poster.name, avatar: c.poster.avatar || `/avatar/${c.poster.uid}.png`,
                  isOp: !!c.poster.isOp, isMe: !!c.poster.isMe },
        createdISO: c.time?.createdDate || null, createdText: c.time?.createdDateRel || '',
        markdown: c.markdown || '', html: body ?? '', upvotes: c.upvoteCount || 0, likes: c.likeCount || 0, blocked: !!c.blocked,
      };
    });
    return { postId: p.postId, title: p.title, category: p.category, categoryWord: p.categoryWord,
      page: p.postPage || 1, pageCount: Math.max(1, p.postPageCount || 1), perPage: cfg.commmentPerPage || 10,
      views: num(p.views), locked: !!p.locked, op: { uid: p.op.uid, name: p.op.name }, comments, user: cfg.user ?? null };
  }

  const inflight = new Map();
  async function request(id, path, method = 'GET', body = null, headers = {}) {
   try {
    const url = safeURL(path);
    // mode same-origin：跨源跳转在发出目标请求前就失败（R3）
    const ctl = new AbortController(); inflight.set(id, ctl);
    const timer = setTimeout(() => ctl.abort(), 20000);
    const opts = { method, mode: 'same-origin', credentials: 'same-origin', cache: 'no-store', headers: { ...headers },
      redirect: method === 'GET' ? 'follow' : 'error', signal: ctl.signal };
    if (body != null) { opts.body = JSON.stringify(body); opts.headers['Content-Type'] = 'application/json'; }
    const res = await fetch(url, opts).finally(() => clearTimeout(timer));
    if (new URL(res.url).origin !== ORIGIN) fail('BAD_PATH');
    const text = await res.text();
    const usable = /class="post-list"|class="post-content"|id="temp-script"/.test(text) ||
      (res.headers.get('Content-Type') || '').includes('application/json');
    const challenge = !usable && (res.headers.get('cf-mitigated') === 'challenge' || /cf-chl|challenge-platform|Just a moment/i.test(text));
    return { status: res.status, retryAfter: res.headers.get('Retry-After'), challenge,
      loginRequired: text.includes('需要注册用户才能查看'), text };
   } finally { inflight.delete(id); }
  }

  globalThis.NodeDesk = { safeURL, request, parseFeed, parsePost,
    abort: (id) => inflight.get(id)?.abort(), abortAll: () => { inflight.forEach(c => c.abort()); inflight.clear(); },
    sanitizeHTML: (html) => sanitize(new DOMParser().parseFromString(html, 'text/html').body) };
})();
```

- [ ] `$TEST` 通过。提交：`feat: add page scripts with parsing, sanitizing and path checks`

### Task 5：SiteBridge

**文件：** `SiteError.swift`、`BridgeScripts.swift`、`PermitQueue.swift`、`SiteBridge.swift`、`PermitQueueTests.swift`

- [ ] `SiteError`：
  - 取值：`challenge, rateLimited(TimeInterval), notLoggedIn, http(Int), structureChanged, network(String), badPath, cancelled, bridgeUnavailable`；
  - 提供中文的 `LocalizedError` 说明；
  - JS 抛出的 `BAD_PATH` 映射为 `.badPath`，`STRUCTURE` 映射为 `.structureChanged`，`AbortError`/`TimeoutError` 映射为 `.network("请求超时")`；
  - Swift 的 `CancellationError` 映射为 `.cancelled`，界面不显示这种错误。
- [ ] `PermitQueue`（`@MainActor`，先写测试）：
  - `func acquire() async throws -> Permit`，`Permit.release()` 是幂等的；
  - 等待者存成 `[UUID: CheckedContinuation]`，加一个顺序数组；
  - 用 `withTaskCancellationHandler` 处理取消：如果在入队前就已取消，直接抛 `CancellationError`；排队期间被取消，就从队列移除并 resume 抛错；
  - `release()` 把许可交给下一个未取消的等待者，每个 continuation 只 resume 一次；
  - 测试四种情况：上限 2；第三个等待者在排队时被取消后，许可交给第四个；release 调两次不会多放许可；取消和 release 同时发生时不会重复 resume。
- [ ] `BridgeScripts`：
  - 常量 `http = "return JSON.stringify(await NodeDesk.request(id, path, method, body, headers));"`、`abort = "NodeDesk.abort(id)"`、`abortAll = "NodeDesk.abortAll()"`；
  - 常量 `parseFeed = "return JSON.stringify(NodeDesk.parseFeed(html));"`、`parsePost = "return JSON.stringify(NodeDesk.parsePost(html, postId));"`；
  - 常量 `probe = "return typeof NodeDesk === 'object';"`。
- [ ] `SiteBridge`（`@MainActor final class`，`ObservableObject`）：
  - **状态**：`enum State { case loading, ready, challenged(URL), failed(String) }`，加上 `navigationGeneration: Int`。
  - **网页视图**：`WKWebView` 使用 `.default()` 存储；`nodedesk.js` 作为 `WKUserScript` 在 `.atDocumentEnd`、仅主框架、`.defaultClient` 世界注入。
  - **启动**：`start()` 加载站点首页。导航开始时状态改为 `loading`，代次加一。
  - **完成**：`didFinish` 后执行 `probe`，返回 true 才进入 `ready`。
  - **导航失败**：`didFail` / `didFailProvisionalNavigation` 进入 `failed(原因)`，3 秒后自动重试一次。
  - **进程崩溃**：`webViewWebContentProcessDidTerminate` 时立即 `reload()`。
  - **导航限制**：只放行站点 origin 的顶层导航，其余 `.cancel`。站点内部跳转（如重定向到 `/signIn`）也在 origin 内，不受影响。
  - **`waitUntilReady(timeout: 20)`**：已是 `ready` 就直接返回；`failed` 时抛 `.bridgeUnavailable`；`challenged` 时等验证结束；超时抛 `.bridgeUnavailable`；支持取消。等待者用和 `PermitQueue` 相同的 continuation 写法。
  - **`func evaluate<T: Decodable>(_ script: String, args: [String: Any]) async throws -> T`**：先 `waitUntilReady`，再用 `callAsyncJavaScript(script, arguments:, in: nil, contentWorld: .defaultClient)`，返回值必须是 String，按 JSON 解码。`[String: Any]` 和 WebKit 返回的 `Any` 只在 MainActor 内处理。
  - **`func http(_ path: String, method: String = "GET", body: [String: Any]? = nil, headers: [String: String] = [:]) async throws -> HTTPRaw`**：
    - 先拿许可，用 `defer` 释放；
    - 执行 `BridgeScripts.http`，再按 `HTTPRaw` 处理：
      - `challenge` 为真：把 `path` 交给 `beginChallenge`，等它结束后重试一次；
      - `loginRequired` 为真：抛 `.notLoggedIn`；
      - 状态码 429：等待 `retryAfter` 秒（缺省 3，上限 30），再重试一次，仍是 429 就抛 `.rateLimited`；
      - 401/403：抛 `.notLoggedIn`；
      - 其它非 2xx：抛 `.http`。
  - **`page(_:)`、`json<T>(_:...)`**：基于 `http` 封装。`parseFeed(_ html:)` 和 `parsePost(_ html:, postId:)` 走 `evaluate`，两条路径分开。
  - **Cloudflare 验证**：
    - `beginChallenge(path)` 把状态设为 `challenged(站点 URL + path)`，然后让 `webView` 顶层导航到这个 URL。这样验证页就是网页视图当前显示的内容，用户在里面可以完成验证。
    - 状态为 `challenged` 期间，新请求在 `waitUntilReady` 里排队。
    - 每次 `didFinish` 都用 `BridgeScripts`（常量）检查当前页面 HTML 里有没有 `nsk-body`、`post-list` 或 `post-content`。有就说明已通过：重新执行 `probe`，回到 `ready`，唤醒等待者。
    - 用户关闭验证窗口而没有通过时，唤醒等待者并抛 `.challenge`。
  - **`resetForNewSession()`**：先 `stopLoading`，让所有等待者抛 `.cancelled`，再重新 `start()`。
- [ ] `$BUILD` 和 `$TEST` 通过。提交：`feat: add SiteBridge with state machine and permit queue`

### Task 6：ResponseCache（先写测试）

**文件：** `ResponseCache.swift`、`ResponseCacheTests.swift`

- [ ] 类定义：`@MainActor final class ResponseCache`，`init(capacity: 60, ttl: 45, now: () -> Date)`。
- [ ] 每个条目记录 `value`、`storedAt`、`generation`。每个在途请求记录 `task` 和发起时的 `generation`。
- [ ] `value<T: Sendable>(_ key: String, force: Bool = false, load: @MainActor () async throws -> T) async throws -> T`：
  - 先读出当前的全局 `generation`（以下称 `g`）；
  - `force == false`：有未过期的条目就直接返回；有同 key、同 `g` 的在途请求就等它的结果；
  - `force == true`：不读缓存，也不复用在途请求，自己发起新请求，并替换在途记录；
  - 请求完成时，只有 `g` 仍是当前代次、并且在途记录仍是自己，才写入缓存并移除在途记录；否则只把结果返回给调用方，不写缓存，也不动别人的在途记录；
  - 请求失败时，不写缓存，移除自己的在途记录。
- [ ] `invalidate(where: (String) -> Bool)`：删除匹配的条目和在途记录，全局 `generation` 加一。`invalidateAll()` 同理。
- [ ] 测试：
  - TTL 内只加载一次，过期后重新加载；
  - 两个调用方并发请求同一个 key，只加载一次；
  - `force` 会绕过缓存和在途请求；
  - LRU 淘汰最久未用的条目；
  - 失败后下次会重新加载；
  - **旧请求不能写回**：读取开始 → `invalidate` → 读取完成，之后再读必须重新加载；
  - **旧请求不能删掉新的在途记录**：旧请求晚完成时，新请求的在途记录仍然在。
- [ ] `$TEST` 通过。提交：`feat: add response cache with generation-based invalidation`

### Task 7：SiteClient（先写测试）

**文件：** `SiteClient.swift`、`SiteClientTests.swift`

- [ ] `@MainActor final class SiteClient`，依赖 `SiteTransport` 协议：`http`、`parseFeed`、`parsePost` 三个方法。`SiteBridge` 实现这个协议，测试时换成假实现。
- [ ] `feedPath(category:sort:page:)`：
  - `category` 只接受 `all`、`award` 或匹配 `^[a-z0-9-]{1,32}$` 的 key，其余抛 `.badPath`；
  - 路径规则：
    - `all` → `/`，或 `/page-N`；
    - `award` → `/award`，或 `/award/page-N`；
    - 其它 key → `/categories/{key}`，或 `/categories/{key}/page-N`；
  - 按发布时间排序时，路径后加 `?sortBy=postTime`。
- [ ] 缓存 key 规则：
  - 讨论流 `feed:{cat}:{sort}:{page}`；
  - 帖子 `post:{id}:{page}`；
  - 未读数 `unread`；
  - 通知列表 `notif:reply`、`notif:atMe`；
  - 私信会话列表 `dm:list`，单个对话 `dm:with:{uid}`。
- [ ] 写操作成功后失效哪些缓存（写成 `static func invalidation(for: WriteAction) -> (String) -> Bool`，单独测试）：

| 写操作 | 失效 |
|---|---|
| 回复帖子 id | `post:{id}:*`、`feed:*`、`notif:*`、`unread` |
| 标记通知已读 | `notif:{kind}`、`unread` |
| 全部已读 | 同上 |
| 发私信给 uid | `dm:with:{uid}`、`dm:list` |
| 私信已读 | `dm:with:{uid}`、`dm:list`、`unread` |

- [ ] 接口：
  - 读：`feed`、`post(id:page:force:)`、`unreadCount()`、`replies()`、`mentions()`、`conversations()`、`conversation(with:)`、`prefetch(postId:)`、`refreshConfig()`；
  - 写：`reply(postId:content:)`、`markViewed(_:ids:)`、`markAllViewed(_:)`、`sendMessage(to:content:)`、`markMessagesViewed(peer:ids:)`；
  - 收件箱的 GET 接口不缓存，直接请求，只有未读数按 TTL 缓存；
  - 写接口用 `csrf-token`，值为 16 位随机字母数字，用 `SystemRandomNumberGenerator` 生成；
  - **所有 JSON 接口（读和写）**先解码外层 `{success, message?}`：`success != true` 时抛 `.network(message ?? "操作失败")`，然后才解码载荷。默认值（空数组、未读 0）只用在 `success == true` 的响应上。
  - 写操作返回 `ActionResult`。
- [ ] 测试：
  - `feedPath` 覆盖 6 种组合和非法 key；
  - 失效表逐条测试；
  - 用假 transport 测试：回复成功后，再读该帖子会重新请求。
- [ ] `$TEST` 通过。提交：`feat: add SiteClient`

## Chunk 2：界面

### Task 8：AppModel 与窗口骨架

**文件：** `AppModel.swift`，修改 `NodeDeskApp.swift`

- [ ] `AppModel`（`@MainActor`，`ObservableObject`）：
  - 状态：`sessionID`、`bridge`、`client`、`user`、`categories`、`selection`、`unread`、`appearance`；
  - `categories` 取不到时用内置列表：daily 日常、tech 技术、info 情报、review 测评、trade 交易、carpool 拼车、promotion 推广、life 生活、dev Dev、photo-share 贴图、expose 曝光、sandbox 沙盒。
- [ ] 未读轮询：
  - 用一个 `Task` 循环，每 90 秒执行一次 `client.unreadCount()`；
  - App 失去焦点时取消，回到前台时重建并立即刷新一次；
  - 结果按 R1 规则核对 `sessionID` 后才更新。
- [ ] 隐藏网页视图的宿主：一个 1×1、`alphaValue = 0` 的 `NSViewRepresentable`，放在窗口内容的背景里。网页视图必须在视图树里，后台才能稳定运行。宿主在验证窗口里时会让出网页视图，见 Task 9。
- [ ] 窗口：`NavigationSplitView` 三栏，使用 `.preferredColorScheme`。菜单提供 ⌘R 刷新、登录 / 退出、关于；关于页写明「非官方第三方客户端」。
- [ ] 验证：`$BUILD` 通过；手动运行能看到空的三栏窗口。提交：`feat: app shell`

### Task 9：登录、退出、验证窗口

**文件：** `Login/WebSheet.swift`，修改 `AppModel.swift`

- [ ] **登录**：
  - 弹出 sheet，里面放一个可见的 `WKWebView`。它和隐藏网页视图用同一个 `.default()` 存储，打开 `https://www.nodeseek.com/signIn.html`。
  - 登录可能经过第三方验证码，所以这个窗口的导航不做 origin 限制。
  - 每次页面加载完成后调用 `client.refreshConfig()`，拿到 `user` 就关闭窗口，然后：换 `sessionID`、`cache.invalidateAll()`、`bridge.resetForNewSession()`。
- [ ] **验证窗口**：
  - `bridge.state` 变成 `challenged` 时弹出 sheet，把 `bridge.webView` 从隐藏宿主移到 sheet 里显示（同一个实例，cookie 不变）；
  - bridge 回到 `ready` 后自动关闭，并把网页视图放回隐藏宿主；
  - 用户手动关闭时调用 `bridge.cancelChallenge()`。
- [ ] **退出登录**，按以下顺序执行：
  1. 换 `sessionID`，停止轮询，把 `isSigningOut` 设为 true，期间禁用所有写操作按钮；
  2. 清空所有和账号有关的状态：`InboxModel.reset()`、`ReaderModel.reset()`、回复和私信草稿、`user = nil`、`unread = .zero`、`cache.invalidateAll()`；
  3. `await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: 所有 nodeseek.com 记录)`；
  4. `bridge.resetForNewSession()`，等它回到 `ready`，再把 `isSigningOut` 设回 false。
- [ ] 手动验证：
  - 登录后左下角显示用户名；
  - 打开一个私信对话，在加载过程中点退出，界面上不能再出现这个对话的任何内容；
  - 换一个账号登录，看到的是新账号的数据。
- [ ] 提交：`feat: login, logout and challenge sheet`

### Task 10：核实接口字段（收件箱开工前必须完成）

- [ ] 用户本人登录后，执行者在 bridge 网页视图里调用以下只读接口，记录响应：`unread-count`、`reply-to-me/list`、`at-me/list`、`message/list`、`message/with/{某个已有会话的 uid}`。要记录的内容：
  - 响应外层结构；
  - 每个字段的类型（数字还是字符串）；
  - `created_at` 的格式；
  - 列表是否分页（查看是否有 `page` 参数或 `hasMore` 字段）。
- [ ] 脱敏：把用户名替换成 `user1`、`user2`，私信正文替换成占位文字，保留字段类型和结构，存到 `Fixtures/api/`，覆盖 Task 3 的手写样例。
- [ ] 模型和测试有不一致的地方就修改，`$TEST` 通过。
- [ ] 写接口（回复、标记已读、私信发送）在这一步不调用，到 Task 12、13 由用户本人手动验证一次，同时核对 `csrf-token` 头是否被接受。如果站点要求固定值或和会话绑定，就改成从页面读取。
- [ ] 提交：`test: verify inbox API contracts with real responses`

### Task 11：侧栏与讨论流

**文件：** `SidebarView.swift`、`FeedModel.swift`、`FeedListView.swift`、`FeedModelTests.swift`

- [ ] `FeedModel` 依赖 `protocol FeedSource { func feed(category:sort:page:force:) async throws -> FeedPage }`，测试时注入一个可以控制完成顺序的假实现。
- [ ] 状态：`items`、`nextPage`（下一次加载的页码）、`maxPage`、`sort`（存到 `UserDefaults`）、`phase: idle/loading/loadingMore/failed(String)`、`loadToken`、`readMap`。`readMap` 记录每个帖子已读时的回复数，存到 `UserDefaults`，最多 1200 条，超出时淘汰最早的。
- [ ] `select(category:)` 和 `setSort(_:)`：`loadToken` 加一，取消旧任务，清空列表，加载第 1 页。
- [ ] `loadMore()`：
  - 只有 `nextPage <= maxPage` 且当前不在加载中才执行；
  - 结果按 `postId` 去重后追加；
  - 失败时 `nextPage` 保持不变，可以重试，不会跳过这一页。
- [ ] `refresh()`：用 `force` 重新加载第 1 页，成功后替换整个列表。
- [ ] 测试：
  - 快速切换频道时，旧频道晚到的结果会被丢弃；
  - 跨页的重复帖子只保留一条；
  - 加载失败后重试，请求的页码和失败那次相同；
  - 到了 `maxPage` 就不再请求下一页；
  - 刷新会替换整个列表。
- [ ] 侧栏：
  - 频道：全部讨论、精品推荐；
  - 版块：过滤掉 `adminOnly` 的版块；
  - 收件箱入口，显示未读总数；
  - 底部：用户头像（`AsyncImage`）、名字、深浅色切换、登录 / 退出。
- [ ] 列表：
  - 顶栏显示频道名和条数，加「回复 / 发布」排序切换和刷新按钮；
  - 每行：版块标签（不在当前版块时显示）、置顶 / 精华标签、相对时间、回复数（有新回复时显示 `+N`）、标题（最多 2 行，已读的变灰）、作者头像和名字、浏览数；
  - 最后一行出现时调用 `loadMore()`；
  - 鼠标悬停 250ms 后预取第一页；
  - 加载失败时保留已有内容，并显示错误和「重试」。
- [ ] 中栏宽度：`.navigationSplitViewColumnWidth(min: 320, ideal: 404, max: 560)`。
- [ ] 键盘：J/K 用 `.onKeyPress` 处理，焦点在文本输入框里时不响应。
- [ ] 验证：`$TEST` 通过；手动浏览三个版块，试两种排序和加载更多。提交：`feat: sidebar and feed list`

### Task 12：阅读模板与导航策略（先写测试）

**文件：** `ReaderHTML.swift`、`ReaderNavigationPolicy.swift`、`reader.css`、`ReaderHTMLTests.swift`、`ReaderNavigationPolicyTests.swift`

- [ ] `ReaderHTML.document(post:comments:dark:opOnly:)` 输出完整的 HTML 文档：
  - `<head>` 里放 CSP：`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data:; media-src https:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'">`；
  - 再放内联的 `reader.css`；
  - 正文部分：标题、楼主信息，然后逐层输出 `<section id="f{floor}">`。每层包含头像、名字、楼主标签、时间、`#楼层`、已清洗的正文，以及两个操作链接 `nodedesk://quote?floor=N`、`nodedesk://reply?floor=N`；
  - 所有文本字段（标题、名字、时间等）做 HTML 转义：`& < > " '`。
- [ ] `ReaderNavigationPolicy.decide(type: WKNavigationType, isMainFrame: Bool, url: URL, isInitialLoad: Bool, floors: Set<Int>) -> Decision`，`Decision` 有 `allow`、`cancel`、`action(ReaderAction)` 三种：
  - `isInitialLoad`（应用自己调用 `loadHTMLString` 那一次）→ `allow`；
  - 不是 `.linkActivated`，或者不是主框架 → `cancel`，不做任何事；
  - `nodedesk` scheme：host 只能是 `quote` 或 `reply`，`floor` 参数必须是整数且在 `floors` 里，满足就返回 `.action(.quote/.reply(floor))`，否则 `cancel`；
  - 站内帖子链接：scheme 是 `https`，host 是 `www.nodeseek.com` 或 `nodeseek.com`，没有端口，路径完全匹配 `^/post-(\d+)-(\d+)$`，片段是可选的数字 → `.action(.openPost(id, page, floor?))`；
  - 其它 `http` / `https` 链接 → `.action(.external(url))`；
  - 其余一律 `cancel`。
- [ ] `ReaderWebView` 的 `createWebViewWith`（`target=_blank`）：返回 nil，把 `navigationAction.navigationType` 原值和 `sourceFrame.isMainFrame` 交给 `decide`，不做任何改写。
- [ ] `ReaderNavigationPolicy` 另外提供 `route(_ url: URL) -> ReaderAction?`（站内帖子 / 外部 http(s) / nil），私信气泡通过 `.environment(\.openURL, OpenURLAction { … })` 复用它：nil 时返回 `.discarded`，其它 scheme 一律不打开。
- [ ] 测试：
  - 名字里的 `<b>` 被转义；
  - `opOnly` 只保留楼主的楼层；
  - CSP meta 存在；
  - `decide` 覆盖：初次加载、非用户触发、子框架、合法和非法的 quote（楼层不存在、不是整数、host 未知）、站内链接（含端口、错误 host、`http`、路径多一段）、外部链接、`javascript:` 和 `file:`。
- [ ] `reader.css`：
  - 浅色：背景 `#ffffff`，文字 `#111318`；深色：背景 `#16181e`，文字 `#eef0f5`；强调色分别为 `#2f5bea` 和 `#6e8efb`；
  - 正文 15px，行高 1.7；
  - 代码块用等宽字体，可以横向滚动；
  - 图片 `max-width: 100%`，表情图 `img.sticker` 高 88px。
- [ ] `$TEST` 通过。提交：`feat: reader template and navigation policy`

### Task 13：阅读区与回复框

**文件：** `ReaderWebView.swift`、`ReaderModel.swift`、`ReaderView.swift`、`ComposerView.swift`、`ReaderModelTests.swift`、`WebKitIntegrationTests.swift`

- [ ] `ReaderWebView`：
  - 配置：`websiteDataStore = .nonPersistent()`（和登录状态隔离，图片按公开资源加载）、`defaultWebpagePreferences.allowsContentJavaScript = false`；
  - 用 `loadHTMLString(html, baseURL: https://www.nodeseek.com/)` 加载；
  - 导航全部交给 `ReaderNavigationPolicy` 决定；
  - 滚动到指定楼层：在 `.defaultClient` 世界用 `callAsyncJavaScript("document.getElementById(id)?.scrollIntoView()", arguments: ["id": "f\(n)"], contentWorld: .defaultClient)`。页面 JS 被禁用时，应用自己注入的脚本仍然能执行，下面的集成测试负责验证这一点。
- [ ] `WebKitIntegrationTests`：
  - 页面 JS 确实被禁用：在 `post-xss.html` 未清洗的正文里放 `<script>document.title='pwn'</script>` 和 `<img src=x onerror="document.title='pwn'">`，加载后 `title` 不是 `pwn`；
  - 应用脚本能执行：`.defaultClient` 世界的脚本能读到 `f12` 元素，并完成滚动；
  - CSP 生效：测试用 `WKUserScript`（`.atDocumentStart`、`.defaultClient` 世界）监听 `securitypolicyviolation`，记录 `blockedURI`；模板正文放 `<img src="http://127.0.0.1:1/x">`，加载后断言记录里有这条 URL；
  - 每个测试超时 10 秒，使用非持久化存储。
- [ ] `ReaderModel` 依赖 `protocol PostSource`，测试时注入假实现：
  - 状态：`postId`、`perPage`（首次加载后才知道）、`pageCount`、`loadedPages: [Int: [Comment]]`、`nextPage`、`loadToken`、`opOnly`、`phase`；
  - `open(postId:floor:)`：`loadToken` 加一。如果给了楼层：已知 `perPage` 就算出所在页 `(floor-1)/perPage+1`；不知道就先加载第 1 页拿到 `perPage`，所在页不是第 1 页时再加载那一页；
  - 页面排序：评论按 `loadedPages` 的页码升序拼接，同一 `commentId` 只保留第一次出现的那条（置顶评论可能在多页重复出现）；
  - `loadNextPage()`：加载 `loadedPages` 之后第一个还没加载的页码；
  - `jumpToLastPage()`：加载 `pageCount`，中间没加载的页在界面上显示「第 x–y 页未加载，点击加载」；
  - 回复成功后用 `force` 刷新最后一页；
  - 切换帖子时，旧帖子晚到的结果被丢弃。
- [ ] `ReaderModelTests`：
  - 快速切换帖子时，旧结果被丢弃；
  - 给定楼层、`perPage` 不是 10 时，算出的页码正确；
  - 第 1 楼和最后一楼的边界；
  - 跳到末页后能列出中间缺的页；
  - 置顶评论重复出现时只保留一条；
  - 加载下一页失败后重试，请求的页码不变。
- [ ] `ReaderView`：
  - 工具栏：关闭、上一篇、下一篇、只看楼主、刷新、在浏览器打开；
  - 正文下方是原生按钮：加载下一页（显示已加载 x/y 页）、直达末页。
- [ ] `ComposerView`：
  - 用 `TextEditor` 输入，⌘Enter 发送；
  - 点「引用」时插入：`> @name [#N](https://www.nodeseek.com/post-{id}-{page}#N)`，下一行是引用片段（`> 片段`），再空一行；
  - 点「回复」时插入 `@name #N `；
  - 发送中禁用按钮；发送失败时保留内容并显示错误；
  - 草稿按 `postId` 存在内存里，退出登录时清空；
  - 帖子被锁定时显示「已锁定」，未登录时显示「登录后回复」。
- [ ] 验证：`$TEST` 通过。手动用用户本人账号读一个多页帖，跳到末页，引用回复一条，并确认 `csrf-token` 被接受。提交：`feat: reader and composer`

### Task 14：收件箱

**文件：** `InboxModel.swift`、`InboxListView.swift`、`ConversationView.swift`

- [ ] `InboxModel`：
  - 状态：`tab`、`replies`、`mentions`、`conversations`、`current: ConversationHistory?`、`loadToken`；
  - `reset()` 清空以上所有状态；
  - 所有结果都按 R1、R2 核对后才写入。
- [ ] 回复我的、@我：
  - 每行显示头像、「名字 回复了你 / 提到了你 #楼层」、帖子标题、时间，未读的加粗并带蓝点；
  - 点击后先在界面上标为已读，再调用接口；接口失败就恢复原状。然后在右栏打开帖子并定位到楼层；
  - 右上角有「全部已读」。
- [ ] 私信：
  - 会话列表；
  - 点开后右栏显示 `ConversationView`：
    - 聊天气泡，自己的靠右；
    - 内容用 `AttributedString(markdown:options: .inlineOnlyPreservingWhitespace)` 显示，解析失败就显示纯文本；
    - 对方发来的未读消息批量调用 `markMessagesViewed`；
    - 底部输入框，⌘Enter 发送；
    - 发送成功后用 `force` 重新拉取对话，并滚动到底部；发送失败时保留输入内容。
- [ ] 每次标记已读后刷新未读数。
- [ ] 手动验证：用户本人账号查看三类消息，发一条私信，用另一个账号退出再登录，旧数据不应残留。提交：`feat: inbox and direct messages`

### Task 15：收尾细节

- [ ] 三种外观模式（跟随系统、浅色、深色）切换后，阅读模板跟着重新渲染。
- [ ] 快捷键：⌘R 刷新，Esc 关闭阅读，J/K 在输入框获得焦点时不生效。
- [ ] 关于窗口的文案；App 图标先用占位图，不使用 NodeSeek 官方 logo。
- [ ] 提交：`feat: polish`

### Task 16：验收

- [ ] `$TEST` 全部通过。
- [ ] 手动清单：
  - 登录和退出（包括在私信加载中途退出）；
  - 三个版块和精品频道，两种排序，加载更多，失败后重试；
  - 多页帖子：翻页、跳到末页、补加载中间缺的页、只看楼主、上一篇和下一篇；
  - 回复一条；
  - 收件箱三类，以及发一条私信；
  - 深浅色和 J/K 切换；
  - 断网时的错误提示，以及网络恢复后自动重连；
  - 如果能遇到 Cloudflare 验证，完成验证后原来的请求会继续。
- [ ] 交给 codex 代码评审（review-gate，需 ≥ 8.0）。


## 附：第 2 轮方案评审（7.2，按 ≥7.0 通过）后补充的规则

以下各条优先于前文同一主题的描述，执行时一并遵守。

**R6 验证流程和导航状态分开（Task 5）。**
- 把状态机写成纯函数 `BridgeStateMachine`：`reduce(state, event) -> (state, [effect])`，`SiteBridge` 只负责执行 effect。
- 事件：`navStarted(gen)`、`navFinished(gen, isNormalPage)`、`navFailed(gen)`、`processTerminated`、`probeResult(gen, ok)`、`challengeDetected(path)`、`challengeCancelled`、`readyTimeout`。
- `phase` 和 `challenge: ChallengeFlow?` 是两个独立字段。验证进行期间，普通的导航开始和完成事件不会结束验证流程。
- 收到 `challengeDetected` 时：
  - 已有验证流程，就把这次请求合并进去，不再开第二个；
  - 否则把网页视图顶层导航到验证地址：HTML 路径用原路径；`/api/` 路径一律用 `/`，因为接口的验证页通过后可能只显示 JSON。
- 验证流程里，只有 `navFinished` 带回 `isNormalPage == true`（页面有 `nsk-body`、`post-list` 或 `post-content`）才算通过。通过后导航回 `/`，`probe` 成功再进入 `ready`。
- 进入 `ready` 后，对每个被合并进来的原请求重试一次。写请求不重试，直接抛 `.challenge`，由界面提示「验证已完成，请重新发送」。

**R7 导航代次绑定调用（Task 5）。**
- 每次 `evaluate` 都记下当时的导航代次，在途调用放进 `[UUID: Continuation]`。
- 发生 `navStarted`、`navFailed` 或 `processTerminated` 时，把旧代次的所有在途调用都 resume 为 `.bridgeUnavailable`。之后旧调用即使返回结果也会被丢弃。
- 读请求遇到 `.bridgeUnavailable`，在网页视图恢复 `ready` 后重试一次；写请求不重试。

**R8 取消一路传到 fetch（Task 4–6）。**
- `http` 为每次请求生成一个 `id`。用 `withTaskCancellationHandler` 包住调用：取消时通过 `Task { @MainActor in }` 执行 `BridgeScripts.abort`；切回主线程后再检查这个请求是否还在途，已经结束就什么都不做。
- `ResponseCache` 给每个等待者单独一个 continuation：
  - 某个调用方被取消，只结束它自己的等待；
  - 最后一个等待者离开时，取消底层任务并移除在途记录。
- 测试：两个等待者中取消一个，另一个仍能拿到结果；两个都取消时，底层任务被取消。

**R9 退出登录期间关闭请求入口（Task 9）。**
- `SiteBridge` 加一个开关 `isAccepting`。退出的第一步是 `isAccepting = false`：
  - 新的 `http` 调用直接抛 `.cancelled`；
  - 排队等许可的请求全部 resume 为 `.cancelled`；
  - 执行 `abortAll` 中止在途的 fetch；
  - `stopLoading`。
- 未读轮询在 `isSigningOut` 期间不能重启。
- 网站数据删除完成、`resetForNewSession()` 回到 `ready` 后，才把 `isAccepting` 设回 true，并换新的 `sessionID`。
- 请求在三个时点核对会话：发出前、重试前、发布结果前。已经发出的写请求不跨会话重试。

**R10 刷新也换代次（Task 11、13）。**
- `refresh()`、回复成功后的强制刷新，都要让 `loadToken` 加一。
- `ReaderModel` 给每一页记一个请求版本号 `pageVersion[page]`，晚到的旧版本结果丢弃。
- 测试：旧的 `loadMore` 在刷新之后才完成；旧的页面读取在回复后的强制请求之后才完成。

**R11 回复后的分页（Task 13）。**
- 回复成功后，先用 `force` 重新加载当前已知的末页。
- 如果返回的 `pageCount` 比原来大，就继续加载新的末页，并滚动到最后一层。
- 测试：原末页刚好满 `perPage` 条时回复，新回复出现在下一页。

**R12 Swift 6 隔离（全局）。**
- `SiteTransport`、`FeedSource`、`PostSource` 以及测试用的假实现都标 `@MainActor`。
- `[String: Any]` 和 WebKit 返回的 `Any` 不跨出 MainActor。
- `project.yml` 固定 `SWIFT_VERSION: "6.0"`，开启 `SWIFT_STRICT_CONCURRENCY: complete`。每个任务都要求 `$BUILD` 没有并发相关警告。

**R13 生产 bridge 的可测试性（Task 5、9）。**
- `BridgeStateMachineTests` 用确定的事件序列覆盖以下情况：
  - 验证成功；
  - 用户取消验证；
  - 等待 ready 超时；
  - 两个请求同时触发验证，只走一次流程，两个都重试；
  - 接口请求触发的验证，验证地址用 `/`；
  - 导航失败后重试，以及网页进程崩溃；
  - 旧代次的回调被丢弃；
  - 退出期间请求被拒。
- `WebKitIntegrationTests` 加一项：用 `nonPersistent` 存储和本地 `loadHTMLString` 页面，验证网页视图从隐藏宿主移到 sheet 再移回来以后，`evaluate` 仍然可用。

**已知限制（shortcut）。** 同源跳转、跨源跳转这些情况，离线测试没法模拟真实的 https 站点，所以只在 Task 16 手动核对。如果以后出现相关问题，就加一个本地 https 测试服务器再补测。
