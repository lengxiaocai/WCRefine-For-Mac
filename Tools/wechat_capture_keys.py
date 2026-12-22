#!/usr/bin/env python3
"""在微信 4.1+ 上通过 LLDB 断点捕获本机微信数据库的运行期派生密钥。

背景：
- 微信 4.0.x 会在进程内存中缓存 x'<64hex_key><32hex_salt>'，可由
  build/wechat-find-keys 直接扫描。
- 微信 4.1+ 只保留 passphrase，每个数据库的真实 enc_key 通过
  CCKeyDerivationPBKDF 派生；数据库打开后，WCDB/SQLCipher 会用派生出的
  32 字节 enc_key 调用 CommonCrypto 的 CCCryptorCreate 加解密页面。
  本工具在 CCCryptorCreate 下断点，从参数寄存器读取候选 32 字节密钥，
  用目标数据库首页 HMAC 校验后，仅把验证通过的 enc_key 写入 JSON 文件。

边界：
- 只读取当前用户自己的本机微信进程内存，不修改微信行为，不联网。
- 不向终端打印密钥；密钥文件以 0600 权限写入，可合并已有密钥文件。
- 需要在微信中触发数据库访问（如切换到通讯录、搜索联系人或切换会话）；
  等待期间微信会被调试器短暂暂停（每次断点命中片刻）。

用法：
    python3 Tools/wechat_capture_keys.py --output private/all_keys.json
    python3 Tools/wechat_capture_keys.py --wait-for contact/contact.db --timeout 30
    语音/媒体数据库密钥（等待期间在微信里播放一条语音）：
    python3 Tools/wechat_capture_keys.py --output private/all_keys.json \
        --wait-for message/media_0.db --timeout 45
"""

import argparse
import glob
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path


LLDB_SCRIPT = r'''
import json
import os
import platform
import sys
import tempfile
import time

try:
    import lldb
    cfg_path = os.environ.get("WCR_CAPTURE_CONFIG")
    if not cfg_path:
        raise RuntimeError("missing WCR_CAPTURE_CONFIG")
    with open(cfg_path, encoding="utf-8") as stream:
        cfg = json.load(stream)
    sys.path.insert(0, cfg["tools_dir"])
    import wechat_sqlcipher as wc

    db_dir = cfg["db_dir"]
    out_path = cfg["output"]
    wait_for = set(cfg.get("wait_for", []))
    timeout = float(cfg.get("timeout", 60))
    pid = int(cfg["pid"])
    executable = cfg.get("executable") or "/Applications/WeChat.app/Contents/MacOS/WeChat"

    targets = {}
    for root, dirs, files in os.walk(db_dir):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            if not name.endswith(".db"):
                continue
            path = os.path.join(root, name)
            try:
                with open(path, "rb") as stream:
                    page1 = stream.read(4096)
            except OSError:
                continue
            if len(page1) != 4096 or page1.startswith(b"SQLite format 3"):
                continue
            rel = os.path.relpath(path, db_dir).replace(os.sep, "/")
            targets[rel] = page1
    if not targets:
        raise RuntimeError("未找到可解密的加密数据库")
    wait_for = {rel for rel in wait_for if rel in targets}

    process = None
    listener = None
    matched = {}
    timed_out = False
    try:
        debugger = lldb.debugger
        debugger.SetAsync(True)
        target = debugger.CreateTarget(executable)
        if not target or not target.IsValid():
            raise RuntimeError("无法创建微信目标：%s" % executable)
        listener = lldb.SBListener("wcr-capture-listener")
        error = lldb.SBError()
        process = target.AttachToProcessWithID(listener, pid, error)
        if not process or not error.Success():
            message = error.GetCString() if error else "unknown error"
            raise RuntimeError("附加微信进程失败（PID=%d）：%s" % (pid, message))
        listener.StartListeningForEvents(
            process.GetBroadcaster(), lldb.SBProcess.eBroadcastBitStateChanged
        )
        event = lldb.SBEvent()
        while listener.PeekAtNextEvent(event):
            listener.GetNextEvent(event)
        breakpoint = target.BreakpointCreateByName("CCCryptorCreate")
        print("WCR_CAPTURE_READY", flush=True)
        if platform.machine() in ("arm64", "aarch64"):
            regs = ("x0", "x1", "x2", "x3", "x4", "x5")
        else:
            regs = ("rdi", "rsi", "rdx", "rcx", "r8", "r9")
        candidates = set()
        process.Continue()
        deadline = time.time() + timeout
        while time.time() < deadline:
            if len(wait_for) and wait_for <= set(matched):
                break
            if not listener.WaitForEvent(1, event):
                continue
            state = lldb.SBProcess.GetStateFromEvent(event)
            if state == lldb.eStateExited:
                break
            if state != lldb.eStateStopped:
                continue
            thread = process.GetSelectedThread()
            reason = thread.GetStopReason() if thread else lldb.eStopReasonInvalid
            frame = thread.GetFrameAtIndex(0)
            function_name = ""
            try:
                function_name = frame.GetFunctionName() or ""
                if not function_name:
                    function_name = frame.GetSymbol().GetName() or ""
            except Exception:
                function_name = ""
            is_crypto_frame = "CCCryptorCreate" in function_name
            if reason != lldb.eStopReasonBreakpoint and not is_crypto_frame:
                if reason in (lldb.eStopReasonException,):
                    break
                process.Continue()
                continue
            try:
                alg = frame.FindRegister(regs[1]).GetValueAsUnsigned()
                key_ptr = frame.FindRegister(regs[3]).GetValueAsUnsigned()
                key_len = frame.FindRegister(regs[4]).GetValueAsUnsigned()
            except Exception:
                alg = key_len = 0
                key_ptr = 0
            if alg == 0 and key_len == 32 and key_ptr:
                read_error = lldb.SBError()
                key = process.ReadMemory(key_ptr, 32, read_error)
                if key and len(key) == 32 and key not in candidates:
                    candidates.add(key)
                    for rel, page1 in targets.items():
                        if rel in matched:
                            continue
                        try:
                            wc._verify_page1(page1, key)
                        except wc.WechatDecryptError:
                            continue
                        matched[rel] = key.hex()
                        print("WCR_CAPTURE_MATCH %s" % rel, flush=True)
            process.Continue()
        else:
            timed_out = True
        if time.time() >= deadline and not (wait_for and wait_for <= set(matched)):
            timed_out = True
    finally:
        if process is not None and process.GetState() == lldb.eStateRunning:
            try:
                process.Stop()
                if listener is not None:
                    event = lldb.SBEvent()
                    stop_deadline = time.time() + 3
                    while time.time() < stop_deadline:
                        if listener.WaitForEvent(1, event):
                            if lldb.SBProcess.GetStateFromEvent(event) == lldb.eStateStopped:
                                break
            except Exception:
                pass
        if process is not None:
            try:
                process.Detach()
            except Exception:
                pass

    if matched:
        existing = {}
        if os.path.exists(out_path):
            try:
                with open(out_path, encoding="utf-8") as stream:
                    existing = json.load(stream)
                if not isinstance(existing, dict):
                    existing = {}
            except (OSError, json.JSONDecodeError):
                existing = {}
        for rel, key_hex in matched.items():
            existing[rel] = {"enc_key": key_hex}
        parent = os.path.dirname(os.path.abspath(out_path))
        os.makedirs(parent, mode=0o700, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(
            prefix=os.path.basename(out_path) + ".", suffix=".tmp", dir=parent
        )
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                json.dump(existing, stream, indent=2, ensure_ascii=False)
                stream.write("\n")
            os.replace(tmp_path, out_path)
            os.chmod(out_path, 0o600)
        except BaseException:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise
    missing = sorted(wait_for - set(matched))
    print(
        "WCR_CAPTURE_DONE matched=%d timed_out=%d missing=%s"
        % (len(matched), 1 if timed_out else 0, ",".join(missing)),
        flush=True,
    )
except Exception as exc:
    print("WCR_CAPTURE_ERROR %s" % str(exc).replace("\n", " "), flush=True)
'''


class CaptureError(ValueError):
    pass


def _home_dir():
    home = os.environ.get("HOME", "")
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user:
        import pwd
        try:
            pw_dir = pwd.getpwnam(sudo_user).pw_dir
            if pw_dir:
                home = pw_dir
        except KeyError:
            pass
    return home


def discover_db_dirs():
    home = _home_dir()
    if not home:
        return []
    patterns = [
        os.path.join(
            home, "Library/Containers/com.tencent.xinWeChat/Data/Documents/"
            "xwechat_files/*/db_storage"
        ),
        os.path.join(home, "Documents/xwechat_files/*/db_storage"),
    ]
    found = []
    for pattern in patterns:
        for candidate in sorted(glob.glob(pattern)):
            candidate_path = Path(candidate)
            if candidate_path.is_dir():
                resolved = str(candidate_path.resolve())
                if resolved not in found:
                    found.append(resolved)
    return found


def find_wechat_pid():
    result = subprocess.run(
        ["pgrep", "-x", "WeChat"], capture_output=True, text=True
    )
    pids = [int(item) for item in result.stdout.split() if item.isdigit()]
    if not pids:
        return None
    if len(pids) > 1:
        print(
            "[!] 发现多个微信进程 %s，使用第一个；可加 --pid 指定" % pids,
            file=sys.stderr,
        )
    return pids[0]


def collect_wait_for(db_dir, explicit):
    existing = set()
    for root, dirs, files in os.walk(db_dir):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            if not name.endswith(".db"):
                continue
            rel = os.path.relpath(os.path.join(root, name), db_dir).replace(os.sep, "/")
            existing.add(rel)
    if explicit:
        wait_for = []
        for item in explicit.split(","):
            rel = item.strip().replace("\\", "/")
            if not rel or rel.startswith("/") or ".." in rel.split("/"):
                raise CaptureError("--wait-for 包含无效相对路径：%s" % item)
            if rel not in existing:
                raise CaptureError("--wait-for 指定的数据库不存在：%s" % rel)
            if rel not in wait_for:
                wait_for.append(rel)
        if not wait_for:
            raise CaptureError("--wait-for 不能为空")
        return wait_for
    defaults = []
    for rel in ("contact/contact.db", "session/session.db"):
        if rel in existing:
            defaults.append(rel)
    defaults.extend(sorted(
        rel for rel in existing
        if rel.startswith("message/message_") and rel.endswith(".db")
        and rel[:-3].split("_")[-1].isdigit()
    ))
    return defaults


def _validate_db_dir(path):
    candidate = Path(os.path.expanduser(path)).resolve()
    if not candidate.is_dir():
        raise CaptureError("数据库目录不存在：%s" % candidate)
    return candidate


def capture(db_dir, output_path, pid=None, timeout=45.0, wait_for=None):
    db_dir = _validate_db_dir(db_dir)
    if timeout < 1 or timeout > 600:
        raise CaptureError("--timeout 必须在 1 到 600 秒之间")
    if pid is None:
        pid = find_wechat_pid()
        if pid is None:
            raise CaptureError("未找到运行中的微信进程（WeChat）")
    if type(pid) is not int or pid <= 0:
        raise CaptureError("--pid 无效")
    output_path = os.path.realpath(os.path.abspath(os.path.expanduser(output_path)))
    try:
        common = os.path.commonpath([str(db_dir), output_path])
    except ValueError:
        common = None
    if common == str(db_dir):
        raise CaptureError("密钥输出文件不能位于微信数据库目录内")
    if os.path.exists(output_path):
        try:
            with open(output_path, encoding="utf-8") as stream:
                existing = json.load(stream)
            if not isinstance(existing, dict):
                raise CaptureError("现有密钥文件格式无效：%s" % output_path)
        except json.JSONDecodeError as exc:
            raise CaptureError("现有密钥文件不是合法 JSON：%s" % output_path) from exc
        except OSError as exc:
            raise CaptureError("无法读取现有密钥文件：%s" % exc) from exc
    wait_list = collect_wait_for(str(db_dir), wait_for)
    if not wait_list:
        raise CaptureError("数据库目录中没有可捕获的目标数据库")
    try:
        executable = subprocess.run(
            ["ps", "-p", str(pid), "-o", "comm="],
            capture_output=True, text=True, check=False,
        ).stdout.strip()
    except OSError:
        executable = ""
    if not executable or not os.path.exists(executable):
        executable = "/Applications/WeChat.app/Contents/MacOS/WeChat"

    lldb = shutil.which("xcrun")
    if lldb:
        command_prefix = [lldb, "lldb", "-b"]
    else:
        lldb_bin = shutil.which("lldb")
        if not lldb_bin:
            raise CaptureError("未找到 lldb，请安装 Xcode Command Line Tools：xcode-select --install")
        command_prefix = [lldb_bin, "-b"]

    with tempfile.TemporaryDirectory(prefix="wcr-capture-") as tmp:
        os.chmod(tmp, 0o700)
        script_path = os.path.join(tmp, "capture_lldb.py")
        config_path = os.path.join(tmp, "capture.json")
        with open(script_path, "w", encoding="utf-8") as stream:
            stream.write(LLDB_SCRIPT)
        os.chmod(script_path, 0o600)
        config = {
            "db_dir": str(db_dir),
            "output": output_path,
            "pid": pid,
            "executable": executable,
            "timeout": timeout,
            "wait_for": wait_list,
            "tools_dir": str(Path(__file__).resolve().parent),
        }
        with open(config_path, "w", encoding="utf-8") as stream:
            json.dump(config, stream, ensure_ascii=False)
        os.chmod(config_path, 0o600)
        env = os.environ.copy()
        env["WCR_CAPTURE_CONFIG"] = config_path
        command = command_prefix + [
            "-o", "command script import %s" % script_path,
            "-o", "quit",
        ]
        print(
            "准备在 PID=%d 的微信进程断点捕获派生密钥；等待最多 %g 秒。\n"
            "请在等待期间在微信中切换到通讯录、搜索联系人或切换会话，"
            "以触发目标数据库解密。" % (pid, timeout),
            flush=True,
        )
        timed_out_external = False
        try:
            proc = subprocess.run(
                command, env=env, capture_output=True, text=True,
                timeout=timeout + 20, check=False,
            )
            output = (proc.stdout or "") + "\n" + (proc.stderr or "")
        except subprocess.TimeoutExpired as exc:
            timed_out_external = True
            raw_stdout = exc.stdout or ""
            output = (
                raw_stdout.decode("utf-8", "replace")
                if isinstance(raw_stdout, bytes) else raw_stdout
            )
            try:
                os.kill(pid, signal.SIGCONT)
            except OSError:
                pass
            print("[!] lldb 未在预期时间内退出，已尝试恢复微信进程", file=sys.stderr)

    matched = []
    done_line = ""
    error_line = ""
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("WCR_CAPTURE_MATCH "):
            rel = line[len("WCR_CAPTURE_MATCH "):].strip()
            if rel not in matched:
                matched.append(rel)
                print("[+] 已捕获并校验密钥：%s" % rel, flush=True)
        elif line.startswith("WCR_CAPTURE_DONE "):
            done_line = line
        elif line.startswith("WCR_CAPTURE_ERROR "):
            error_line = line[len("WCR_CAPTURE_ERROR "):].strip()
    if error_line:
        print("错误：%s" % error_line, file=sys.stderr)
        return 1
    if done_line:
        missing = ""
        timed_out = False
        for token in done_line.split():
            if token.startswith("missing="):
                missing = token[len("missing="):]
            if token == "timed_out=1":
                timed_out = True
        if missing:
            print(
                "[!] %s仍缺少密钥：%s；可在微信中触发这些数据库访问后重试"
                % ("等待超时，" if timed_out else "", missing),
                file=sys.stderr,
            )
    if not matched:
        if timed_out_external:
            print("错误：捕获超时且未得到密钥", file=sys.stderr)
        else:
            tail = "\n".join(output.strip().splitlines()[-8:])
            print("错误：未捕获到任何密钥\n%s" % tail, file=sys.stderr)
        return 1
    print("密钥已写入 %s（权限 0600）" % output_path, flush=True)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="通过 LLDB 断点捕获微信 4.1+ 运行期数据库密钥（只读、本地）"
    )
    parser.add_argument("--db-dir", help="微信账号的 db_storage 目录；省略时自动检测")
    parser.add_argument("--output", default="all_keys.json", help="密钥输出 JSON（默认 all_keys.json）")
    parser.add_argument("--pid", type=int, help="微信进程 PID（默认自动查找 WeChat）")
    parser.add_argument("--timeout", type=float, default=45.0, help="等待密钥捕获的秒数")
    parser.add_argument(
        "--wait-for",
        help="需要全部捕获后才提前退出的数据库相对路径，逗号分隔；默认 contact/session/message_*",
    )
    args = parser.parse_args(argv)
    try:
        db_dir = args.db_dir
        if not db_dir:
            dirs = discover_db_dirs()
            if not dirs:
                raise CaptureError("未找到微信数据库目录，请用 --db-dir 指定账号的 db_storage")
            if len(dirs) > 1:
                raise CaptureError(
                    "检测到多个微信账号，请用 --db-dir 指定一个：\n" + "\n".join(dirs)
                )
            db_dir = dirs[0]
        return capture(
            db_dir, args.output, pid=args.pid, timeout=args.timeout,
            wait_for=args.wait_for,
        )
    except (CaptureError, OSError) as exc:
        print("错误：%s" % exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
