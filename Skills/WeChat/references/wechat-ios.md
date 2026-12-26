# USB iPhone 微信

只使用用户已配置的本地 USB 调试设备和前台微信 8.0.81，复用现有 libimobiledevice 和 Python Frida。
不安装设备代理，不改客户端文件，不获取锁屏或微信凭据。设备断开、账号不符、版本不符时停止。
不要切到另一个终端继续写入。可先用 probe 获取设备尾号及所支持的接口。

```bash
python3 -B Tools/wechat_skill.py ios probe
python3 -B Tools/wechat_skill.py ios mute --device "$SUFFIX" --owner "$SELF" --roster "$FILE" --expect 97 --value off
python3 -B Tools/wechat_skill.py ios pin --device "$SUFFIX" --owner "$SELF" --contact "$PEER" --expect 1 --value on
```

名单 JSON 包含 owner 和 usernames，或用重复的 --contact。核对来源、人数、账号和目标设备，不按相同人数推断同一名单。排除群、自己、文件助手和公众号。备注 remark 只操作单个好友，add-label 和 remove-label 只处理已有标签，保留其他标签。pin、mute 接受 on 或 off。
默认只读。仅在用户已明确要求修改此批对象、预览吻合后，在同一命令加 --apply。账号由当前微信再次核对。
输出行号从 1 起。已验证仅指手机端设置回读，无需修改单列。遇到未受理、未验证、断连或结果未知，先重新预览，不能自动重复写入。
