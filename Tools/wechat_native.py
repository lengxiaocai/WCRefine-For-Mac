"""Select an explicitly opened unread chat in WeChat's visible macOS session list."""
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


def unread_row(tree, name, count):
    """Match only direct children of the chat list, never a message or search result."""
    if not name or not count or any(c in name for c in "\r\n\t"):
        return None
    depth = None
    matches = []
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
        match = re.match(r"(\d+) text " + re.escape(name) + r"\s+\[(\d+)(\+?)条\]", row)
        if match:
            matches.append(match)
    if len(matches) == 1:
        index, shown, plus = matches[0].groups()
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
