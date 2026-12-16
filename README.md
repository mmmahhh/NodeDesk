# NodeDesk

NodeSeek 论坛的 macOS 原生客户端，用 SwiftUI 编写。

> **非官方第三方客户端，与 NodeSeek 官方无关。** 帖子内容版权归原作者和站点所有。本项目不使用 NodeSeek 官方 logo，App 图标为原创图形。

**[下载最新版本 DMG](https://github.com/mmmahhh/NodeDesk/releases/latest)**（macOS 14+，Apple 芯片和 Intel 通用）

![帖子列表和阅读页：楼层显示等级、注册天数和「管理记录」](docs/images/reader.png)

## 功能

- **帖子列表**：全部讨论、精品推荐、热门榜单、抽奖福利和各版块；排序、隐藏已出、只看未读；关键词和用户屏蔽
- **阅读**：楼层分页，点赞、投喂鸡腿、收藏，引用回复；帖子里的投票可直接投；楼层显示用户等级和注册天数，可查该用户的管理记录；导出为 Markdown
- **发帖和回复**：Markdown 编辑器和预览，草稿自动保存；粘贴图片上传到 NodeImage；发帖时创建投票
- **收件箱**：回复、@ 我、私信，未读提醒
- **社区广场**：站点管理记录、合作商家、友站、找人
- **⌘K 命令面板**：搜索帖子（拼音首字母也行）、版块、用户和命令；粘贴帖子链接直接打开（⌘L 也可以）
- **设置**：外观、通知、每日自动签到（默认关闭）、阅读字号、上传格式等

## 安装

需要 macOS 14 或更新版本，支持 Apple 芯片和 Intel 芯片的 Mac。

1. 到 [Releases](https://github.com/mmmahhh/NodeDesk/releases/latest) 下载 `NodeDesk-<版本>.dmg`，打开后把 NodeDesk 拖进「应用程序」。
2. 安装包只做了 ad-hoc 签名，没有经过 Apple 公证，所以第一次打开会被系统拦下。处理方法：
   - 先双击打开一次，看到提示后去「系统设置 → 隐私与安全性」，在页面下方点「仍要打开」；
   - 或者在终端执行：
     ```bash
     xattr -dr com.apple.quarantine /Applications/NodeDesk.app
     ```
3. 在 App 里点左下角的账户卡片登录。登录用的是站点自己的登录页。

![管理记录弹窗：查询该用户的全量管理日志（截图已打码）](docs/images/ruling.png)

## 隐私和第三方服务

- **登录状态**：保存在本机的 WebKit 数据里，只发往 `www.nodeseek.com`。
- **NodeImage 图床**：只在你粘贴或选择图片上传时，才把图片发给 NodeImage。API Key 存在系统钥匙串里。
- **管理记录查询**：只在你点开某层的「管理记录」时，才向第三方索引 `nsrule.bulo.top` 发一次查询，内容只有该用户的 UID。对方能看到你的 IP，请求里不带你的登录信息。
- 没有统计、埋点或崩溃上报。

## 从源码构建

需要 Xcode 16 或更新版本，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。项目没有第三方依赖。

```bash
xcodegen
open NodeDesk.xcodeproj
```

运行测试（离线，不连真实账号）：

```bash
xcodebuild -project NodeDesk.xcodeproj -scheme NodeDesk -destination platform=macOS test
```

打包 DMG，输出到 `build/NodeDesk-<版本>.dmg`：

```bash
scripts/make-dmg.sh
```

## 致谢

- 界面风格参考 [youbilin/nodeseek-theme](https://github.com/youbilin/nodeseek-theme)（MIT）
- 热门榜单、抽奖和部分账户接口的逻辑参考 youbilin 的 nodeseek-modern-board（MIT）

## 许可证

[MIT](LICENSE)
