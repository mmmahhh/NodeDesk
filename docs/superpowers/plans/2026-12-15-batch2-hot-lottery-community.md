# 第二批：热门榜单 / 抽奖福利 / 社区广场

**Goal:** 把 nodeseek-modern-board 2.1.4（youbilin，MIT）的热门榜单、抽奖福利、社区广场做进 NodeDesk。
**来源:** 脚本源码中的 `Zd/eu/tu/Vo`（热门）、`nu/su/ru/iu/ou/au/Go/Cr/Jo`（抽奖）、`_p/Wl/Vl/Gl/oo`（社区）。不接第三方 `nsrule.bulo.top`。
**已实测（内置浏览器，未登录）:** `/providers` 有 170 个 `.nsk-providers .provider a[href=/space/uid][title] > img[src]`；`/friends` 有 27 个 `.nsk-friends .friends-container a[href][title] > img + p`。管理记录要登录，未实测。

## 1. 入口

侧栏"频道"加两项：热门榜单（flame）、抽奖福利（gift），复用帖子列表（虚拟频道 `hot` / `lottery`）。再加"社区广场"（`SidebarItem.community`，中间栏是独立视图）。`categoryName` 加对应中文名。

## 2. 热门榜单

- `HotRange`：6h / 24h / 3d / 7d / all，`UserDefaults` 持久化，默认 24h。
- 采样页（全站）：6h 回复 [1,2,3] 发布 [1,2]；24h [1,2,3,5,8] / [1,3,7,14]；3d [1,2,5,10] / [1,8,20,38]；7d [1,3,8,16] / [1,15,40,75]；all [1,3,8,18] / [1,25,65] 另加精品第 1 页。
- `SiteClient.hot(range:force:)`：逐对请求（每次 2 页，两对之间停 180ms），每页走已有 `feed()`（复用 `feed:` 缓存）。单页失败忽略；取消直接抛出；全部失败抛第一个错误。去重（同 id 取回复数 / 浏览数较大的），跳过置顶；分数按脚本公式 `HotScore.score(item, maxPostId, range, now)`（纯函数）；按时间窗过滤（无时间的保留）；按分数、回复数降序。结果缓存 `hot:<range>` 120 秒（`ResponseCache.value` 加可选 `ttl:` 参数，其他调用不变）。
- 列表：顶部用时间范围分段代替回复 / 发布；行首显示名次（前三名着色）；没有翻页。

## 3. 抽奖福利

- 标题判定 `Lottery.isLottery(title)`：照搬 5 组正则（排除讨论抽奖本身 → 明确抽奖 → 括号标签 → 排除脚本 / 插件类 → 其余含"抽奖 / 开奖"）。`Lottery.isEnded(item)`：帖子锁定或标题含"已开奖 / 已结束……"。
- 列表解析补 `isLocked`（标题区 `[title*="锁定"]` 或 lock 图标），`FeedItem.isLocked: Bool?`（旧数据和测试不受影响）。
- `SiteClient.lottery(sort:page:force:)`：搜索"抽奖"第 N 页；第 1 页再并发取全站第 1 页合并。各自失败忽略、都失败抛错。过滤置顶和非抽奖标题，去重；按发布时间（postTime）或最后活跃时间排序。maxPage 取搜索结果的。
- 列表：顶部保留回复 / 发布，加状态"进行中 / 已结束 / 全部"（默认进行中，持久化），在 `visibleItems` 里过滤；已结束的行加灰色"已结束"标签。藏已出在抽奖里不生效（和脚本一致），只看未读照常。

## 4. FeedModel 路由

- `FeedSource` 加 `hot(range:force:)`、`lottery(sort:page:force:)`。`load()`：有搜索词 → 普通搜索；`hot` → hot；`lottery` → lottery；其余不变。
- `setHotRange` / `lotteryStatus` 改变时：hot 重新加载，lottery 只重算可见列表。

## 5. 社区广场（只读）

`CommunityModel`（tab：管理记录 / 合作商家 / 友站 / 找人），loadToken 丢弃过期结果，登录 / 退出时 reset。

- **管理记录**：`GET /api/admin/ruling/page-N` → `{success, data, total}`；`success:false` 显示站点消息（多为未登录）。每条 `id, target_member_id/name, admin_member_id/name, post_id, floor_index, request(JSON 字符串), created_at?`。`Ruling.actions(request, categoryName:)` 把 request 翻译成标签（鸡腿、星辰、改标题、移动版块、阅读权限、锁定、推荐、隐藏、置顶、禁言），解析失败显示原文；含禁言 / 隐藏 / 锁定 / 扣分的标红。点人 → 用户主页；点"查看帖子" → 打开帖子（有楼层跳楼层）。分页：上一页 / 下一页，总页数 `min(100, ceil(total/20))`。
- **合作商家** / **友站**：取 `/providers`、`/friends` 页面，在 `nodedesk.js` 加 `parseLinks(html, kind)`（和 parseFeed 一样在隐藏网页视图里解析），返回 `{name, href, uid, image}`。缓存 120 秒。商家点开 → 用户主页（有 uid）；友站点开 → 默认浏览器（只放行 http/https）。
  - 图标只加载 nodeseek 自家域名（`*.nodeseek.com`）的；其他站点用首字母方块，不向第三方站点发请求。
- **找人**：输入用户名回车，`GET /api/account/find/<urlencoded>`，复用 `parseFans`（`memberList`）。用户名去空白、最多 32 字。点开 → 用户主页。

## 不做

热门的版块筛选和"按回复 / 浏览排序"模式、管理记录按 id 搜索和第三方检索服务、签到榜。

## 测试（离线）

- 热门：采样页表；分数公式（固定 now）；时间窗过滤；去重取大值、跳过置顶；单页失败忽略、全部失败抛错；第二次调用命中 120 秒缓存。
- 抽奖：正反例标题各一组（"抽奖送 3 台鸡"✓，"【福利】送 VPS"✓，"如何抽奖？"✗，"抽奖脚本更新"✗）；isEnded；合并去重、排序；搜索失败时只用全站页。
- FeedModel：hot / lottery 路由、搜索优先、状态过滤。
- 社区：ruling request 翻译（各字段 + 坏 JSON）；`parseLinks` 用手写的小 fixture 跑 JSRunner；找人路径编码；CommunityModel 过期结果丢弃。

## 方案评审第 1 轮（6.7）后的修订

1. **限流**：采样中任一页返回 `rateLimited`、`http(503)` 或 `challenge`，立即停止后续批次（不再发请求），用已拿到的页排名并照常缓存 120 秒；一页都没拿到就抛该错误。普通失败（如 404、结构变化）只跳过该页。测试：第 1 批出现 429 后总请求数 = 2；取消立即抛出且不再发请求。
2. **时间语义**：时间窗和脚本一样按"最后活跃时间"（`lastActiveISO`）过滤——热门看的是近期热度，旧帖有新回复算在窗内是预期行为；时间缺失或无法解析的保留。抽奖"按发布"排序用帖子 id 降序（脚本同），"按回复"用最后活跃时间。测试覆盖：窗口边界、缺失时间、无效时间、旧帖新回复。
3. **抽奖降级**：取消立即抛出（`async let` 随作用域取消）。搜索失败、只有全站页时：结果只来自全站页，`maxPage = 1`（不借用全站页数，也不再翻页），刷新即重试。双失败抛搜索的错误。测试：双失败、搜索单独失败、取消。
4. **缓存契约**：`hot(force: true)` 同时绕过聚合缓存和每页的 `feed:` 缓存。写后失效：`.reply`、`.newDiscussion` 也失效 `hot:` 前缀。测试：force 时页面请求重新发出、回复后 hot 失效、hot 120 秒内命中且普通键仍是 45 秒。
5. **社区路由**：`AppModel.refresh()` 在社区时只刷新 `CommunityModel`；J/K 只在帖子频道生效（社区和收件箱都忽略）。进入社区时只加载社区当前 tab。
6. **过滤空状态**："显示全部"同时把抽奖状态设为"全部"。有搜索词时一律按普通列表处理（`isHot` / `isLottery` 为 false，专用控件和抽奖状态过滤都不生效）。测试：抽奖频道里搜索时不按状态过滤。
7. **图标**：只加载 `https` 且主机是 `nodeseek.com` 或其子域的图片；用单次请求的 delegate 拦截重定向，目标主机不在白名单就中止，显示首字母方块。测试：伪装域名（`nodeseek.com.evil.io`、`evilnodeseek.com`）、http、相对路径都拒绝。
