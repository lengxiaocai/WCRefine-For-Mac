"""Select an explicitly opened chat in WeChat's visible macOS session list."""
import json
import os
import re
import subprocess
import threading

_LOCK = threading.Lock()
_ORCA = "/opt/homebrew/bin/orca"


def _action(action, *args):
    # Only local accessibility data. Neither the title nor chat contents go in argv or logs.
    command = [_ORCA, "computer", action, "--app", "com.tencent.xinWeChat",
               "--environment", "local", "--no-screenshot", "--json", *args]
    result = subprocess.run(command, stdout=subprocess.PIPE, stdin=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, timeout=5, check=False,
                            env={"HOME": os.path.expanduser("~"), "PATH": "/usr/bin:/bin"})
    response = json.loads(result.stdout)
    if response.get("ok"):
        return response.get("result", {})
    return {}


def _session_rows(tree):
    """Return only direct children of the chat list, never messages or search results."""
    depth = None
    for line in tree.splitlines():
        indent = len(line) - len(line.lstrip())
        row = line.strip()
        if re.fullmatch(r"\d+ list 会话", row):
            depth = indent
            continue
        if depth is None:
            continue
        if indent <= depth:
            depth = None
            continue
        if indent != depth + 1:
            continue
        match = re.fullmatch(r"(\d+) text (.+)", row)
        if match:
            yield match[1], match[2]


def unread_row(tree, name, count):
    if not name or not count or any(c in name for c in "\r\n\t"):
        return None
    matches = []
    for index, label in _session_rows(tree):
        match = re.match(re.escape(name) + r"\s+\[(\d+)(\+?)条\]", label)
        if match:
            matches.append((index, *match.groups()))
    if len(matches) == 1:
        index, shown, plus = matches[0]
        if int(shown) == count or (plus and int(shown) <= count):
            return index
    return None


def select_unread(name, count):
    try:
        with _LOCK:
            snapshot = _action("get-app-state").get("snapshot", {})
            window = snapshot.get("window", {}).get("id")
            if not window:
                return "微信主窗口不可用"
            row = unread_row(snapshot.get("treeText", ""), name, count)
            if not row:
                return "微信列表里没有唯一匹配的未读会话"
            result = _action("click", "--window-id", str(window), "--element-index", row)
            if result.get("action", {}).get("delivery") != "background":
                return "微信未响应会话选择"
    except (OSError, subprocess.TimeoutExpired, ValueError, AttributeError):
        return "暂时无法连接微信窗口"
    return ""


def session_row(tree, name, names):
    """Resolve the longest known title before the preview and refuse ambiguous rows."""
    if not name or any(c in name for c in "\r\n\t"):
        return None
    longer = [n for n in names if n.startswith(name + " ")]
    rows = [idx for idx, text in _session_rows(tree)
            if (text == name or text.startswith(name + " "))
            and not any(text == n or text.startswith(n + " ") for n in longer)]
    return rows[0] if len(rows) == 1 else None


def _show_wechat():
    # Only run in response to a user's explicit "open WeChat" action.
    subprocess.run(["/usr/bin/osascript", "-e", 'tell application id "com.tencent.xinWeChat" to reopen',
                    "-e", 'tell application id "com.tencent.xinWeChat" to activate'],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=True)


def open_chat(name, names):
    """Switch to the matched chat. Never paste, type or send a message."""
    with _LOCK:
        try:
            _show_wechat()
            snapshot = _action("get-app-state").get("snapshot", {})
            window = snapshot.get("window", {}).get("id")
            row = session_row(snapshot.get("treeText", ""), name, names)
            if not window or not row:
                return "未能定位微信会话，请在微信中手动选择并核对收件人"
            result = _action("click", "--window-id", str(window), "--element-index", row, "--full-tree")
            tree = result.get("snapshot", {}).get("treeText", "")
            if not any(re.fullmatch(r"\s*\d+ text " + re.escape(name) + r"(?:\s*[（(]\d+[）)])?", line)
                       for line in tree.splitlines()):
                return "未能核实微信当前会话，请手动核对收件人"
        except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
            return "微信窗口暂不可用，请在微信中手动选择会话"
    return ""


def open_delete_menu(name, names):
    """Hand the verified row to WeChat. Only the user chooses and confirms deletion."""
    with _LOCK:
        try:
            _show_wechat()
            snapshot = _action("get-app-state").get("snapshot", {})
            window = snapshot.get("window", {}).get("id")
            row = session_row(snapshot.get("treeText", ""), name, names)
            if not window or not row:
                return "微信列表里未找到唯一匹配的会话，请在微信中核对后右键选择「删除聊天」"
            result = _action("click", "--window-id", str(window), "--element-index", row,
                             "--mouse-button", "right", "--restore-window", "--full-tree")
            if not result.get("action"):
                return "微信菜单未能展开，请在微信中右键该会话，选择「删除聊天」并确认"
        except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
            return "微信窗口暂不可用，请在微信中核对会话并选择「删除聊天」"
    return ""
