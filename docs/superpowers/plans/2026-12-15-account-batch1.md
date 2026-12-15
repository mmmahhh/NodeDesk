# 账户第一批：签到 / 进度与等级 / 账簿 / 关注粉丝 / 列表过滤 / 外链

**Goal:** 把 nodeseek-theme（MIT）账户菜单里的第一批功能做进 NodeDesk。
**Architecture:** 接口加在 `SiteClient`，账户页是新的详情页（`DetailItem.account`）+ `AccountModel`；列表过滤放在 `FeedModel`，用已有的 `ReadLog`。
**Tech Stack:** SwiftUI、Swift 6、Swift Testing，无新依赖。

接口来源：nodeseek-modern-board 2.1.4 源码（未在真实账号上验证，响应格式按脚本读法做宽松解码）。

## 1. 接口（SiteClient）

| 方法 | 请求 | 解码 |
|---|---|---|
| `checkIn(random:)` | `POST /api/attendance?random=true\|false`，无 body | `{success, message, gain?, current?}`；`success=false` 且 message 匹配 `/已.*签\|重复\|今天.*签\|请勿重复/` → 返回 `.alreadyDone`，不抛错；其他失败抛 `SiteError.network(message)` |
| `todayProgress()` | `GET /api/progress/today` | `postBonusCount/maxPostBonusCount/commentBonusCount/maxCommentBonusCount/freeLikeUsed/maxFreeLike`，不缓存 |
| `credit(page:)` | `GET /api/account/credit/page-N` | `data: [[delta, balance, reason, createdAt]]`，逐行宽松解码（数值可能是字符串），坏行跳过 |
| `stardust(uid:)` | `GET /api/stardust/list?member_id=UID` | 列表取 `records ?? data ?? list`；每条 `diff ?? amount ?? change ?? delta`、`result ?? balance`、`reason ?? memo ?? desc ?? type 映射`、`created_at` |
| `fans(_ kind: .follow/.fans)` | `GET /api/fans/follow` / `/api/fans/fans` | 列表取 `memberList ?? data ?? list`；`member_id, member_name, rank?, coin?, nPost?, nComment?, fans?` |

- 这几个读接口脚本不检查 `success`：新增 `decodeLenient`——有 `success:false` 才抛错，没有 `success` 字段也放行。已有接口仍走 `decodeAPI`，不改。
- 签到是写操作：走现有 `postJSON` 通道（带 csrf-token），新增 `WriteAction.checkIn(uid:)` → 失效 `user:<uid>:info`。写请求不自动重试（SiteBridge 已保证）。
- 账簿、流水、粉丝不缓存（用户主动打开才请求，数据随时变）。

## 2. 签到（账户菜单）

- `CheckInStore`：UserDefaults 里存 `[uid: "yyyy-MM-dd"]`，日期按北京时间（UTC+8）。成功或"已签到"都写入。
- `AppModel.checkIn(random:)`：会话号 + uid 核对，进行中不能重复点；成功后 `loadMyProfile()`（缓存已失效，会拿到新鸡腿数）；结果文字放在 `@Published checkInMessage`，菜单里显示。
- 菜单：今天已签 → 绿色"今日已签到"；否则"随机签到"（主按钮）和"固定 +5"两个按钮。
- 换账号 / 退出登录：清 `checkInMessage`；签到状态按 uid 存，不串号。

## 3. 账户页（新详情页）

- `DetailItem.account`，`AccountModel`（tab: 进度 / 鸡腿 / 星辰 / 关注粉丝），每次切 tab 或打开都重新请求，用 loadToken 丢弃过期结果，`reset()` 在登录/退出时调用。
- **进度**：`LevelProgress(coin:)` 纯函数：`level = floor(sqrt(coin/100))`，下一级门槛 `100×(level+1)²`，进度百分比；站点官方最高 Lv6，`level >= 6` 显示"已到最高等级"。显示大号 Lv、进度条、"距 Lv{n+1} 还差 X 鸡腿"，下面三行今日配额（发帖奖励、评论奖励、免费投喂）。
- **鸡腿**：账簿列表（原因、时间、±变动、余额），上一页 / 下一页。
- **星辰**：流水列表（原因、时间、±、余额）。只读，不做转账。
- **关注粉丝**：分段"我关注的 / 我的粉丝"，行点开 `openUser`。
- 菜单项：今日进度与等级、鸡腿与星辰账簿、关注与粉丝，分别打开对应 tab。

## 4. 列表过滤（藏已出 / 只看未读）

- `FeedModel` 新增 `hideSold`、`unreadOnly`（UserDefaults 持久化）和 `visibleItems(keeping postId: Int?)`：
  - 藏已出：标题匹配脚本的正则 `(?:^|[\s[【(（])(?:已出|已售|已收|已满|满了|已结|结束|已交易|出完了?|收到了?|出掉)(?:[\s\]】)）]|$)`，搜索结果里也生效。
  - 只看未读：ReadLog 有记录且没有新回复的隐藏；置顶不隐藏；搜索时不生效（和脚本一致）。
  - `keeping`：当前打开的帖子永远保留（打开即标已读，否则行会立刻消失、选中状态丢失）。
- 列表顶部排序条旁加两个切换按钮；副标题显示"已隐藏 N 条"。
- 全部被过滤但还有下一页：空状态里给"加载更多"按钮（否则无限滚动触发不到）。
- J / K 上下篇改用 `visibleItems`。

## 5. 外链（账户菜单）

官方邮箱 `https://seek.li/`、账号设置 `https://www.nodeseek.com/setting`、邀请好友 `https://www.nodeseek.com/invite`，用默认浏览器打开。

## 不做

签到榜、星辰转账（动资产）、自动签到、超限等级续算、热榜 / 抽奖 / 社区广场（第二批）。

## 测试（离线）

- `SiteClientTests`：用 FakeTransport 喂固定 JSON——签到成功 / 已签到 / 其他失败；签到失效 `user:uid:info`；账簿行解码（含字符串数字和坏行）；星辰和粉丝多种字段名；`decodeLenient` 无 success 放行、`success:false` 抛错。
- `LevelProgress`：1608 → Lv4，下一级 2500；0；6400 → 最高等级。
- `CheckInStore`：北京时间跨日（UTC 15:59 / 16:00）。
- `FeedModelTests`：藏已出正则命中 / 不误伤（"出售"不隐藏）；只看未读保留置顶、有新回复的和 keeping 的；搜索时不按已读过滤。
- `AccountModel`：过期结果被丢弃、reset 清空。
- 写操作（签到）只在用户自己账号上手动验证。

## 方案评审第 1 轮（7.5）后的修订

1. 分页：无限滚动改由**可见列表**最后一行触发；全部隐藏时空状态给"加载更多"。测试：尾部被过滤、整页被过滤。
2. "已签到"只认明确的完成提示：`已经?签到过|已签到|重复签到|请勿重复`，且消息含"未 / 失败 / 错误"时不算。反例测试："今天尚未签到"、"签到失败，请稍后重试"。
3. 签到不走 `postJSON`：专用方法直接调 `transport.http`（POST，带 csrf-token），自己分类 成功 / alreadyDone / 失败；成功和 alreadyDone 都失效 `user:<uid>:info`。
4. 等级：`min(floor(sqrt(coin/100)), 6)`；满级时进度条 100%、不显示"下一级"。测试 1608→4、3600→6、6400→6、8512→6。
5. 签到编排放进 `AccountModel.checkIn(random:uid:)`（可注入假源）：进行中忽略重复点击；`reset()`（换号/退出）后旧结果不写消息、不记完成；失败后可重试。用挂起的假源测这些。
