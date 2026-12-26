#import <Foundation/Foundation.h>
#import <mach/machine.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WCRPatchState) {
    WCRPatchStateUnavailable = 0,
    WCRPatchStatePristine,
    WCRPatchStateApplied,
    WCRPatchStateInvalidBytes,
};

typedef NS_ENUM(uint32_t, WCRX86PatchFeature) {
    WCRX86PatchFeatureAntiRevoke = 0,
    WCRX86PatchFeatureMultiSelect,
    WCRX86PatchFeatureForwardLimit,
    WCRX86PatchFeatureAutoMerge,
    WCRX86PatchFeatureMessageFold,
};

/// A byte patch used on x86_64. `expected` and `replacement` are stored in
/// little-endian byte order and only the first `length` bytes are used.
typedef struct {
    uint32_t feature;
    uint64_t address;
    uint8_t length;
    uint8_t expected[12];
    uint8_t replacement[12];
} WCRX86Patch;

typedef struct {
    // Session list (Tier 0) — ChatMasterViewModel
    uint64_t sessionInitAddress;
    uint8_t  sessionInitPrologue[16];
    uint8_t  sessionInitHookLen;

    uint64_t sessionDtorAddress;
    uint8_t  sessionDtorPrologue[16];
    uint8_t  sessionDtorHookLen;

    uint64_t sessionRebuildAddress;
    uint8_t  sessionRebuildPrologue[16];
    uint8_t  sessionRebuildHookLen;

    uint64_t sessionReloadAddress;
    uint8_t  sessionReloadPrologue[16];
    uint64_t sessionUpdateUnreadAddress;
    uint8_t  sessionUpdateUnreadPrologue[16];

    // Search box unlock + clear (Tier 0)
    uint64_t chatSearchInputAddress;
    uint8_t  chatSearchInputPrologue[16];
    uint8_t  chatSearchInputHookLen;

    uint64_t chatSearchFinishAddress;
    uint8_t  chatSearchFinishPrologue[16];

    uint64_t contactSearchInputAddress;
    uint8_t  contactSearchInputPrologue[16];
    uint8_t  contactSearchInputHookLen;

    uint64_t popoverSearchChangedAddress;
    uint8_t  popoverSearchChangedPrologue[16];
    uint8_t  popoverSearchChangedHookLen;

    uint64_t popoverDismissAddress;
    uint8_t  popoverDismissPrologue[16];

    uint64_t popoverFinishSignalAddress;
    uint8_t  popoverFinishSignalPrologue[16];

    // Search FTS result filtering (Tier 0)
    uint64_t contactFtsItemDtorAddress;
    uint8_t  contactFtsItemDtorPrologue[16];

    uint64_t chatroomMemberFtsAddress;
    uint8_t  chatroomMemberFtsPrologue[16];
    uint8_t  chatroomMemberFtsHookLen;

    uint64_t chatroomMemberFtsItemDtorAddress;
    uint8_t  chatroomMemberFtsItemDtorPrologue[16];

    uint64_t msgFtsShardSearchAddress;
    uint8_t  msgFtsShardSearchPrologue[16];
    uint8_t  msgFtsShardSearchHookLen;

    uint64_t msgFtsName2IdResolveAddress;
    uint8_t  msgFtsName2IdResolvePrologue[8];

    // Contact list hiding & live refresh (Tier 1)
    uint64_t contactSectionReplaceAddress;
    uint8_t  contactSectionReplacePrologue[16];
    uint8_t  contactSectionReplaceHookLen;

    uint64_t contactSectionRemoveAddress;
    uint8_t  contactSectionRemovePrologue[16];

    uint64_t contactUIMgrUpsertAddress;
    uint8_t  contactUIMgrUpsertPrologue[16];
    uint8_t  contactUIMgrUpsertHookLen;

    uint64_t contactUIMgrInsertSecAddress;
    uint8_t  contactUIMgrInsertSecPrologue[16];
    uint8_t  contactUIMgrInsertSecHookLen;

    uint64_t contactUIMgrGetDataModelAddress;
    uint8_t  contactUIMgrGetDataModelPrologue[16];

    uint64_t contactDataModelGetSectionsAddress;
    uint8_t  contactDataModelGetSectionsPrologue[16];

    // Active chat guard & standalone pop-out window close (Tier 1)
    uint64_t sessionSelectByIndexAddress;
    uint8_t  sessionSelectByIndexPrologue[16];

    uint64_t sessionSetSelectedAddress;
    uint8_t  sessionSetSelectedPrologue[16];
    uint8_t  sessionSetSelectedHookLen;

    uint64_t sessionSelectByUsernameAddress;
    uint8_t  sessionSelectByUsernamePrologue[16];
    uint8_t  sessionSelectByUsernameHookLen;

    uint64_t openSingleWindowAddress;
    uint8_t  openSingleWindowPrologue[16];
    uint8_t  openSingleWindowHookLen;

    uint64_t singleWindowSvcGetAddress;
    uint8_t  singleWindowSvcGetPrologue[16];

    uint64_t appGlobalPtrAddress;
    uint64_t appContextGetAddress;
    uint64_t widgetCloseHelperAddress;
    uint8_t  widgetCloseHelperPrologue[16];

    // Forward picker filtering (Tier 1)
    uint64_t fwdRecentIsExcludedAddress;
    uint8_t  fwdRecentIsExcludedPrologue[16];
    uint8_t  fwdRecentIsExcludedHookLen;

    // Phase-2: XSearchField::clear (Contacts search box clear when popover is nil)
    uint64_t xSearchFieldClearAddress;
    uint8_t  xSearchFieldClearPrologue[16];

    // Phase-2: On-demand live ChatMasterViewModel & ContactsUIManager resolvers
    uint8_t  appContextGetPrologue[16];
    uint8_t  appContextGetPrologueLen;

    uint64_t qMetaObjectCastAddress;
    uint8_t  qMetaObjectCastPrologue[16];
    uint64_t mainWindowMetaObjectAddress;
    uint64_t chatMasterViewMetaObjectAddress;

    uint64_t serviceLocatorInstanceAddress;
    uint8_t  serviceLocatorInstancePrologue[16];
    uint8_t  serviceLocatorInstancePrologueLen;

    uint64_t serviceContextGetServiceAddress;
    uint8_t  serviceContextGetServicePrologue[16];
    uint64_t contactsUIMgrKeyVtableAddress;

    uint64_t contactsUIMgrDtorAddress;
    uint8_t  contactsUIMgrDtorPrologue[16];
    uint8_t  contactsUIMgrDtorHookLen;

    // Phase-2: VoIP OnRecvInvite call suppression
    uint64_t voipOnRecvInviteAddress;
    uint8_t  voipOnRecvInvitePrologue[16];
    uint8_t  voipOnRecvInviteHookLen;

    // Phase-2: Moments / SNS timeline UI filtering
    uint64_t snsBuildFeedVMsAddress;
    uint8_t  snsBuildFeedVMsPrologue[16];
    uint8_t  snsBuildFeedVMsHookLen;

    uint64_t snsAddSingleItemAddress;
    uint8_t  snsAddSingleItemPrologue[16];
    uint8_t  snsAddSingleItemHookLen;

    // Phase-2: Empty-query Recent Search dropdown filtering
    uint64_t recentSearchLoadedAddress;
    uint8_t  recentSearchLoadedPrologue[16];
    uint8_t  recentSearchLoadedHookLen;

    // Phase-2: Complete Forward/Share/Create-Group Picker filtering
    uint64_t pickerDmLoadedThunkAddress;
    uint8_t  pickerDmLoadedThunkPrologue[16];
    uint8_t  pickerDmLoadedThunkHookLen;

    uint64_t pickerDmUpdatedThunkAddress;
    uint8_t  pickerDmUpdatedThunkPrologue[16];
    uint8_t  pickerDmUpdatedThunkHookLen;

    uint64_t pickerDualDmChangedAddress;
    uint8_t  pickerDualDmChangedPrologue[16];
    uint8_t  pickerDualDmChangedHookLen;

    uint64_t fwdRecentGetPrimaryAddress;
    uint8_t  fwdRecentGetPrimaryPrologue[16];
    uint8_t  fwdRecentGetPrimaryHookLen;

    uint64_t fwdRecentGetSecondaryAddress;
    uint8_t  fwdRecentGetSecondaryPrologue[16];
    uint8_t  fwdRecentGetSecondaryHookLen;

    // Phase-2: Chat #wcrmy <password> outgoing send interception
    uint64_t chatSendHandlerAddress;
    uint8_t  chatSendHandlerPrologue[16];
    uint8_t  chatSendHandlerHookLen;

    // Phase-2: Session right-click context menu quick-add/remove
    uint64_t sessionContextMenuAddress;
    uint8_t  sessionContextMenuPrologue[16];
    uint8_t  sessionContextMenuHookLen;

    uint64_t xMenuPopupAddress;
    uint8_t  xMenuPopupPrologue[16];
    uint8_t  xMenuPopupHookLen;

    uint64_t xMenuAddItemAddress;
    uint8_t  xMenuAddItemPrologue[16];
    uint64_t xMenuNormalStylePtrAddress;

    uint64_t sessionCellGetUsernameAddress;
    uint8_t  sessionCellGetUsernamePrologue[16];

    uint64_t qStringFromUtf8Address;
    uint8_t  qStringFromUtf8Prologue[16];

    uint64_t qArrayDataDeallocateAddress;
    uint8_t  qArrayDataDeallocatePrologue[16];

    uint64_t qObjectConnectImplAddress;
    uint8_t  qObjectConnectImplPrologue[16];

    uint64_t qConnectionDtorAddress;
    uint8_t  qConnectionDtorPrologue[16];

    uint64_t qActionTriggeredAddress;
    uint64_t qActionStaticMetaObjectAddress;

    // Phase-3: Global & per-chat Files/Links/Media search (message_resource.db)
    uint64_t msgResourceSearchGlobalAddress;
    uint8_t  msgResourceSearchGlobalPrologue[16];
    uint8_t  msgResourceSearchGlobalHookLen;

    uint64_t msgResourceSearchPerChatAddress;
    uint8_t  msgResourceSearchPerChatPrologue[16];
    uint8_t  msgResourceSearchPerChatHookLen;

    // Phase-3: Favorites search (favorite_fts.db) & Favorites main list UI
    uint64_t favFtsSearchByKeywordAddress;
    uint8_t  favFtsSearchByKeywordPrologue[16];
    uint8_t  favFtsSearchByKeywordHookLen;

    uint64_t favFtsSearchFilteredAddress;
    uint8_t  favFtsSearchFilteredPrologue[16];
    uint8_t  favFtsSearchFilteredHookLen;

    uint64_t favItemMoveAssignAddress;
    uint8_t  favItemMoveAssignPrologue[16];

    uint64_t favItemDtorAddress;
    uint8_t  favItemDtorPrologue[16];

    uint64_t favListShouldIncludeAddress;
    uint8_t  favListShouldIncludePrologue[16];
    uint8_t  favListShouldIncludeHookLen;

    uint64_t favListOnBatchGetAddress;
    uint8_t  favListOnBatchGetPrologue[16];
    uint8_t  favListOnBatchGetHookLen;

    uint64_t favDetailListSetItemsAddress;
    uint8_t  favDetailListSetItemsPrologue[16];
    uint8_t  favDetailListSetItemsHookLen;

    // Phase-3: Moments likes & comments on third-party posts (FeedLikeCommentVM)
    uint64_t snsLikeCommentVMCtorAddress;
    uint8_t  snsLikeCommentVMCtorPrologue[16];
    uint8_t  snsLikeCommentVMCtorHookLen;

    uint64_t snsFeedBaseSetDataItemAddress;
    uint8_t  snsFeedBaseSetDataItemPrologue[16];
    uint8_t  snsFeedBaseSetDataItemHookLen;

    uint64_t snsLikeCommentVMVtableAddress;

    // Phase-3: Moments interaction notification inbox & unread summary
    uint64_t snsLoadMessagesFromDBAddress;
    uint8_t  snsLoadMessagesFromDBPrologue[16];
    uint8_t  snsLoadMessagesFromDBHookLen;

    uint64_t snsBuildUnreadMsgSummaryAddress;
    uint8_t  snsBuildUnreadMsgSummaryPrologue[16];
    uint8_t  snsBuildUnreadMsgSummaryHookLen;

    // Group/profile card non-friend disguise (ProfileViewModelBase::NotifyDataUpdated)
    uint64_t profileNotifyDataUpdatedAddress;
    uint8_t  profileNotifyDataUpdatedPrologue[16];
    uint8_t  profileNotifyDataUpdatedHookLen;

    // Optional per-build C++ struct/vtable offsets (0 = 270692 default).
    uint32_t contactSearchFieldOffset;
    uint32_t contactSearchPopoverWeakDataOffset;
    uint32_t contactSearchPopoverOffset;
    uint32_t mainWindowGetChatMasterViewVtableOffset;
    uint32_t chatMasterViewModelOffset;
    uint32_t chatInputViewGuardOffset;
    uint32_t chatInputViewEditOffset;
    uint32_t chatInputEditClearVtableOffset;
    uint32_t profileVMDataPtrOffset;
} WCRPrivateFriendProfile;

typedef struct {
    const char *shortVersion;
    const char *buildVersion;
    const char *displayVersion;
    /// Full-file SHA-256 of Contents/Resources/wechat.dylib.
    /// Version strings alone are not sufficient to identify a build.
    const char *dylibSHA256;
    uint64_t patchAddress;
    uint8_t expectedBytes[8];
    uint8_t replacementBytes[8];
    /// Number of bytes in expectedBytes/replacementBytes. 0 means 4.
    uint8_t patchLength;

    /// Optional parseRevokeXML entry and message layout for recall-tip mode.
    /// Zero means this build only supports silent anti-revoke.
    uint64_t revokeParserAddress;
    uint32_t revokePrologue[4];
    uint64_t revokeNewMsgIdOffset;
    uint64_t revokeReplaceMsgOffset;

    /// Optional common-message finalizer geometry for capturing the original
    /// content before a later revoke event arrives.
    uint64_t messageFinalizerAddress;
    uint64_t messageFinalizerContinuation;
    uint32_t messageFinalizerPrologue[4];
    uint64_t messageServerIDOffset;
    uint64_t messageTypeOffset;
    uint64_t messageContentOffset;
    /// 解析器把源记录 +0x38 的字符串抄到这里，消息屏蔽用。
    /// 0 = 旧构建的 +0x160。
    uint64_t messagePushOffset;
    /// 0 = 本构建还没核实。这是 0x278 聊天消息的时间，不是撤回解析参数。
    /// 270135 构造函数 0x4cbb198：秒在 +0x114，同一时刻的毫秒在 +0x100。
    /// 捕获原消息时间用它们。解析对象把 revoketime 放在 +0x288，不能写这里。
    uint64_t messageCreateTimeSecOffset;
    uint64_t messageCreateTimeMsOffset;
    /// 0 = 只写 revokeReplaceMsgOffset。270135 带 <revoketime> 时，
    /// parseRevokeXML 把 <content> 写入 +0x1D0 后再赋给这两处
    /// （0x4d20524、0x4d20530）。灰字读的是这两份。
    uint64_t revokeDisplayCopyOffsetA;
    uint64_t revokeDisplayCopyOffsetB;

    /// Voice send pipeline. Still unregistered on every build: the bubble
    /// switch does not read these fields. Offsets stay zero until a
    /// prologue-checked send entry exists. Do not invent them.
    uint64_t voiceSendAddress;
    uint32_t voiceSendPrologue[4];
    uint64_t voiceDataOffset;
    uint64_t voiceDurationOffset;
    uint64_t voiceFormatOffset;

    /// Bubble-menu visibility gate for type 34. Zero means this build has no
    /// verified gate and the switch stays disabled. 270135: sub_4D3AE38.
    /// x0 is the menu view-model (menu+0x120); the wire type dword is at +8.
    /// Text type 1 returns 1. Voice type 34 falls through to return 0.
    /// The hook returns 1 only for type 34. This is not voiceSendAddress.
    uint64_t voiceMenuGateAddress;
    uint32_t voiceMenuGatePrologue[4];

    /// Optional text-message long-press menu builder for 消息复读.
    /// 270135: 0xcf46ac. 270351: 0xd31de8. Helper addresses live beside the
    /// profile and are selected by build. Zero means the switch stays off.
    uint64_t repeatMenuBuilderAddress;
    uint32_t repeatMenuBuilderPrologue[4];

    /// Optional avatar paint entry for 圆角头像. Zero means this build has no
    /// verified entry yet: the feature
    /// stays preference-only and the hook refuses to install. The entry is
    /// Shared XImage bitmap paint (270135: 0x1f3c2cc). The hook keeps the
    /// avatar percent on XAvatarImage, ContactHeadView and SNSAvatarHeadView
    /// only. It reads mode at widget+468 (2=circle) and radii at +472/+476.
    /// 100% forces mode 2; smaller percents use mode 1.
    uint64_t avatarShapeAddress;
    uint32_t avatarShapePrologue[4];
    /// 头像绘制读的形状模式与半径。0 表示 270135 起沿用的 468/472/476。
    uint64_t avatarModeOffset;
    uint64_t avatarRadiusXOffset;
    uint64_t avatarRadiusYOffset;

    /// ChatMasterView::OnSelectedSession(std::string) 发射桩。
    /// 270135: 0x1361b8。x0 是视图，x1 是用户名 std::string*。
    /// 前 3 条指令可搬走，第 4 条是 adrp，必须留在原地。其它构建为 0。
    uint64_t sessionSelectAddress;
    uint32_t sessionSelectPrologue[3];

    /// 新消息入库/刷新会话前的统一过滤函数：
    /// x0 = 消息管理器，x1 = 0x278 字节的消息对象。返回 1 表示丢弃本条消息。
    /// 不同构建未登记时保持 0，消息屏蔽拒绝安装，不猜地址。
    uint64_t messageFilterAddress;
    uint32_t messageFilterPrologue[4];

    /// 接收循环里填充那条 0x278 消息的解析器。270390: 0x45bf724。
    /// 唯一调用点是 0x45c1310；0x45c1300 只被接收循环 0x2dd361c 调用。
    /// x0 是还没填的消息，x1 是源记录。源 +0x14 的类型由 0x45c049c 写入消息 +0x0C。
    /// 源 +8 / +0x18 / +0x20 是 from / to / 正文的持有者，字符串在持有者 +8。
    /// 屏蔽提示在解析前改这里，让微信自己做成系统消息。0 表示还没核实。
    uint64_t messagePrepareAddress;
    uint32_t messagePreparePrologue[4];
    /// 微信自己的 libc++ string 赋值。270390: 0x6abcf78。0 表示不能改写正文。
    uint64_t messageStringAssignAddress;

    /// 朋友圈评论长按菜单构建函数。270351: 0x1bfd67c。270353: 0x1c00a88。270387: 0x1a6bfdc。270390: 0x1a66640。菜单在 x0 返回，
    /// 钩子先执行这 16 字节再追加「复读」。0 表示开关保持关闭。
    /// 不是聊天复读的 repeatMenuBuilderAddress。
    uint64_t commentMenuBuilderAddress;
    uint32_t commentMenuBuilderPrologue[4];

    /// 聊天多选上限。下面每一处都非 0 才支持，缺一处开关置灰。
    /// 控制器 / 提示窗口改的是初始化时的 mov #100。聊天视图往往在补丁之前
    /// 就已经建好，字段里仍是 100，所以还要改真正读取这个字段的指令。
    /// 提示条数、选择拒绝、范围累加、溢出判断都从 ldr 改成 mov #9999。
    /// 转发窗口从记录向量的 ldp 起，共 8 条。第 4 条是 b.lo，
    /// 条数达到 101 时写错误码 2（「选择的消息最多不超过100条」）。
    /// 「选择到这里」不读控制器字段，虚调用取出范围条数后直接 cmp #100，
    /// 大于等于就弹「最多选择100条」。窗口 6 条，最后一条 b.lt 改成无条件跳过。
    /// 0 表示这一构建还没核实，不能猜。
    uint64_t multiSelectControllerAddress;
    uint32_t multiSelectControllerWindow[4];
    uint64_t multiSelectTipAddress;
    uint32_t multiSelectTipWindow[4];
    uint64_t multiSelectForwardGateAddress;
    uint32_t multiSelectForwardGateWindow[8];
    uint64_t multiSelectTooltipAddress;
    uint32_t multiSelectTooltipWindow[4];
    uint64_t multiSelectCountGateAddress;
    uint32_t multiSelectCountGateWindow[4];
    uint64_t multiSelectRangeGateAddress;
    uint32_t multiSelectRangeGateWindow[4];
    uint64_t multiSelectOverflowGateAddress;
    uint32_t multiSelectOverflowGateWindow[4];
    uint64_t multiSelectReachGateAddress;
    uint32_t multiSelectReachGateWindow[6];

    /// 转发弹窗的会话多选上限（默认 9 个聊天）。两处都非 0 才支持，缺一处开关置灰。
    /// 转发主入口与子选择页在填充 SessionPickerConfig.maxSelectCount 时使用 mov wR, #9；
    /// 选择器内部对该字段为 0 时直接 cbz 跳过上限判断（即不设上限）。
    /// 270690 紧跟 csinc w9, w9, wzr, eq，把 mov #9 改成 mov #0 后多选为 0、单选仍保持 1。
    /// 0 表示这一构建还没核实，不能猜。
    uint64_t forwardLimitPrimaryAddress;
    uint32_t forwardLimitPrimaryWindow[4];
    uint64_t forwardLimitSecondaryAddress;
    uint32_t forwardLimitSecondaryWindow[4];

    /// 输入框多图/多媒体「发送后合并展示照片」。三处都非 0 才支持，缺一处开关置灰。
    /// 显示阈值在 UpdateMergePhotoOption：cmp wR, #2 / cset gt，改成 cmp #1 后
    /// 2 张及以上才显示勾选框，1 张仍然不显示。
    /// 默认勾选在 SyncMergePhotoCheckedState：m_sessionMergeMap 未命中时 mov wR, #0
    /// 改成 mov #1。用户对该会话手动取消后，仍以记下的值为准。
    /// 发送校验在合并分组函数：cmp wR, #2 / csel le，改成 cmp #1 后
    /// count >= 2 且已勾选才进入合并发送。
    /// 0 表示这一构建还没核实，不能猜。
    uint64_t autoMergeVisibilityAddress;
    uint32_t autoMergeVisibilityWindow[4];
    uint64_t autoMergeDefaultCheckedAddress;
    uint32_t autoMergeDefaultCheckedWindow[4];
    uint64_t autoMergeSendGateAddress;
    uint32_t autoMergeSendGateWindow[4];

    /// 语音视图模型构造。270351: 0x78e98c。x0 是 ChatVoiceItemViewModel，
    /// 4 个参数，返回 x0。前 16 字节能搬走，但单独不唯一，所以核对 44 字节。
    /// 第 11 条是 bl，留在原地。0 表示这一构建还没核实。
    uint64_t voiceAutoTextSetStateAddress;
    uint32_t voiceAutoTextSetStateWindow[11];
    /// 官方「转文字」。x0 是同一个视图模型，w1 必须是 1。
    /// 只核对 32 字节，不改这条。270351 第 8 条是 adrp。
    /// 270390 第 7 条是 adrp，第 8 条是 ldr。
    /// 270604 菜单槽尾是 0x68f070。0x68fa34 序言更像旧点击，但菜单不调用它。
    uint64_t voiceAutoTextOnClickAddress;
    uint32_t voiceAutoTextOnClickWindow[8];
    /// 长消息折叠。字数达到 8 时截成前 7 个字并接上「…更多」。
    /// 270604 之前窗口第 2 条是 b.ge；270604 是 csetm + b.lt。
    /// 窗口 6 条，0 表示这一构建还没核实，不能猜。
    uint64_t messageFoldGateAddress;
    uint32_t messageFoldGateWindow[6];

    /// 旧的录音条开关。不再作为安装条件，保持 0。
    uint64_t voiceAutoTextFeatureCheckAddress;
    uint32_t voiceAutoTextFeatureCheckWindow[6];
    /// MessageData 对象首 qword 里的虚表。0 表示语音自动转文字仍用 270351 的
    /// 0xa002468。只在复制函数把这个地址写进对象时登记。
    uint64_t messageDataVtableAddress;

    /// 本地联系人/群聊 FTS 搜索入口（search_contact_fts）与结果项构造函数。
    /// 270690: search=0x25c9d40, ctor=0x417aba0。
    /// x0 是 FTS 引擎（+0x90 映射器，映射器 +0x28 含带锁内存 unordered_map<rowid, username>），
    /// x1 是查询 std::string*，w2 是 isPinyin（0=contact_fts, 1=contact_fts_pinyin），
    /// x3 是 cancelFlag，x8 返回 std::shared_ptr<std::list<FTSContactItem>>。
    /// 0 表示这一构建还没核实，原始 ID 搜索开关保持置灰。
    uint64_t contactFtsSearchAddress;
    uint32_t contactFtsSearchPrologue[4];
    uint64_t contactFtsItemCtorAddress;
    uint32_t contactFtsItemCtorPrologue[4];
    /// 同步查询 contact_fts.db（[engine + 0x08]）所需的 WCDB Handle 与 SQLite3 C API。
    /// 直接在同一工作线程的 WCDB 连接池上查 `SELECT rowid, local_type, search_key FROM contact_fts WHERE rowid IN (...)`，
    /// 零协程、零 TLS，天然过滤非好友群成员并复用微信自身的真实备注/昵称/群名。
    uint64_t wcdbGetHandleAddress;
    uint32_t wcdbGetHandlePrologue[4];
    uint64_t wcdbGetInnerHandleAddress;
    uint32_t wcdbGetInnerHandlePrologue[4];
    uint64_t wcdbHandleDtorAddress;
    uint32_t wcdbHandleDtorPrologue[4];
    uint64_t sqlitePrepareV2Address;
    uint32_t sqlitePrepareV2Prologue[4];
    uint64_t sqliteStepAddress;
    uint32_t sqliteStepPrologue[4];
    uint64_t sqliteFinalizeAddress;
    uint32_t sqliteFinalizePrologue[4];
    uint64_t sqliteColumnInt64Address;
    uint32_t sqliteColumnInt64Prologue[4];
    uint64_t sqliteColumnTextAddress;
    uint32_t sqliteColumnTextPrologue[4];
    uint64_t sqliteColumnBytesAddress;
    uint32_t sqliteColumnBytesPrologue[4];

    uint64_t avatarVtables[3];
    /// Simple byte patches for x86_64-only features.
    const WCRX86Patch * _Nullable x86Patches;
    uint32_t x86PatchCount;
    const WCRPrivateFriendProfile * _Nullable privateFriendProfile;
    /// CPU type this profile applies to. 0 means CPU_TYPE_ARM64.
    uint32_t cpuType;
} WCRPatchProfile;

typedef struct {
    BOOL supported;
    BOOL alreadyPatched;
    WCRPatchProfile profile;
    NSString *shortVersion;
    NSString *buildVersion;
    NSString *wechatDylibPath;
    NSString *failureReason;
} WCRAppInspection;

/// CPU type of the running process (CPU_TYPE_ARM64 or CPU_TYPE_X86_64).
uint32_t WCRHostCPUType(void);

/// Reads a WeChat.app without loading it.
/// Returns NO only for hard errors: missing Info.plist, not WeChat,
/// missing wechat.dylib, missing host architecture, or unreadable Mach-O.
/// Unknown CFBundleVersion and patch-byte mismatch set supported=NO
/// and failureReason, then return YES so the installer can still copy.
BOOL WCRInspectWeChatApp(NSString *appPath, WCRAppInspection *inspection, NSError **error);
BOOL WCRInspectWeChatAppForCPU(NSString *appPath, uint32_t cpuType,
                               WCRAppInspection *inspection, NSError **error);

/// Returns the version profile for the current WeChat process.
const WCRPatchProfile * _Nullable WCRCurrentProcessProfile(NSError **error);

/// 主副本 bundle id 是 com.tencent.xinWeChat。多开副本是
/// com.tencent.xinWeChat.WCRefineMulti<N>，插件必须同样放行。
/// selfTest 为真时另外接受 com.tencent.xinWeChat.WCRefineTest 前缀。
BOOL WCRHostBundleIdentifierAllowed(NSString *bundleIdentifier, BOOL selfTest);

/// 270390：资料链接查不到记录时，0x7311f4 的 csinc 把标志强制置 1，
/// 下一条 ldr w8, [x21, #0x1c4] 在 x21 为 0 时闪退。
/// 不能改成 csel：那会掉进 0x731250，两条固定文案分别是
/// 「你撤回了一条群公告」和「你撤回了一条消息」。
/// x22 为空时改跳 0x73127c 的普通文本。字节对不上就不写。其它构建直接返回 YES。
BOOL WCRInstallNullProfileGuard(NSError **error);

/// 270604：公众号搜索的上报在 0x2ff880 调用 nlohmann::json::dump
/// （补丁窗口 0x2ff868）。270690 的窗口在 0x3058e8，270691/270692 在 0x305a28，
/// 270860 在 0x336168，270861 在 0x3361e8。
/// w4=0 是 error_handler::strict。log_buffer 里的历史词若含非法 UTF-8，
/// dump 抛 type_error，调用方没有 catch，进程 abort。
/// 这 28 字节只出现一次。把 mov w4,#0 改成 mov w4,#1（replace），
/// 非法字节换成 U+FFFD。字节对不上就不写。其它构建直接返回 YES。
BOOL WCRInstallBrandSearchDumpGuard(NSError **error);

/// 270690：搜索聊天记录里的语音条，转写视图还没建出来时
/// onVoiceTextUpdated（0x4fe5d8）和 onVoiceTranscribing（0x4fe3bc）
/// 的 cbz 在 +0x4c0 为空时仍跳进去读 +0x538，空指针闪退。
/// 270691/270692 同一对回调在 0x4fe718 和 0x4fe4fc；270860 字段整体后移 +0x18，
/// 回调在 0x536518 和 0x5362d4（270861 在 0x536598 和 0x536354），cbz 相对跳转目标编码不变。
/// 两处各 24 字节只出现一次。把 cbz 改跳到清理并返回。
/// 字节对不上就不写。其它构建直接返回 YES。
BOOL WCRInstallVoiceTextViewNullGuard(NSError **error);

/// 270692 / 270860 / 270861：取消息展示文案的 0x659cc0（270860 为 0x6d6980，270861 为 0x6d6a00）把 MessageData + 0x218
/// 的 shared_ptr dynamic_cast 后不判空就读 [x21, #0x1c4]。shared_ptr 为空或转换失败时
/// x21 = 0，直接读 0x1c4 闪退。
/// 在空路径 0x659d50（270860 为 0x6d6a10，270861 为 0x6d6a90）清零 shared_ptr 槽位后改跳自撤文案分支；
/// orr w8, w0, w22 保持原样，x21 有效的系统提示（群退群等）
/// 不受影响。字节对不上就不写。其它构建直接返回 YES。
BOOL WCRInstallDisplayTextNullGuard(NSError **error);

/// Applies or restores the memory-only patch in the current WeChat process.
BOOL WCRApplyAntiRevokePatch(NSError **error);
BOOL WCRRestoreAntiRevokePatch(NSError **error);

/// Reports the real bytes currently present in the loaded wechat.dylib.
WCRPatchState WCRCurrentProcessPatchState(NSError **error);

/// Human-readable support list for the CLI and diagnostics.
NSArray<NSString *> *WCRSupportedBuildDescriptions(void);

NS_ASSUME_NONNULL_END
