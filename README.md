# WCRefine for Mac

**Mac 微信优化增强工具** · 复制一份微信载入本地动态库，原版 App 不被改写

[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?style=flat-square&logo=apple&logoColor=white)](#环境要求) [![arm64 / x86_64](https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-555555?style=flat-square)](#兼容版本) [![License MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-07C160?style=flat-square)](LICENSE) [![GitHub stars](https://img.shields.io/github/stars/plumblossom26/WCRefine-For-Mac?style=flat-square&color=07C160)](https://github.com/plumblossom26/WCRefine-For-Mac/stargazers) [![Telegram](https://img.shields.io/badge/Telegram-@WCRefine-26A5E4?style=flat-square&logo=telegram&logoColor=white)](https://t.me/WCRefine)

![WCRefine for Mac 功能示意](Resources/WCRefine-hero.png)

> **非官方项目**：WCRefine 与腾讯、微信、Apple 均无隶属、授权或背书关系。「WeChat」「微信」「Mac」等名称仅用于说明兼容对象。本项目不包含、不分发微信安装包，也不提供绕过账号限制或解密聊天数据的能力。

[主要功能](#主要功能) · [兼容版本](#兼容版本) · [安装与使用](#安装与使用) · [如何构建](#如何构建) · [常见问题](#常见问题) · [隐私与本地数据](#隐私与本地数据)

## 主要功能

### 消息增强

- **防撤回**：对方撤回的私聊与群聊消息留在原会话，可显示提示与原文，支持文字通知或转发通知。
- **消息屏蔽**：按联系人或群屏蔽文本、图片、语音等指定类型的消息，可为每个人单独设置；开启提示时显示灰字，关闭则直接丢弃。自己发送的消息不受影响，屏蔽期间的消息取消后不会补回。
- **消息复读**：长按消息选择「复读」，支持文字、语音、图片、视频、文件、链接和表情。
- **朋友圈评论复读**：右键「复读」，将评论发送到同一条朋友圈（默认关闭）。
- **退群监控**：有人退出或被移出时在会话中显示灰字，可选发送文字通知。

### 聊天效率

- **语音转发**：语音气泡可像文字一样自由转发。
- **表情保存本地**：右键聊天中的表情包，一键导出原图或动图（默认开启）。
- **消息解密**：解密 WCRefine 手机版的加密文字、图片、视频与文件，支持聊天右键预览、本地文件和剪贴板。
- **原始 ID 搜索**：输入至少 4 位好友 `wxid` 或群 ID，直接搜索联系人与群聊（默认关闭）。
- **多选突破 100 条**：多选消息不再受 100 条限制（默认关闭）。
- **转发突破上限**：转发时可选超过 9 个聊天（默认关闭）。
- **自动勾选合并**：发送 2 张及以上图片或视频时，自动勾选「发送后合并展示照片」（默认关闭）。
- **禁用消息折叠**：长消息直接显示全文（默认关闭）。

### 界面与系统

- **圆角头像**：头像圆角从直角到纯圆可调。
- **原始账号查询**：点击右下角桌宠复制当前会话 ID。
- **补全菜单图标**：为聊天右键菜单中缺失图标的原生条目补齐微信内置图标。
- **禁用截图检测**：普通截图可截到微信主窗口，便于 AI 接管或截图工具使用（默认开启）。
- **微信多开**：生成独立沙盒的多开副本。

### 后台自动收款

自动领取红包与自动接收转账，私聊和群聊独立开关，默认关闭。登录后在 WCRefine →「自动功能相关」中开启，无需打开对应聊天。

- 领取账号始终为当前登录账号；换号后旧绑定失效，旧版红包开关需重新勾选，已提交的请求无法撤销。
- 群聊红包与群聊转账各自独立支持「群聊生效范围」：可设为全部群聊生效、仅指定群聊生效或排除指定群聊，并支持弹窗多选/手填群 ID 与当前群聊快捷加入或移出。
- 可设置领取延迟（0–10000 毫秒，默认 300）与领取成功后的自动回复文本，留空关闭。
- 普通红包先查询可领取状态，普通转账会核对付款人、收款人、金额、编号与有效期；群收款、AA、已屏蔽或无法确认身份的消息会跳过。
- 同一账号下，同一红包或转账跨会话只排队一次。等待超过 60 秒的消息跳过；请求 20 秒无确认时让下一条继续，已提交的请求不会自动重发。
- 队列有容量上限，消息过多、时间无法判定、需要验证或网络异常时，请在微信中手动核对结果。

> 标记「默认关闭」的功能需在 WCRefine 菜单中手动开启。

## 兼容版本

| 微信版本          | 构建号        | 架构     |
| ------------- | ---------- | ------ |
| **4.2.2.12**  | **270860** | arm64 + x86_64 |
| 4.2.1.100     | 270692     | arm64 + x86_64 |
| 4.2.1.99      | 270691     | arm64  |
| 4.2.1.98      | 270690     | arm64  |
| 4.2.1.35      | 270627     | arm64 + x86_64 |
| 4.2.1         | 270604     | arm64  |
| 4.2.0.80      | 270416     | x86_64 |
| 4.2.0.54      | 270390     | arm64  |
| 4.2.0.51      | 270387     | arm64  |
| 4.2.0.17      | 270353     | arm64  |
| 4.2.0.15      | 270351     | arm64  |
| 4.1.15.55     | 270135     | arm64  |

各构建支持的功能略有差异，完整对照见 [兼容明细](COMPATIBILITY.md)。功能是否可用取决于当前构建，菜单中的不可用项会置灰。

后台自动收款适用构建更少：Apple Silicon 已登记 270390、270604、270690、270692、270627、270860，Intel 已登记 270416、270627、270692、270860；270691 的收款功能保持关闭。

**官方下载**

- Apple Silicon 与 Intel：[微信 Mac 4.2.2 官方通用安装包](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.2.dmg)（[精确版本 4.2.2.12 / 270860](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.2.12_270860.dmg)，arm64 + x86_64）
- Apple Silicon 与 Intel（4.2.1）：[微信 Mac 4.2.1 官方通用安装包](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.1.dmg)（4.2.1.100 / 270692，arm64 + x86_64）
- Apple Silicon（精确版本）：[微信 4.2.1.98（270690）](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.1.98_270690.dmg)
- Intel（x86_64）：推荐使用上述 4.2.2.12 或 4.2.1.100 通用安装包；仍兼容 4.2.0.80（270416）

安装前可只读检查：

```bash
build/wcrefine-check --app /Applications/WeChat.app
```

## 安装与使用

打开 `build/WCRefine-for-Mac.app`，点「继续」选择微信，再点「生成增强版」。完成后先退出原版微信，再点「启动」。

也可以用命令行：

```bash
Installer/install.sh --app /Applications/WeChat.app --replace
Installer/launch.sh
```

### 多开

```bash
Installer/install.sh --multi 2
Installer/launch.sh ~/Applications/WCRefine-WeChat-2.app
```

多开副本会改写 `CFBundleIdentifier` 以获得独立容器。创建后建议先确认登录、视频、朋友圈和辅助进程均正常，再依赖该副本保存数据。管理器中的「删除副本」会先确认，再将副本移到废纸篓；若副本仍在运行，会请它自行退出，不会强制结束。副本移走后会列出只属于它的容器和偏好，默认勾选，确认后才清理。

### 恢复原版

退出增强副本，把 `~/Applications/WCRefine-WeChat.app` 移到废纸篓，原版不受影响。然后打开管理器菜单里的「清理本地残留…」：它只列出已经不用的 WCRefine 文件，例如诊断日志、其他应用扩展，以及主副本留在微信容器里的 WCRefine 目录。原版微信的容器、缓存和整份偏好不会删除；与微信共用的偏好默认不勾选，勾上后也只去掉 `WCRefineMac` 开头的键。勾选的文件移到废纸篓，可以放回。正在使用的副本不会出现在列表里。「清理旧版本备份…」仍然只处理早期覆盖安装留下的完整副本。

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

## 安装器说明

安装器只修改用户指定的副本，不会改写 `/Applications/WeChat.app`：

1. 校验微信 bundle、arm64/x86_64 架构和可用版本配置。
2. 用 `ditto` 复制副本并写入本地 dylib 加载命令。
3. 保留沙盒和所需运行权限，并重签主程序与辅助组件。Intel 安装器会移除绑定原开发团队的应用标识、团队标识和钥匙串访问组。Apple Silicon 沿用上游的签名流程。
4. 对副本做 ad-hoc 签名和完整性校验。
5. 多开时改写 bundle id 和显示名。

视频和朋友圈依赖 `XPlayer`、`WeChatAppEx`、`WeChatHelper` 继承微信沙盒。安装器会核验已登记构建的 `wechat.dylib` 哈希与入口，校验失败时停止安装。

不要只替换 dylib 后手工重签主 App；请使用安装器重新生成副本。

## 常见问题

### 截图权限异常排查

先区分两种不同的「截图权限」：

1. **截图发黑 / AI 或截图工具抓不到微信窗口**：这是微信自身的防截图（`NSWindowSharingNone`），与 macOS 授权无关。保持 WCRefine 菜单里「禁用截图检测」开启即可（默认开启），无需改动系统设置。
2. **系统弹窗提示无屏幕录制权限**：这是 macOS 的 TCC 屏幕录制权限。增强版主副本使用本地 ad-hoc 签名且与原版共用 `com.tencent.xinWeChat`，**每次覆盖安装或升级都会重新签名**，TCC 仍绑定旧签名的授权，于是出现「系统设置里已勾选但仍提示无权限」「删掉 App 重新添加才行，升级后又失效」。单靠在系统设置里取消再勾选通常无效。

彻底解决要在**覆盖安装或升级之后**重置该 bundle id 的屏幕录制授权，再重新授权：

```bash
# 主副本
tccutil reset ScreenCapture com.tencent.xinWeChat
# 多开副本：换成对应 bundle id，例如
# tccutil reset ScreenCapture com.tencent.xinWeChat.WCRefineMulti2
```

然后**完全退出微信再重新打开**，首次启动会重新弹出授权请求，在系统设置里勾选即可。`tccutil reset` 会清掉该 App 已有的屏幕录制授权，所以重置后必须重新勾选一次。若重置后弹窗不再出现，到「系统设置 → 隐私与安全性 → 屏幕录制」手动删除对应条目，重启微信后再重新添加。

## 隐私与本地数据

- 本工具不上传聊天内容，不包含分析、遥测或远程配置 SDK。
- 开启原文显示时，撤回正文只在微信进程内存中短暂保留，并按服务器消息 ID 限量缓存。
- 联系人名称缓存、消息屏蔽列表、开关、模板、目标会话和桌宠外观保存在微信副本自己的容器中。主副本与原版共享同一微信数据目录；多开副本使用独立容器。
- 「导出配置」会把 `WCRefineMac*` 偏好和已学习联系人名称写入用户选择的 plist 文件。
- 退群/复读/朋友圈评论复读模块可能写入 `~/Library/Logs/WCRefine/` 的本地诊断日志；日志不记录消息正文。
- 退出增强副本后，用管理器菜单「清理本地残留…」清理已经不用的日志、扩展和副本容器。删除主副本不会删除原版微信数据。

更完整的边界见 [`PRIVACY.md`](PRIVACY.md)。

## 社区与更新

- GitHub：<https://github.com/plumblossom26/WCRefine-For-Mac>
- Telegram 频道：<https://t.me/WCRefine>
- 微信公众号：WCRefine

## 贡献者

感谢每一位通过提交 PR、反馈 Issue、参与测试或提出建议帮助 WCRefine for Mac 变得更好的朋友！

<table><tr><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/107661514?v=4&amp;s=100" alt="plumblossom26" data-type="Image"><p style="text-align:center"><strong>梅花十三</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26">维护</a> · <a href="https://github.com/plumblossom26/WCRefine-For-Mac/commits?author=plumblossom26">代码</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/99681378?v=4&amp;s=100" alt="Q8918297" data-type="Image"><p style="text-align:center"><strong>平凡</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/pull/3">代码 / PR</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/16485609?v=4&amp;s=100" alt="MyLullaby" data-type="Image"><p style="text-align:center"><strong>Lullaby</strong></p><p style="text-align:center"><a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging">代码 / PR</a> · <a href="https://github.com/MyLullaby/WCRefine-For-Mac/tree/fix/share-packaging">问题反馈</a></p></td></tr><tr><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/38339412?v=4&amp;s=100" alt="gexiaosen" data-type="Image"><p style="text-align:center"><strong>Eason</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">问题反馈</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/37982578?v=4&amp;s=100" alt="youngslim" data-type="Image"><p style="text-align:center"><strong>youngslim</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/1">问题反馈</a> · <a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">测试与复现</a></p></td><td style="vertical-align:top;text-align:center"><img width="40" height="40" style="width:40px;height:40px;object-fit:cover;border-radius:8px;" src="https://avatars.githubusercontent.com/u/207887963?v=4&amp;s=100" alt="Mio0o0o0o" data-type="Image"><p style="text-align:center"><strong>Soso</strong></p><p style="text-align:center"><a href="https://github.com/plumblossom26/WCRefine-For-Mac/issues/2">测试与复现</a></p></td></tr></table>

## 许可与边界

项目自有源码以 [`LICENSE`](LICENSE)（MITNC-1.0）发布。第三方组件和商标边界见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

本项目修改的是用户本机微信副本，可能违反微信服务条款或影响账号安全。请在遵守当地法律和软件许可的前提下使用；作者不对账号限制、数据损坏或服务中断承担责任。
