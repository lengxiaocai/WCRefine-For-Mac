# WCRefine for Mac

Mac 微信增强工具。请根据芯片类型和微信构建号核对兼容版本。

安装器复制一份微信并载入本地动态库，原版 App 不被改写。

支持 Apple Silicon（arm64）和 Intel（x86_64）Mac，需要 macOS 12+。

> **非官方项目**：WCRefine 与腾讯、微信、Apple 均无隶属、授权或背书关系。「WeChat」「微信」「Mac」等名称仅用于说明兼容对象。本项目不包含、不分发微信安装包，也不提供绕过账号限制或解密聊天数据的能力。



## 兼容版本

已登记的构建：

- **4.1.15.55（270135）**：防撤回、撤回提示、消息屏蔽、退群监控、原始 ID、语音转发、复读、转发突破上限、圆角头像、当前会话置顶。
- **4.2.0.15（270351）**：防撤回、撤回提示、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、语音转发菜单、复读、多选突破 100 条、转发突破上限、朋友圈评论复读、圆角头像、当前会话置顶。把原消息原样转发出去仍只在 270135。
- **4.2.0.17（270353）**：防撤回、撤回提示、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、语音转发菜单、复读、圆角头像、当前会话置顶。朋友圈评论复读仍只在 270351。把原消息原样转发出去仍只在 270135。
- **4.2.0.51（270387）**：防撤回、撤回提示、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、语音转发菜单、复读、当前会话置顶。圆角头像和朋友圈评论复读这一版还没对上。把原消息原样转发出去仍只在 270135。
- **4.2.0.54（270390）**：防撤回、撤回灰字、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、语音转发菜单、复读、朋友圈评论复读、多选突破 100 条、禁用消息折叠、圆角头像、当前会话置顶。把原消息原样转发出去仍只在 270135。
- **4.2.0.80（270416，Intel/x86_64）**：防撤回、撤回提示、撤回文字通知、消息屏蔽、退群监控（灰字）、原始 ID、原始 ID 搜索、语音转发菜单、语音自动转文字、复读、表情保存本地、补全菜单图标、右键菜单解密、多选突破 100 条、转发突破上限、自动勾选合并、禁用消息折叠、圆角头像、当前会话置顶、禁用截图检测、自动更新拦截、消息解密（本地文件/剪贴板）、其他应用扩展、多开。朋友圈评论复读仅支持可见文字。
- **4.2.1（270604）**：防撤回、撤回灰字、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、语音转发菜单、复读、多选突破上限、禁用消息折叠、圆角头像、当前会话置顶、朋友圈评论复读（可见文字）。评论里的表情还没接上。把原消息原样转发出去仍只在 270135。
- **4.2.1.98（270690）**：防撤回、撤回灰字、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、原始 ID 搜索、语音转发菜单、复读、表情保存本地、消息解密、补全菜单图标、多选突破上限、转发突破上限、自动勾选合并、禁用消息折叠、圆角头像、当前会话置顶、朋友圈评论复读（可见文字）、公众号搜索防闪退、语音搜索防闪退、群名识别。评论里的表情还没接上。把原消息原样转发出去仍只在 270135。
- **4.2.1.99（270691）**：防撤回、撤回灰字、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、原始 ID 搜索、语音转发菜单、复读、表情保存本地、消息解密、补全菜单图标、多选突破上限、转发突破上限、自动勾选合并、禁用消息折叠、圆角头像、当前会话置顶、朋友圈评论复读（可见文字）、公众号搜索防闪退、语音搜索防闪退、群名识别。评论里的表情还没接上。把原消息原样转发出去仍只在 270135。
- **4.2.1.100（270692）**：防撤回、撤回灰字、撤回文字通知、消息屏蔽、退群监控、退群文字通知、原始 ID、原始 ID 搜索、语音转发菜单、复读、表情保存本地、消息解密、补全菜单图标、多选突破上限、转发突破上限、自动勾选合并、禁用消息折叠、圆角头像、当前会话置顶、朋友圈评论复读（可见文字）、公众号搜索防闪退、语音搜索防闪退、群名识别。评论里的表情还没接上。把原消息原样转发出去仍只在 270135。

Apple Silicon（arm64）支持 270135、270351、270353、270387、270390、270604、270690、270691 和 270692。Intel（x86_64）仅支持 4.2.0.80（270416）。

后台自动收款的适用范围更小。Apple Silicon 已登记 270390、270604、270690、270692，Intel 已登记 270416。270691 的收款功能保持关闭。

官方下载：[微信 Mac 4.2.1](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.1.dmg)（当前为 4.2.1.100 / 270692，仅适用于 Apple Silicon）。如需 4.2.1.98（270690）精确版本：[下载](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.1.98_270690.dmg)。Intel（x86_64）请使用 4.2.0.80（270416）安装包。

安装前可只读检查：

```bash
build/wcrefine-check --app /Applications/WeChat.app
```



## 主要功能

- **消息防止撤回**：对方撤回的私聊和群聊留在原会话，可显示提示和原文，可选择通知或转发通知。
- **原始账号查询**：右下角桌宠点击即可复制当前会话 ID。
- **语音转发**：语音气泡可以像文字一样可以自由转发。
- **消息屏蔽**：在 WCRefine → 启用消息屏蔽 里勾选「启用消息屏蔽」，用「选择联系人或群…」勾选要挡的人或群，取消勾选再点完成即可去掉其中一个人，也可以手填用户名。打开聊天后还能用「屏蔽当前会话」。「已屏蔽会话」里可以单独取消某个人，并为这个人单独选择文本、图片、语音等类型；不单独选就跟随「屏蔽类型」。一项都不勾表示全部类型。「显示屏蔽提示」打开后，被挡住的消息会在原会话变成一条灰字；关闭时直接丢弃，不留痕迹。自己发送的消息不受影响；屏蔽期间收到的消息不会在取消后补回。
- **消息复读** 支持文字、语音、图片、视频、文件、链接和表情。长按消息后选择菜单顶部的「复读」。
- **表情保存本地**：右键聊天中的表情包，点击「保存本地」即可导出原图或动图（默认开启）。
- **消息解密**：支持解密 WCRefine 手机版的普通加密文字、图片、视频与文件，可在聊天右键直接解密预览，也支持在菜单栏解密本地文件或剪贴板文字。
- **补全菜单图标**：为聊天右键菜单中缺失图标的原生条目（复制、多选、提醒、另存为、在访达中显示等）补齐微信内置图标，可独立开关。
- **多选突破 100 条** 默认关闭。支持 270351、270390、270416、270604、270690、270691 和 270692。开启后重新进入多选即可生效。
- **转发突破上限** 默认关闭。支持 270135、270351、270416、270690、270691 和 270692。开启后重新打开转发窗口，即可选择超过 9 个聊天。
- **自动勾选合并** 默认关闭。发送 2 张及以上图片或视频时，自动勾选「发送后合并展示照片」，可手动取消。支持 270416、270690、270691 和 270692。
- **原始 ID 搜索** 默认关闭。在搜索框输入至少 4 个字符的好友 `wxid` 或群 ID，即可搜索联系人与群聊。支持 270416、270690、270691 和 270692。
- **禁用消息折叠** 默认关闭。开启后重新进入会话即可查看长消息全文。支持 270390、270416、270604、270690、270691 和 270692。
- **朋友圈评论复读** 默认关闭。右键选择「复读」可将正文发到同一条朋友圈。270351 和 270390 支持附带评论表情，270416、270604、270690、270691 和 270692 仅支持可见文字。
- **圆角头像**：头像圆角从直角到纯圆可调。
- **退群监控**：有人退出或被移出时，聊天里出现灰字；可选发送文字通知。
- **禁用截图检测**：普通截图可以截到微信主窗口，防止使用 AI 接管时获取不到窗口信息。
- **微信多开**：可生成独立沙盒的多开副本。

### 后台自动收款

登录微信后，在 WCRefine 的「自动领取红包」和「自动接收转账」子菜单中分别选择私聊或群聊。四个开关默认关闭，各自记录开启时间，只处理绑定账号在开启后收到的新消息。无需打开对应聊天。

- 旧版红包开关未绑定账号，升级后需要重新勾选。检测到换号会关闭这四个开关，并取消尚未提交的任务。已提交的请求无法撤销。
- 普通红包会先查询可领取状态。普通转账会核对付款人、收款人、金额、编号和有效期。群收款、AA、已屏蔽的消息及无法确认身份的消息会跳过。
- 私聊和群聊转账独立排队。等待超过 60 秒的消息会跳过。请求在 20 秒内没有收到确认时会让下一条继续处理，已提交的请求不会自动重发。
- 同一账号下，同一笔转账或同一个红包在不同会话中只排队一次。服务未就绪时按固定间隔检查，重复消息不会加快重试。提交前失败的消息在有效期内再次送达时可以重新排队。
- 菜单只勾选已经启用的项目。仅开启收款时，插件不会额外缓存会话列表和消息类型。切换账号后，其他已开启的功能仍按各自的设置工作。
- 队列和候补区都有容量上限。消息太多、时间无法判定、需要验证或网络异常时，请在微信中手动核对结果。

功能是否可用取决于当前构建；菜单中的不可用项会置灰。



## 隐私与本地数据

- 本工具不上传聊天内容，不包含分析、遥测或远程配置 SDK。
- 开启原文显示时，撤回正文只在微信进程内存中短暂保留，并按服务器消息 ID 限量缓存。
- 联系人名称缓存、消息屏蔽列表、开关、模板、目标会话和桌宠外观保存在微信副本自己的容器中。主副本与原版共享同一微信数据目录；多开副本使用独立容器。
- 「导出配置」会把 `WCRefineMac*` 偏好和已学习联系人名称写入用户选择的 plist 文件。
- 退群/复读/朋友圈评论复读模块可能写入 `~/Library/Logs/WCRefine/` 的本地诊断日志；日志不记录消息正文。
- 退出增强副本后，用管理器菜单「清理本地残留…」清理已经不用的日志、扩展和副本容器。删除主副本不会删除原版微信数据。

更完整的边界见 [`PRIVACY.md`](PRIVACY.md)。



## 环境要求

- Apple Silicon 或 Intel Mac
- macOS 12 或更高
- Xcode Command Line Tools（`xcrun clang++`、`codesign`、`ditto`）
- 从 `/Applications/WeChat.app` 或 `/Applications/微信.app` 读取原始微信副本

## 如何构建

```bash
make all
make dist
```

`make all` 生成：

- `build/WCRefine-for-Mac.app`
- `build/WCRefineMac.dylib`
- `build/wcrefine-check`

`make dist` 生成源码归档和通用（arm64 + x86_64）安装包，并输出 SHA-256 校验文件。为兼容既有 Apple Silicon 更新源，通用包文件名仍为 `macos-arm64.zip`，内容含 arm64 与 x86_64。

单架构调试可使用 `make ARCHS=arm64 all` 或 `make ARCHS=x86_64 all`。安装器会检查插件是否覆盖微信主程序的所有受支持架构。给通用版微信安装时，请用 `make all` 构建通用版插件。

## 如何使用

打开 `build/WCRefine-for-Mac.app`。第一次或还没有增强版时会看到说明，点「继续」后选择微信，再「生成增强版」。完成后先退出原版，再「启动」。

```bash
Installer/install.sh --app /Applications/WeChat.app --replace
Installer/launch.sh
```

### 如何多开

```bash
Installer/install.sh --multi 2
Installer/launch.sh ~/Applications/WCRefine-WeChat-2.app
```

多开副本会改写 `CFBundleIdentifier`，用于获得独立容器。

创建后建议先确认登录、视频、朋友圈和辅助进程均正常，再依赖该副本保存数据。管理器中的「删除副本」会先确认，再把副本移到废纸篓。如果副本还在运行，会请它自己退出，不会强制结束。副本移走之后会列出只属于它的容器和偏好，默认勾选，确认后才清理。

### 如何恢复

退出增强副本，把 `~/Applications/WCRefine-WeChat.app` 移到废纸篓。原版不受影响。然后打开管理器菜单里的「清理本地残留…」。它只列出已经不用的 WCRefine 文件，例如诊断日志、其他应用扩展，以及主副本留在微信容器里的 WCRefine 目录。原版微信的容器、缓存和整份偏好不会删除。和微信共用的偏好默认不勾选，勾上后也只去掉 `WCRefineMac` 开头的键。勾选的文件移到废纸篓，可以放回。正在使用的副本不会出现在列表里。「清理旧版本备份…」仍然只处理早期覆盖安装留下的完整副本。

## 安装器说明

安装器只修改用户指定的副本，不会改写 `/Applications/WeChat.app`：

1. 校验微信 bundle、arm64/x86_64 架构和可用版本配置。
2. 用 `ditto` 复制副本并写入本地 dylib 加载命令。
3. 保留沙盒和所需运行权限，并重签主程序与辅助组件。Intel 安装器会移除绑定原开发团队的应用标识、团队标识和钥匙串访问组。Apple Silicon 沿用上游的签名流程。
4. 对副本做 ad-hoc 签名和完整性校验。
5. 多开时改写 bundle id 和显示名。

视频和朋友圈依赖 `XPlayer`、`WeChatAppEx`、`WeChatHelper` 继承微信沙盒。安装器会核验已登记构建的 `wechat.dylib` 哈希与入口，校验失败时停止安装。

不要只替换 dylib 后手工重签主 App；请使用安装器重新生成副本。

### 截图权限异常排查

先区分两种不同的「截图权限」，处理方式不同：

1. **截图发黑 / AI 或截图工具抓不到微信窗口**：这是微信自身的防截图（`NSWindowSharingNone`），与 macOS 授权无关。保持 WCRefine 菜单里「禁用截图检测」开启即可（默认开启），无需动系统设置。
2. **系统弹窗提示无屏幕录制权限**：这才是 macOS 的 TCC 屏幕录制权限。增强版主副本用本地 ad-hoc 签名且与原版共用 `com.tencent.xinWeChat`，**每次覆盖安装 / 升级都会重新签名**，TCC 仍绑定旧签名的授权，于是出现「系统设置里已勾选但仍提示无权限」「删掉 App 重新添加才行，升级后又失效」的现象。单靠在系统设置里取消再勾选通常无效。

彻底解决要在**覆盖安装 / 升级之后**重置该 bundle id 的屏幕录制授权，再重新授权：

```bash
# 主副本
tccutil reset ScreenCapture com.tencent.xinWeChat
# 多开副本：换成对应 bundle id，例如
# tccutil reset ScreenCapture com.tencent.xinWeChat.WCRefineMulti2
```

然后**完全退出微信再重新打开**，首次启动会重新弹出授权请求，在系统设置里勾选即可。注意 `tccutil reset` 会清掉该 App 已有的屏幕录制授权，所以重置后必须重新勾选一次。若重置后弹窗不再出现，到「系统设置 → 隐私与安全性 → 屏幕录制」手动删除对应条目，重启微信后再重新添加。

## 社区与更新

- GitHub：<https://github.com/plumblossom26/WCRefine-For-Mac>
- Telegram 频道：<https://t.me/WCRefine>

## 贡献者

感谢每一位通过提交 PR、反馈 Issue、参与测试或提出改进方案帮助 WCRefine for Mac 变得更好的朋友！无论是代码提交、问题反馈还是复现排查，都是项目的重要贡献（图例：`🚧` 维护、`💻` 代码 / PR、`🐛` 问题反馈、`📓` 测试与复现）。

<!-- ALL-CONTRIBUTORS-LIST:START -->
<table>
  <tbody>
    <tr>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/plumblossom26"><img src="https://avatars.githubusercontent.com/u/107661514?v=4&s=100" width="80px;" alt="plumblossom26"/><br /><sub><b>梅花十三</b></sub></a><br /><a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26" title="维护">🚧</a> <a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26" title="代码">💻</a></td>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/MyLullaby"><img src="https://avatars.githubusercontent.com/u/16485609?v=4&s=100" width="80px;" alt="MyLullaby"/><br /><sub><b>Lullaby</b></sub></a><br /><a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging" title="Share 扩展打包修复">💻</a> <a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging" title="问题发现">🐛</a></td>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/Q8918297"><img src="https://avatars.githubusercontent.com/u/99681378?v=4&s=100" width="80px;" alt="Q8918297"/><br /><sub><b>平凡</b></sub></a><br /><a href="https://github.com/plumblossom26/WCRefine-For-Mac/pull/3" title="Intel 适配 PR">💻</a></td>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/gexiaosen"><img src="https://avatars.githubusercontent.com/u/38339412?v=4&s=100" width="80px;" alt="gexiaosen"/><br /><sub><b>Eason</b></sub></a><br /><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2" title="问题反馈">🐛</a></td>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/youngslim"><img src="https://avatars.githubusercontent.com/u/37982578?v=4&s=100" width="80px;" alt="youngslim"/><br /><sub><b>youngslim</b></sub></a><br /><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/1" title="问题反馈">🐛</a> <a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2" title="测试与排查">📓</a></td>
      <td align="center" valign="top" width="16.66%"><a href="https://github.com/Mio0o0o0o"><img src="https://avatars.githubusercontent.com/u/207887963?v=4&s=100" width="80px;" alt="Mio0o0o0o"/><br /><sub><b>Soso</b></sub></a><br /><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2" title="复现反馈">📓</a></td>
    </tr>
  </tbody>
</table>
<!-- ALL-CONTRIBUTORS-LIST:END -->

## 许可与边界

项目自有源码以 [`LICENSE`](LICENSE)（MIT）发布。第三方组件和商标边界见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

本项目修改的是用户本机微信副本，可能违反微信服务条款或影响账号安全。请在遵守当地法律和软件许可的前提下使用；作者不对账号限制、数据损坏或服务中断承担责任。
