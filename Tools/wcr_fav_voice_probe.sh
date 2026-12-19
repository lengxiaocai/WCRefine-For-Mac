#!/bin/bash
# WCRefine · 收藏语音转发观测脚本 (270692 / arm64)
#
# 目的：搞清楚“收藏详情页里的语音气泡”右键时，到底走的是哪条菜单/门控路径：
#   - 是否复用聊天气泡的“可转发”判断 (dylib+0x426C050)
#   - 是否复用聊天气泡的菜单类型判断 (dylib+0x56B100)
#   - 收藏详情页自己的视图/列表代码是否被命中 (0x103DA80 / 0x1131858)
#   - 收藏右键菜单的上报/查 key 函数是否被命中 (0x3E2D164 / 0x3E2D620)
#
# 用法：
#   1) 先打开微信，进入：我 -> 收藏
#   2) 终端执行： bash Tools/wcr_fav_voice_probe.sh
#   3) 看到“断点就绪”后，按下面顺序操作（每步停 1~2 秒）：
#        A. 在收藏列表里，对那条“聊天记录”类型的收藏（里面是语音）点进去（进入详情页）
#        B. 在详情页里，对其中一条语音气泡点右键，让右键菜单弹出来
#        C. 顺手在菜单外面点一下关掉菜单
#        D. 如果方便，对收藏列表里一条单条语音收藏也点进去，再右键一次
#   4) 回到终端按 Ctrl-C，再输入 quit 回车（询问 detach 时选 y）
#   5) 把 /tmp/wcr_fav_voice_probe.log 发回
#
# 另：请顺手截一张“详情页语音气泡右键菜单”的图（有哪些菜单项），这个也很关键。
set -u

APP_SUFFIX="WCRefine-WeChat.app/Contents/MacOS/WeChat"
PID=$(pgrep -f "${APP_SUFFIX}$" | head -n 1)
[ -z "${PID}" ] && PID=$(pgrep -x WeChat | head -n 1)
if [ -z "${PID}" ]; then
    echo "找不到微信主进程。请先启动 WCRefine-WeChat 再运行。" >&2
    exit 1
fi

# wechat.dylib 的 __TEXT vmaddr=0，映射基址即 slide
# vmmap 行格式：__TEXT  15ae04000-15af20000  [...]  .../wechat.dylib
BASE=$(vmmap "${PID}" 2>/dev/null | awk '/wechat\.dylib/ {print $2; exit}' | cut -d- -f1)
if [ -z "${BASE}" ]; then
    echo "未在 PID ${PID} 看到 wechat.dylib 映射；确认已注入，或试 sudo bash $0" >&2
    exit 1
fi
case "${BASE}" in 0x*) ;; *) BASE="0x${BASE}" ;; esac
echo "微信 PID=${PID}  wechat.dylib slide=${BASE}"

# 断点命令里用到的 Python 辅助（打印寄存器/内存/调用栈，自身不抛错）
cat > /tmp/wcr_probe_helper.py <<'PY'
import lldb


def dump(name, desc):
    try:
        target = lldb.debugger.GetSelectedTarget()
        process = target.GetProcess()
        thread = process.GetSelectedThread()
        frame = thread.GetSelectedFrame()
        out = []
        out.append("")
        out.append("===== HIT %s : %s =====" % (name, desc))
        x0 = frame.FindRegisterByName("x0")
        x1 = frame.FindRegisterByName("x1")
        a0 = x0.GetValueAsUnsigned() if x0 and x0.IsValid() else 0
        a1 = x1.GetValueAsUnsigned() if x1 and x1.IsValid() else 0
        out.append("x0=0x%x  x1=0x%x  pc=0x%x" % (a0, a1, frame.GetPC()))
        for label, addr in (("x0", a0), ("x1", a1)):
            if addr < 0x1000:
                continue
            try:
                err = lldb.SBError()
                data = process.ReadMemory(addr, 32, err)
                if data and err.Success():
                    out.append("%s mem: %s" % (
                        label, " ".join("%02x" % b for b in data)))
                    out.append("%s txt: %s" % (
                        label, "".join(chr(b) if 32 <= b < 127 else "." for b in data)))
            except Exception:
                pass
        out.append("backtrace:")
        frames = thread.GetFrames()
        for i in range(min(32, frames.GetSize())):
            fr = frames.GetFrameAtIndex(i)
            sym = fr.GetFunctionName() or "?"
            out.append("  #%d 0x%x %s" % (i, fr.GetPC(), sym))
        print("\n".join(out))
    except Exception as exc:
        print("WCR_PROBE_ERR", exc)
PY

LLDB_SCRIPT=/tmp/wcr_fav_voice_probe.lldb
python3 - "${BASE}" > "${LLDB_SCRIPT}" <<'PY'
import sys
base = int(sys.argv[1], 16)
# (名称, dylib 内文件偏移, 说明)
sites = [
    ("chat_can_forward", 0x0426C050, "聊天气泡“可转发”判断(x0=消息view-model,+8=wire type)"),
    ("chat_menu_type",   0x0056B100, "聊天气泡右键菜单类型判断/上报(x0=bubble,+0x120=vm)"),
    ("fav_detail_list",  0x01131858, "收藏详情页列表初始化(fav_detail_list)"),
    ("fav_bubble_view",  0x0103DA80, "收藏详情气泡视图构造(fav_bubble_mouse_event_view)"),
    ("fav_menu_report",  0x03E2D164, "收藏菜单项上报/查key(x0=std::string* key)"),
    ("fav_rc_key",       0x03E2D620, "构造 fav_rc_menu 菜单根 key"),
]
print("settings set target.disable-aslr false")
print("settings set interpreter.prompt-on-quit false")
for name, off, _ in sites:
    print(f"breakpoint set -a {hex(base + off)} -N {name}")
for name, off, desc in sites:
    safe = desc.replace("'", " ")
    print(f"breakpoint command add {name}")
    print("script import sys; sys.path.insert(0, '/tmp'); import wcr_probe_helper as h; "
          f"h.dump('{name}', '{safe}')")
    print("continue")
    print("DONE")
print("script print('')")
print("script print('===== 断点就绪：去微信收藏详情页右键语音气泡，然后 Ctrl-C / quit =====')")
PY

echo "日志保存到 /tmp/wcr_fav_voice_probe.log"
# 用 sleep 撑住 lldb 的标准输入，避免非交互环境下脚本一执行完 lldb 就退出
sleep 1800 | lldb -p "${PID}" -s "${LLDB_SCRIPT}" 2>&1 | tee /tmp/wcr_fav_voice_probe.log
