"""One authenticated attachment batch, scoped to one macOS share sheet."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile

MAX_BYTES = 512 * 1024 * 1024
MAX_HEADER = 16 * 1024
MAX_FILES = 9
HELPER = Path(__file__).with_suffix(".swift")
UNKNOWN = {"unknown": True, "error": "微信分享结果未知，请先核对微信聊天记录，避免重复发送"}


def present(paths, target, *, probe=False):
    # Web worker and independent CLI processes share this helper. Keep the
    # advisory lock until the native sheet finishes, without a stale PID file.
    with HELPER.open("rb") as helper:
        if not probe:
            try:
                fcntl.flock(helper, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return {"error": "已有附件正在分享，请先完成或取消微信分享"}
        return _invoke(paths, target, probe)


def _invoke(paths, target, probe):
    # Names and the target hint stay off the process command line.
    payload = json.dumps({"target": target, "paths": list(map(str, paths))}).encode()
    try:
        status = subprocess.run(
            ["/usr/bin/swift", str(HELPER), "--probe" if probe else "--share"],
            input=payload, timeout=15 if probe else 330,
            env={"PATH": "/usr/bin:/bin", "HOME": str(Path.home())},
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
        ).returncode
    except subprocess.TimeoutExpired:
        return {"error": "检查微信分享扩展超时"} if probe else UNKNOWN
    except OSError:
        return {"error": "无法启动本机微信分享服务，请检查 Swift 环境"}
    if status == 0:
        return {"ready": True} if probe else {"shared": True}
    if status == 2:
        return {"cancelled": True}
    if status == 4:
        return {"error": "微信分享扩展不可用，请在 macOS 的共享扩展中启用“发送到微信”"}
    if status == 5:
        return {"error": "微信不支持这组附件，请检查格式或分开发送"}
    return {"error": "微信分享扩展检查失败"} if probe else UNKNOWN


def valid_file(item):
    if not isinstance(item, dict) or set(item) != {"name", "size"}:
        return False
    name = item["name"]
    return (type(item["size"]) is int and item["size"] > 0 and isinstance(name, str)
            and name.strip() not in ("", ".", "..") and len(name.encode()) <= 255
            and not any(c in "/\\:" or ord(c) < 32 or 0x202a <= ord(c) <= 0x202e for c in name))


def local_files(values):
    """Only CLI callers may supply filesystem paths. The HTTP API only accepts bytes."""
    if not 1 <= len(values) <= MAX_FILES:
        raise ValueError("请选择 1 至 9 个文件")
    paths, total = [], 0
    for value in values:
        path = Path(value).expanduser().absolute()
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or not valid_file(dict(name=path.name, size=info.st_size)):
            raise ValueError("需要非空普通文件，请检查文件名和类型")
        total += info.st_size
        paths.append(path)
    if total > MAX_BYTES:
        raise ValueError("附件合计超过 512 MiB")
    return paths, total


def receive(stream, length, header_size, validate, *, direct=None):
    """UTF-8 JSON manifest followed by the declared files in order, without base64."""
    if not 0 < header_size <= MAX_HEADER or not 0 < length - header_size <= MAX_BYTES:
        raise ValueError()
    request = json.loads(stream.read(header_size))
    if not isinstance(request, dict) or set(request) != {"replyScope", "session", "name", "files"}:
        raise ValueError()
    files = request["files"]
    if (not isinstance(files, list) or not 1 <= len(files) <= MAX_FILES
            or not all(valid_file(item) for item in files)
            or sum(i["size"] for i in files) != length - header_size):
        raise ValueError()
    target = validate(request)
    with tempfile.TemporaryDirectory(prefix="wcr-share-") as folder:
        if shutil.disk_usage(folder).free < length + 64 * 1024 * 1024:
            return {"error": "本机临时空间不足，请减少附件大小"}
        paths = []
        for index, item in enumerate(files):
            directory = Path(folder) / str(index)
            directory.mkdir(mode=0o700)
            path = directory / item["name"]
            remaining = item["size"]
            with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as output:
                while remaining:
                    block = stream.read(min(remaining, 256 * 1024))
                    if not block:
                        raise ValueError()
                    output.write(block)
                    remaining -= len(block)
            paths.append(path)
        # Recheck after a potentially long video upload. A share cannot be retried automatically.
        if validate(request) != target:
            raise ValueError()
        return direct(request, paths) if direct else present(paths, target)
