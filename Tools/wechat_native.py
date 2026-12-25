"""Operations exposed to the console by the installed Mac WeChat integration.

WeChat 4.2.1 (270692) has no verified per-session command provider. Never
fall back to UI automation or edit the client's own databases.
"""

UNAVAILABLE = {
    "openchat": "当前微信未提供按微信 ID 打开会话的接口",
    "deletechat": "当前微信未提供直接删除聊天的接口，未删除任何记录",
    "loadimage": "当前微信未提供主动下载图片的接口",
    "read": "微信客户端的未读数未更改",
}
