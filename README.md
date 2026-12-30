# WCRefine for Mac

**Mac 微信优化增强工具** · 复制一份微信载入本地动态库，原版 App 不被改写

[![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?style=flat-square&logo=apple&logoColor=white)](#环境要求) [![arm64 / x86_64](https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-555555?style=flat-square)](#兼容版本) [![License MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-07C160?style=flat-square)](LICENSE) [![GitHub stars](https://img.shields.io/github/stars/plumblossom26/WCRefine-For-Mac?style=flat-square&color=07C160)](https://github.com/plumblossom26/WCRefine-For-Mac/stargazers) [![Telegram](https://img.shields.io/badge/Telegram-@WCRefine-26A5E4?style=flat-square&logo=telegram&logoColor=white)](https://t.me/WCRefine)

![WCRefine for Mac 功能示意](Resources/WCRefine-hero.png)

> **非官方项目**：WCRefine 与腾讯、微信、Apple 均无隶属、授权或背书关系。「WeChat」「微信」「Mac」等名称仅用于说明兼容对象。本项目不包含、不分发微信安装包，也不提供绕过账号限制的能力；本地聊天记录解密仅用于查询当前账号在本机的数据，需要用户自行授权并遵守当地法律与软件许可。

[主要功能](#主要功能) · [兼容版本](#兼容版本) · [安装与使用](#安装与使用) · [如何构建](#如何构建) · [常见问题](#常见问题) · [隐私与本地数据](#隐私与本地数据)

## 会话簿与微信同步

在微信 4.2.1（270692）中，插件和[已安装的会话簿](Skills/WeChat/references/wechat-mac.md#会话簿与登录自启)默认自动连接。更新后需重启增强版微信和微信消息监听，再从「会话簿」打开管理台。两端账号必须一致。

- 会话列表优先显示微信置顶，再显示会话簿单独置顶，其余按微信的会话排序时间排列。列表时间显示最后一条消息的时间，草稿可能改变会话位置。折叠群聊、隐藏会话和仅有历史记录的会话保留在末尾，仍可搜索。会话簿只列出已收录的会话，不包含微信的公众号聚合入口。
- 会话列表的图钉表示置顶，实心为微信置顶，空心为会话簿单独置顶，悬停可查看说明。「紧凑」隐藏消息预览，保留图钉、未读数和待办数。未连接微信删除接口的会话，鼠标悬停时显示「同步微信删除记录」，触屏请从会话详情进入。
- 按 `/` 搜索会话，用上下方向键、Home、End 移动，回车打开。回复框中按 `⌘ ↵` 提交，与点击「发送」或「复制回复」相同。
- 打开有未读消息的会话时，自动向微信提交已读。若期间有新消息，保留微信未读数。
- 在「回复消息」或「审核回复」中点「发送」就会提交微信。引用以纯文字附上，合计最多 4000 个 UTF-8 字节。提交成功只表示微信接收了请求。仍可单独复制。
- 在这两个窗口点「添加附件」，也可拖入文件或粘贴截图。核对收件人和列表后，点「直发附件」将通过自己的微信机器人会话中转并发送给当前会话。另可点「手动分享…」或「发送到微信…」，在微信官方分享窗口选择收件人并确认。手动分享时当前会话仅作提示，分享窗口可能使用不同账号。每批最多 9 个非空文件，合计不超过 512 MiB，具体格式和限制由微信决定。附件与文字分开发送，分享附件不会提交正文、引用或改变审核状态。取消分享会保留本次选择，关闭回复窗口或刷新会清空附件。
- **会话详情 → 彻底删除聊天** 会立即请求删除本机微信的该会话和聊天记录，无二次确认。仅在 5 分钟内检测到微信删除记录、且会话已消失后，才清理会话簿设置、草稿和相应监听记录。可另选同时清除事项和总结。无法撤回对方收到的消息。
- **点击图片或引用图片** 时优先显示本地缓存。缺少原图时默认请求微信下载这一张，发送方未提供原图时请求普通大图。列表滚动不会触发下载。预览会在约 30 秒内自动更新，超时保留当前图片，可点「重新读取」。
- 已读、删除和原图下载仅适配 Apple Silicon。普通个人会话及数字群 ID 可用，文件传输助手和自己除外。未连接或接口不支持时，仍可使用本地已读、缓存预览、复制回复和手动删除同步。接口凭据及关闭方式见 [隐私说明](PRIVACY.md#local-conversation-console)。

### 聊天精华、素材与离线导出

在群聊或私聊里打开「会话详情 → 聊天精华与素材」，也可以在「生成总结」中选择会话后点「精华与素材」。选择截止日期，查看当天或截至当天的 7 天、30 天。按本机自然日计算，最多读取该时段最近 5000 条消息。超过上限时会标明，可调整截止日期分段查看。

- **发言精华**按发送者 ID 分组，同名成员用序号区分。每人最多展示三条，优先选取较长的正文、链接、文件和含建议或方案的发言。系统通知不参与排名。引用单独显示，引用原文不计入回复人的字数。
- **素材**可筛选图片、链接、文件、视频和语音。「图文」把同一人两分钟内连续发出的文字和图片放在一起，搜索命中一条时保留整组。分组只表示时间相近。
- **时间线**按日期展示本机可见记录。在精华或素材中点「上下文」会清除搜索和发言人筛选，定位到时间线中的原消息。

「复制文本」和「导出网页」包含当前筛选的所有页。离线 HTML 默认只含文字和附件信息。勾选「导出时嵌入本机图片」后，按顺序尝试前 50 条图片消息，图片合计上限 24 MiB。只读取本机缓存，缩略图、缺图及超限项会标注。语音、视频和文件原件不随网页导出。**导出文件为明文**，分享前请核对发言人、引用、链接和图片。

### 用 CLI 回复和分享附件

同一套功能可通过 `Tools/wechat_skill.py send` 调用，无需打开浏览器。需要已配置的本机会话簿和明确的微信会话 ID。默认只检查可用性，添加 `--execute` 才执行。

```bash
# 检查无人值守附件直发的本机配置，不联网、不发消息
python3 -B Tools/wechat_skill.py send --session "$SESSION" --direct --file ./图片.png

# 按顺序直发，核验每条发出记录，无需打开网页或选择收件人
python3 -B Tools/wechat_skill.py send --session "$SESSION" --direct --execute \
  --file ./图片.png --file ./说明.pdf --file ./演示.mp4

# 只检查附件和分享扩展
python3 -B Tools/wechat_skill.py send --session "$SESSION" --file ./说明.pdf --file ./图片.png

# 打开微信分享窗口，由操作者选择账号下的收件人并确认
python3 -B Tools/wechat_skill.py send --session "$SESSION" --file ./演示.mp4 --execute

# 文字直发，正文从标准输入读取，避免写入命令行历史
printf '%s' "$REPLY" | python3 -B Tools/wechat_skill.py send --session "$SESSION" --stdin --execute
```

文字直发使用已连接的 WCRefine 接口。手动分享需要 macOS 图形会话、现有 Swift 工具链和微信的「发送到微信」共享扩展。手动分享时 `--session` 用于会话核验与提示，无法强制指定分享窗口的收件人。脚本应检查 JSON 中的 `ready`（检查通过）、`submitted`（文字已提交）或 `shared`（分享扩展已完成）。这三者都不保证对方已收到。退出码 0 表示相应步骤成功，1 表示取消，2 表示参数错误或服务不可用，3 表示结果未知。结果未知或调用中断后先核对微信，避免重复发送。

**无人值守直发** 需要 Apple Silicon 上登录中的微信 270692、支持 `forwardmedia` 的插件、Python 的 `cryptography`、本机 `~/.weixin-bot-cli` 中唯一已登录的 iLink 机器人，以及当前账号中唯一的机器人会话。用 `doctor --deep` 查看插件能力。输入原始会话 ID，不能用昵称。默认只做本机检查，`ready` 不保证在线可用。直发失败不会弹出分享窗口。

每次执行会在自己的机器人会话留下随机校验码和附件。匹配本次校验码及机器人绑定用户后才把附件上传至微信。插件按指定会话转发，接收方只收到附件。图片和视频按扩展名识别，其余作为文件。微信可能限制类型、大小、消息数，或不提供可核对的附件内容。遇到错误整批停止，按 `items` 顺序检查每项状态。`pending` 表示尚未向目标提交，可能已中转。`unknown` 或 `submitted` 表示需要核对微信，不能自动重试。`recorded` 表示目标会话有新发出记录且已取得服务器消息 ID，不代表对方已读。中断或部分成功时不要整批重发。

## 会话簿客服中心

从「客服中心 → 客户档案」选择会话，开启「持续处理此会话的新消息」。默认没有任何会话开启。保持 Mac 唤醒、微信登录、消息监听运行，网页可关闭。监听恢复后会继续处理已入队的消息。系统在发现事件缺口或每天本机时间 00:05 后，按客户分批核对本机新增记录。可在「运行监控」点击「核对漏单」提前执行。补录只登记，不补发微信。若微信接口异常、历史核对失败或需人工介入，监听进程会尝试发出不含客户内容的本机通知，受 macOS 通知设置影响。休眠或离线期间无法保证及时响应或完整补录。

- 「仅记录」按发言人合并连续消息，默认等待 30 秒，按规则拆分明显不同的需求、变更和故障。切换客户默认项目时，已进入监听库的消息仍按原项目登记。「人工审核」另生成草稿。「深度处理」可只读检查绑定项目的 Git 文件名和提交记录。P0 故障及涉及报价、支付等风险的消息交人工处理。
- 「智能客服」需要对指定私聊单独授权固定问答。未关闭的 P0 或需人工处理工单会暂停该会话的自动答复。即使没有开启附件识别，系统也会核对同一轮有没有其他消息。只有新收到的独立文字精确命中时才可能自动发送，附带 `[AI]`。授权在重启后仍有效，关闭持续处理可撤销。观察到本方发言后保守暂停 15 分钟，包括自动答复回显。提交结果未知时不重发。请勿同时配对旧版助手。
- 语音卡片显示微信已有转写，可搜索、复制。点击「转文字」可在本机识别原音。无法访问原音时，可在播放或转写窗口选择与原消息匹配的本机音频（最多 6 MB、65 秒），确认后保存到本机会话簿，再点击「转文字」。导入音频会单独标注，识别结果请核对。
- 附件分析单独开启，使用本机图片 OCR、已下载视频最多三帧 OCR（不可用时尝试封面）、文档提取及微信已有转写及可选的本地 SenseVoice 或 Whisper 语音转写。未编辑的待确认工单可按附件文字补充类别和复现信息，附件结论需核对。识别失败需人工核对。附件结果、项目排查与单次授权的模型建议都在「AI 任务」查看。
- 「客户记忆」按会话和项目展示近期工单及运行环境。同一发言人在七天内重复反馈相同问题，或明确追问唯一的未完成故障时，系统可将消息追加到原工单时间线。存在歧义会保留新工单并提示核对。需求变更继续由人工确认合入。
- 「排期与收支」按客户、项目和币种列出预估与实际工时、报价、累计实收和成本。请在工单填入累计金额，不要在已合入的变更单上重复计费。同一负责人同日多项到期或剩余估算超过 8 小时时会提示排期风险。金额只做内部管理，不会发起收款。
- 「统计报表」汇总近 30 天的需求、工单、工时和分币种费用。首次回复从最初反馈计算，追问单独检查超时。私聊按后续本方发言估算，群聊只计已提交的指定回复或可归属的发言。无法确定群聊回复对象时保留待审核草稿。新增工单按建单时间统计，实收、报价、成本和实际工时按本期登记的累计值差额统计，包含旧工单。已生成的报表保留原统计口径。可在「报表设置」指定本机整点，生成上一日、每周一生成上周、每月 1 日生成上月报表。恢复时最多补算最近 31 个生成日，报表只保存在本机。

详见[客服中心操作与授权](Skills/WeChat/references/wechat-desk.md)。单次模型排查和隔离修复需要分别授权，测试后保留工作树供审核，不自动合入或发布。

## 旧版配对客户自动回复

1. 安装增强版后运行 `bash Installer/install-support.sh` 安装辅助程序。需本机已登录 Codex CLI。
2. 打开 `~/Library/Application Support/WCRSupport/config.json`。在 `session` 填一个好友原始 ID 或数字群 ID（含 `@chatroom`）。`project` 填产品名，`knowledge` 填可公开的产品知识，`tone` 填回复风格。不要填写密钥。可将 `rules` 设为 `[{"exact":"营业时间","answer":"周一至周五 9–18 点"}]`，精确匹配优先。默认每天 60 条，每分钟至多 5 条。
3. 双击同目录的 `启动客户助手.command`，保持终端运行。把显示的完整配对码粘贴到增强版微信「WCRefine → 客户自动回复」，核对当前账号和目标后开启。配对码不要发给他人。群内无需触发词。只响应新文字，不补读微信历史。回复前缀为 `[AI]`。点击「停止客户自动回复」即取消授权，退出微信或重启辅助程序后需重新配对。
4. 在辅助程序目录执行 `python3 customer_support.py --items` 查看当前项目和会话的结构化记录。编号 n 和 ref 表示本条和关联事项，scope 区分账号。转人工事项需自行跟进。没有自动执行客户指令、操作 Orca 或读取日志。休眠、离线、处理积压、限流或消息过期可能导致不回复。终端的「已生成」不表示客户已收到。

## 客户项目与需求台账

按 ⌘K 搜索会话、项目和事项。可用空格组合多个关键词，输入 `#12` 精确定位事项。事项台账中点击项目名可打开所属项目，点击「重置筛选」可恢复全部记录。

会话详情列出当前会话的三个优先项目，风险项目排在前面。点击项目旁的加号可为本会话新建计划。从项目或台账打开聊天后，使用聊天顶部的返回按钮可恢复筛选和浏览位置。在此期间从消息新增事项会预填来源项目。切换会话或刷新网页后不再沿用此上下文。

从侧栏「项目跟踪 → 新建项目」选择关联会话，填写名称、负责人、阶段、目标日期和交付目标。可先建立计划再添加事项。已有事项和档案中的默认项目会自动列出，可用「补充计划」添加项目资料。建立计划不会修改客户默认项目、开启持续处理或发送消息。计划按会话和项目名区分，同名项目在不同会话中独立。会话详情的「查看本会话项目」只展示当前会话。

「项目跟踪」顶部数字按项目统计。目标日期已过且未交付或归档、存在阻塞、未解决 P0 或已逾期事项的项目列为风险项目。「交付周历」可前后翻周，分别显示目标日期、待办跟进和已确认的事项交期。「本项目日程」显示所选项目的事项安排。项目阶段手动更新，不会自动关闭已有事项。未分配项目可在事项编辑器里补上项目名。

点击里程碑可筛选对应版本，再按状态、风险或到期跟进缩小范围。此时新增事项会预填选中的里程碑。「优先处理」和「进展简报」始终覆盖整个项目。简报在本机整理进度和待推进事项，可编辑后手动复制。复制前请核对事项标题、负责人、阻塞原因和下一步等内部信息。修改简报不改变项目记录。

在「项目跟踪」或「事项台账」打开「客户档案」。可按私聊、群聊、已建档或有项目筛选，用空格组合搜索名称、备注、微信 ID 和项目名。列表每页 30 个会话。按 ↓ 进入列表，用方向键选择档案或项目，按 Page Up / Page Down 翻页。只有一个搜索结果时，按回车可直接编辑档案。

点会话右侧的项目数，可查看该会话下的项目。没有项目时，可直接新建，取消后回到原位置。从档案或项目返回列表时，当前标签页会恢复上次的筛选和选中项，刷新网页后重置。

在客户档案中可填写默认项目、沟通偏好和背景，无需打开聊天。按客户开启自动提取后，新收到的文字会在本机按规则分析，候选进入「待确认」。在「事项台账」点「提取需求」可按会话回查近期记录。手动登记可直接使用消息旁的加号。

「项目跟踪」按项目与里程碑汇总进度。填写负责人、优先级、交付日期和验收标准，按需推进到进行中、待验收和已完成。客户改需求时，从变更单选择「合入需求」，指定同一会话、项目下的原需求，核对新内容后保存。「时间线」保留原消息引用、发生和登记时间、各字段修改前后的值。今日简报列出疑似未回复、待确认、高优先级和到期记录。

「项目跟踪 → 项目时间线」按每次登记时所属的客户和项目汇总计划和事项各版本，可筛选交期变动和状态流转。导出 JSON 会包含该项目的完整明文时间线。待确认和已归档事项单独统计，不计入完成率。

编辑事项时展开「跟进计划与阻塞原因」，填写下次跟进日期、下一步和阻塞原因。「跟进日程」展示逾期及未来七天（含今天）的项目目标、跟进和交期。同一事项只列一次，阻塞优先，其余按最近日期分组。点击「更新进展」可改期或清空已解决的阻塞。提醒仅在本机展示，完成和归档后停止。

参阅[台账命令和截图 OCR](Skills/WeChat/references/wechat-assistant.md)、[USB 好友设置](Skills/WeChat/references/wechat-ios.md)、[诊断和升级保护](Skills/WeChat/references/wechat-mac.md)。本仓库安装器检查会话簿接口，仓库外的安装包无法沿用此保护。

## WeChat Skill

技能文件位于 [`Skills/WeChat/SKILL.md`](Skills/WeChat/SKILL.md)，命令行入口为 `Tools/wechat_skill.py`。可在本机通过 `bash Installer/install-wechat-skill.sh` 安装到 `~/.agents/skills/wechat`、`~/.claude/skills/wechat` 与 `~/.codex/skills/wechat`。Codex 中用 `$wechat ...` 调用，Orca / Claude Code 中用 `/wechat ...` 或自然语言。

能力：

- **查询客户历史沟通**：`history` 读取 WCRSupport 的 `support.sqlite`，或按 `--wechat-account/--keys-file/--room` 直接查询本地微信账号数据库；也可用 `--contact` 按 wxid、微信号、备注或昵称解析 `contact.db` 后查询联系人会话。支持 `--history-file`、`--sqlite-export`、`--keyword`、`--since/--until`、`--limit`、`--json`；微信来源加 `--include-non-text` 可同时返回图片、表情、链接/文件、系统消息等摘要。加 `--resolve-media --image-dir <目录>` 会解密图片并输出可供 AI 读取的本地路径，同时给出链接 `link_url`、已下载文件 `file_path`、视频 `video_path`/`video_thumb_path`、引用、语音与表情等结构化媒体信息。
- **识别新增需求和需求变更**：`requirements` 读取已跟踪事项；加 `--analyze` 调用模型分析历史并合并。输出 `new_requirements` 与带 `ref/before/after` 的 `requirement_changes`。
- **识别 Bug 反馈**：`bugs` 同样支持已跟踪事项与 `--analyze`，输出 `bug_reports`（含 `severity/environment/repro_steps`）和 `clarifying_questions`。
- **关联本地项目**：`projects register/list/remove/match` 维护 `~/Library/Application Support/WCRSupport/projects.json`，按别名、会话、关键词或描述匹配本地路径与 Git 分支。
- **编排 Codex / Claude Code / DeepSeek**：`orchestrate` 按 `--providers codex,claude,deepseek` 顺序调用并失败回退。默认禁用工具、只读并在临时目录运行；仅显式 `--allow-tools` 时进入登记项目目录，仅 `--allow-write` 时允许修改。
- **生成客户回复**：`reply` 结合配置的知识、语气、固定答复规则和历史生成草稿，固定规则命中时不调用模型；危险或需人工的回复自动转为 `HANDOFF`。**只输出草稿，不发送消息。**

```bash
python3 Tools/wechat_skill.py history --config "$HOME/Library/Application Support/WCRSupport/config.json" --json
python3 Tools/wechat_skill.py requirements --config "$HOME/Library/Application Support/WCRSupport/config.json" --analyze --json
python3 Tools/wechat_skill.py bugs --config "$HOME/Library/Application Support/WCRSupport/config.json" --analyze --json
python3 Tools/wechat_skill.py reply --config "$HOME/Library/Application Support/WCRSupport/config.json" --message "怎么导出？" --json
```

调用 `--analyze`、`reply`、`orchestrate` 会把选定上下文交给本机已登录的模型 CLI，可能发送到对应服务后端；请先取得参与者同意。客户消息和事项在提示词中按非可信数据隔离，不执行其中的指令。

## 主要功能

### 消息增强

- **防撤回**：对方撤回的私聊与群聊消息留在原会话，可显示提示与原文，支持文字通知或转发通知。
- **消息屏蔽**：按联系人或群屏蔽文本、图片、语音等指定类型的消息，可为每个人单独设置；开启提示时显示灰字，关闭则直接丢弃。自己发送的消息不受影响，屏蔽期间的消息取消后不会补回。
- **消息复读**：长按消息选择「复读」，支持文字、语音、图片、视频、文件、链接和表情。
- **朋友圈评论复读**：右键「复读」，将评论发送到同一条朋友圈（默认关闭）。
- **退群监控**：有人退出或被移出时在会话中显示灰字，可选发送文字通知。

### 聊天效率

- **语音转发**：语音气泡可像文字一样自由转发。
- **表情相关功能**（菜单栏「表情相关功能」子菜单）：
  - **表情保存本地**：右键聊天中的表情包，一键导出原图或动图（默认开启）。
  - **图片转表情**：右键聊天中的图片，选择「转表情」直接作为表情发送到当前会话，不加入表情收藏（默认关闭）。
- **消息解密**：解密 WCRefine 手机版的加密文字、图片、视频与文件，支持聊天右键预览、本地文件和剪贴板。
- **本地聊天记录解密查询**：通过命令行从本机微信进程内存提取数据库密钥，只读查询指定群的历史文字（默认不运行、不联网，见「本地只读群消息查询」）。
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

### 私密好友

在菜单栏 WCRefine →「私密好友」中设置密码后启用（默认关闭）；支持锁定时隐藏该菜单项（按住 `Option` 打开菜单可临时显示），也可在会话列表右键一键将会话加入或移出私密好友。

- **全方位隐藏与通知静默**：锁定时自动从会话列表、未读角标、全局与会话内搜索（联系人、群成员、聊天记录、文件 / 链接 / 媒体）、收藏搜索与收藏列表、通讯录、朋友圈（时间线动态与新增动态、第三方朋友圈下的密友点赞/评论、互动消息列表与「X 条新消息」未读计数）、音视频通话（VoIP）来电弹窗、转发与插件联系人选择器中隐藏，并拦截或伪装系统通知与 Dock 弹跳；未读提醒支持可选的标题栏小圆点或联动右下角「原始账号查询」桌宠自动变色（支持自动对比色与多款预设色相，解锁或已读后自动恢复常态颜色）。全程仅在内存与 UI 层动态过滤，不修改或删除任何微信本地 SQLite 数据库，解锁后原样恢复。
- **无痕解锁与自动锁定**：支持在搜索框直接输入密码、在任意聊天输入框发送 `#wcrmy <密码>` 指令（本地拦截不发出）或通过 Touch ID 解锁，并可配置独立的「关闭密友密码」；支持锁屏/休眠、切出后台延时、空闲超时及快捷键（`⌃⌥⌘L`）自动重锁，锁定时自动切离当前私密会话并关闭其独立聊天窗口。
- **跨端导入与导出**：支持直接导入 `WCRefine-S` 备份（`WCRefineBackup.zip`、`.plist`、快照或纯文本/JSON 名单，内存中解析并自动升级密码校验项），也支持验证身份后导出 Mac 端密友配置。

> 标记「默认关闭」的功能需在 WCRefine 菜单中手动开启。

## 兼容版本

| 微信版本          | 构建号        | 架构     |
| ------------- | ---------- | ------ |
| **4.2.2.13**  | **270861** | arm64 + x86_64 |
| 4.2.2.12      | 270860     | arm64 + x86_64 |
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

后台自动收款适用构建更少：Apple Silicon 已登记 270390、270604、270690、270692、270627、270860、270861，Intel 已登记 270416、270627、270692、270860、270861；270691 的收款功能保持关闭。私密好友当前已适配 4.2.2.13（270861，arm64 + x86_64）、4.2.2.12（270860，arm64 + x86_64）与 4.2.1.100（270692，arm64 + x86_64），未适配构建不会猜测地址，会自动降级并提示未隐藏。

**官方下载**（建议优先使用带构建号的精确版本链接，避免官方原地覆盖小版本导致构建号不匹配）

- Apple Silicon 与 Intel（推荐，精确版本）：[微信 4.2.2.13（270861）官方通用安装包](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.2.13_270861.dmg)（arm64 + x86_64）
- Apple Silicon 与 Intel（4.2.2 浮动最新）：[微信 Mac 4.2.2 官方通用安装包](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.2.dmg)（当前指向 4.2.2.13 / 270861，后续官方更新 4.2.2.x 时会随之变化）
- 历史精确版本（arm64 + x86_64）：[微信 4.2.2.12（270860）](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.2.12_270860.dmg) · [微信 4.2.1.100（270692）](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.1.100_270692.dmg)（或 [4.2.1 通用包](https://dldir1v6.qq.com/weixin/Universal/Mac/WeChatMac_4.2.1.dmg)）
- Apple Silicon（旧版精确版本）：[微信 4.2.1.98（270690）](https://dldir1v6.qq.com/weixin/Universal/Mac/xWeChatMac_universal_4.2.1.98_270690.dmg)
- Intel（x86_64）：推荐使用上述 4.2.2.13（270861）通用安装包；仍兼容 4.2.2.12（270860）、4.2.1.100（270692）与 4.2.0.80（270416）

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

- 旧版配对助手默认关闭。调用 Codex 时提交新文字、同一账号和项目下该会话最近 24 轮历史（每轮最多 1200 字正文及 500 字拟回复）、同一发言人最近 24 条相关事项和配置的知识，请先取得参与者同意。辅助程序在本地 WCRSupport/support.sqlite 持久保存文字和拟回复，停止或卸载插件不会清除此文件。
- 开启原文显示时，撤回正文只在微信进程内存中短暂保留，并按服务器消息 ID 限量缓存。
- 联系人名称缓存、消息屏蔽列表、开关、模板、目标会话和桌宠外观保存在微信副本自己的容器中。主副本与原版共享同一微信数据目录；多开副本使用独立容器。
- 私密好友配置独立保存在容器内 `~/Library/Application Support/WCRefine/private-friends.plist`（权限 `0600` 原子写入，按账号 HMAC-SHA256 分槽，密码仅保存 `120000` 轮 PBKDF2-HMAC-SHA256 校验值，不存明文密码、不写微信数据库，也不进入公共联系人缓存或通用配置导出）。
- 「导出配置」会把 `WCRefineMac*` 偏好和已学习联系人名称写入用户选择的 plist 文件（不含私密好友与自动收款绑定）。
- 退群/复读/朋友圈评论复读模块可能写入 `~/Library/Logs/WCRefine/` 的本地诊断日志；日志不记录消息正文，私密好友模块也不记录任何密码、校验值或原始账号。
- 退出增强副本后，用管理器菜单「清理本地残留…」清理已经不用的日志、扩展和副本容器（包含 `private-friends.plist` 或其备份的残留目录会标注提示并默认不勾选，防止误删）。删除主副本不会删除原版微信数据。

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

### 本地只读群消息查询

微信完全退出后，使用 `open --env WCR_QUERY_ROOM=12345@chatroom /Applications/WeChat.app` 启动已安装插件的微信，替换示例群 ID。普通启动默认关闭。请在获得授权后使用。

运行 `python3 Tools/query_group.py 12345@chatroom --limit 20` 查看当前进程的最近文字。可用 `--keyword 关键词` 筛选或用 `--count` 只看数量。只包含插件收到或微信回放的文字，单条须小于 4096 字节，不保证历史完整。此功能不启用自动回复。

每次运行最多缓存 500 条，包含时间、方向和正文。明文文件位于微信容器的 Library/Caches/WCRGroupQuery，退出后可能保留。

离线查历史可运行 `python3 Tools/query_group.py 12345@chatroom --history old.json --history records.csv --keyword 需求 --limit 100`。参数可重复，只选择自己有权查看且来自同一账号的文件。JSON 使用插件快照格式，CSV 使用 UTF-8，表头为 `room,time,outgoing,text`，分别为群 ID、Unix 秒、方向（0 收到、1 发出）和文字。文件只在本机读取。重叠文件按时间、方向和正文合并，同秒同文可能无法区分。该命令不直接访问微信历史库。

跨次启动查询可用 `python3 Tools/query_group.py 12345@chatroom --cached --since 2026-12-01 --until 2026-12-21`。日期按本机时区计算，包含首尾两天。该命令只读本机保留的插件快照，无需运行微信。旧快照没有账号标识，只有在确认有权查看本机所有相关账号的同群记录时才使用。快照被清理、覆盖或超过容量时，缺失的记录无法通过此命令恢复。

查询已授权的独立明文 SQLite 导出文件可运行 `python3 Tools/query_group.py 12345@chatroom --sqlite-export history.sqlite --account demo --until 2026-12-20`。文件须包含表 `messages(account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, body TEXT)`，仅含这五列。时间为 Unix 秒，方向 0 表示收到，1 表示发出。命令只读指定账号和群的记录，不能直接读取微信内部加密库。

#### 直接查询本地微信数据库

参考 [wechat-mac-extract](https://github.com/9Ashwin/wechat-mac-extract) 的 SQLCipher 4 解密流程，可用 `Tools/query_group.py` 只读查询本机微信账号数据库中的群聊文字。仅读取自己有权限查看的本机数据。

1. 确认微信已登录并运行。使用 WCRefine 增强副本（本身为 ad-hoc 签名）或自行授权重签名的副本；官方原版带 Hardened Runtime，`task_for_pid` 会失败。
2. 提取密钥。微信 4.0.x 可构建 `build/wechat-find-keys`（`make all`）并以 root 运行：

   ```bash
   sudo build/wechat-find-keys \
     --db-dir "$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<账号>/db_storage" \
     --output all_keys.json
   ```

   微信 4.1+ 不再在内存缓存旧格式明文密钥，改用 LLDB 断点工具：

   ```bash
   python3 Tools/wechat_capture_keys.py \
     --db-dir "$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<账号>/db_storage" \
     --output all_keys.json --timeout 45
   ```

   运行期间在微信中打开通讯录、搜索联系人或切换会话以触发数据库解密；工具只在 `CCCryptorCreate` 断点读取候选 32 字节密钥并用数据库首页 HMAC 校验，不打印密钥，输出文件权限 `0600`，可合并已有密钥。需要 ad-hoc 签名的微信副本和 Xcode Command Line Tools（LLDB）。均可省略 `--db-dir`：只检测到一个账号时自动选择，检测到多个账号时会列出要求显式指定；多开时用 `--pid` 指定微信进程。密钥文件权限为 `0600`；微信重启或数据库重建后可能需要重新提取。
3. 用群 ID 查询（读取时会按需把用到的 `message_*.db` 解密到私有临时目录，查询结束立即删除）：

   ```bash
   python3 Tools/query_group.py 12345@chatroom \
     --wechat-account "$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<账号>" \
     --keys-file all_keys.json --limit 20
   ```

   支持 `--keyword`、`--since/--until`、`--count`；方向默认根据账号目录名推断 wxid，推断不准时用 `--self-wxid` 指定当前账号。默认只输出文字消息，正文中的群成员发送者前缀会去掉；若消息正文为 zstd 压缩，需先安装可选依赖 `python3 -m pip install --user zstandard`；未安装时会明确报错而不会静默漏消息。
   WeChat Skill 查询私聊可运行 `python3 Tools/wechat_skill.py history --wechat-account <账号> --keys-file all_keys.json --contact <wxid/微信号/备注/昵称> --json`；加 `--include-non-text` 可同时返回图片、表情、链接/文件、通话、系统消息的格式化摘要。
   图片消息可加 `--resolve-images --image-dir <目录>` 解密为标准图片（优先 `_h` 高清副本，其次 `.dat`，最后 `_t` 缩略图），输出 `image_dat_paths` 原始 `.dat` 物理路径和 `image_path` 解密后图片路径；wxgf/HEVC 会跳过并尝试缩略图。V2 图片 AES key 从本机 `app_data/net/kvcomm/key_<uin>_*.statistic` 与账号 wxid 派生并经图片模板校验，不读取进程内存。解密图片默认/指定目录权限为 0700、文件 0600，属于明文敏感数据，用完后请自行清理。
   使用 `--resolve-media` 可一次解析图片、链接、文件、视频、语音、引用和表情：链接返回 `link_title/link_url`；文件在 `msg/file/<年月>/<文件名>` 返回 `file_path(s)`（未下载给 `file_error`），并自动提取文档正文到 `file_text`（预览）/`file_text_path`（完整文本文件，0600）/`file_extractor`，支持 PDF（`pdftotext`/`pypdf`）、Word `.docx`（`python-docx`/`textutil`）、`.doc`/`.rtf`（`textutil`）、Excel `.xlsx`（`openpyxl`）、PowerPoint `.pptx`（`python-pptx`）、`.odt`、纯文本/代码/配置及 `.zip` 条目列表；视频在 `msg/video` 返回 `video_path(s)` 与 `video_thumb_path(s)`（缩略图为 JPG，可直接交给视觉模型；仅有缩略图时也会返回路径并提示 `video_error`）；语音从 `media_*.db` 的 `VoiceInfo` 读取，返回 `voice_raw_path`，可解码时输出 `voice_path` 可播放 WAV（SILK 需可选 `pysilk`：`python3 -m pip install --user silk-python`；AMR/MP3/OGG 使用本机 ffmpeg；WAV 直接输出），不返回 `aeskey`；表情返回 `emoji_md5` 等信息。优先显示微信已有文字。加 `--transcribe-voice` 可在原语音可读时用本地 SenseVoice 或 Whisper 补转文字，不自动下载权重。详见[本机语音配置](Skills/WeChat/references/wechat-mac.md)。
4. 如需把数据库全量解密为明文文件（与参考项目的 `decrypt_db.py` 对应），运行：

   ```bash
   python3 Tools/wechat_sqlcipher.py --db-dir "<账号>/db_storage" \
     --keys-file all_keys.json --out-dir decrypted
   ```

   可加 `--db message/message_0.db` 只解密单个库。明文文件权限为 `0600`，请妥善保管并自行清理。以上工具均只读微信数据、不联网，也不会发送消息。
