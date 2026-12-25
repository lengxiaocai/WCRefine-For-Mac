"""解析并解密本机微信图片消息的 .dat 文件，输出可供 AI/视觉模型读取的图片路径。

参考社区对微信 4.x `.dat` 格式的公开分析：
- 旧格式：单字节 XOR；
- V1：AES-128-ECB + XOR，固定 AES key；
- V2（2025-08+）：AES-128-ECB + 明文段 + XOR。

macOS 微信 4.1+ 的 V2 图片密钥可从本机磁盘派生，无需读取进程内存：
    xor_key = uin & 0xFF
    aes_key = MD5(str(uin) + normalized_wxid).hexdigest()[:16]  # ASCII
其中 uin 来自 app_data/net/kvcomm/key_<uin>_*.statistic 文件名；派生出的
AES key 用 V2 `.dat` 文件头密文做图像 magic 交叉验证后才接受。

安全边界：
- 只读取本机微信文件；不修改微信目录、不联网。
- 解密后的图片写入调用方指定/默认的私有目录（0700，文件 0600），属于
  明文敏感数据；调用方应自行清理。
- 不主动查看图片内容；仅验证格式并返回本地路径。
"""

import ctypes
import glob
import hashlib
import os
import re
import struct
import subprocess
import tempfile
from pathlib import Path

__all__ = [
    "WechatImageError",
    "ImageResolver",
    "derive_image_keys",
    "decode_dat_file",
    "extract_md5_from_packed_info",
    "find_image_dat_files",
]

V2_MAGIC = b"\x07\x08V2\x08\x07"
V1_MAGIC = b"\x07\x08V1\x08\x07"
V1_FIXED_AES_KEY = b"cfcd208495d565ef"
_IMAGE_MAGICS = (
    b"\xff\xd8\xff",
    b"\x89\x50\x4e\x47",
    b"GIF",
    b"RIFF",
    b"wxgf",
)
_STANDARD_FORMATS = ("jpg", "png", "gif", "webp", "bmp", "tif")
_KVCOMM_RE = re.compile(r"^key_(\d+)_.+\.statistic$", re.IGNORECASE)
_WXID_SUFFIX_RE = re.compile(r"^(.+)_([A-Za-z0-9]{4})$")
_MD5_RE = re.compile(r"[0-9a-f]{32}")


class WechatImageError(ValueError):
    """图片消息、密钥派生、.dat 解密或输出路径不符合预期。"""


_crypt = None


def _commoncrypto():
    global _crypt
    if _crypt is None:
        lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        fn = lib.CCCrypt
        fn.restype = ctypes.c_int32
        fn.argtypes = [
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_uint32,
            ctypes.c_void_p,
            ctypes.c_size_t,
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_size_t,
            ctypes.c_void_p,
            ctypes.c_size_t,
            ctypes.POINTER(ctypes.c_size_t),
        ]
        _crypt = fn
    return _crypt


def _aes_ecb_decrypt(key, data):
    if not isinstance(key, (bytes, bytearray)) or len(key) != 16:
        raise WechatImageError("图片 AES key 必须是 16 字节")
    if not isinstance(data, (bytes, bytearray)) or len(data) % 16:
        raise WechatImageError("AES-ECB 密文长度必须是 16 的倍数")
    if not data:
        return b""
    out = ctypes.create_string_buffer(len(data))
    moved = ctypes.c_size_t(0)
    # kCCDecrypt=1, kCCAlgorithmAES=0, kCCOptionECBMode=2（无 padding）
    status = _commoncrypto()(
        1, 0, 2, bytes(key), len(key), None,
        bytes(data), len(data), out, len(out), ctypes.byref(moved),
    )
    if status != 0 or moved.value != len(data):
        raise WechatImageError("CommonCrypto AES-ECB 解密失败（状态 %d）" % status)
    return out.raw[:moved.value]


def _unpad_pkcs7(data):
    if not data:
        raise WechatImageError("AES 解密结果为空")
    pad = data[-1]
    if 1 <= pad <= 16 and data[-pad:] == bytes([pad]) * pad:
        return data[:-pad]
    raise WechatImageError("AES 解密 PKCS7 填充无效")


def normalize_wxid(account_id):
    value = (account_id or "").strip()
    if not value:
        return ""
    if value.lower().startswith("wxid_"):
        match = re.match(r"^(wxid_[^_]+)", value, re.IGNORECASE)
        return match.group(1) if match else value
    match = _WXID_SUFFIX_RE.fullmatch(value)
    return match.group(1) if match else value


def _account_paths(account_path):
    path = Path(os.path.expanduser(os.fspath(account_path))).absolute()
    if path.name == "db_storage" and path.is_dir():
        return path, path.parent
    if (path / "db_storage").is_dir():
        return path / "db_storage", path
    raise WechatImageError("未找到微信账号的 db_storage 目录：%s" % path)


def _kvcomm_candidates(db_storage):
    parts = str(db_storage).rstrip(os.sep).split(os.sep)
    candidates = []
    if "xwechat_files" in parts:
        idx = parts.index("xwechat_files")
        documents_root = os.sep.join(parts[:idx])
        if not documents_root:
            documents_root = os.sep
        candidates.extend([
            os.path.join(documents_root, "app_data", "net", "kvcomm"),
            os.path.join(documents_root, "xwechat", "net", "kvcomm"),
        ])
        if idx >= 1:
            container_root = os.sep.join(parts[:idx - 1])
            if not container_root:
                container_root = os.sep
            candidates.extend([
                os.path.join(
                    container_root, "Library", "Application Support",
                    "com.tencent.xinWeChat", "xwechat", "net", "kvcomm",
                ),
                os.path.join(
                    container_root, "Library", "Application Support",
                    "com.tencent.xinWeChat", "net", "kvcomm",
                ),
            ])
    candidates.append(os.path.join(
        os.path.expanduser("~"),
        "Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/net/kvcomm",
    ))
    deduped = []
    seen = set()
    for candidate in candidates:
        if candidate not in seen:
            seen.add(candidate)
            deduped.append(candidate)
    return deduped


def _kvcomm_codes(kvcomm_dir):
    codes = set()
    try:
        names = os.listdir(kvcomm_dir)
    except OSError:
        return []
    for name in names:
        match = _KVCOMM_RE.match(name)
        if not match:
            continue
        try:
            code = int(match.group(1))
        except ValueError:
            continue
        if 0 < code <= 0xFFFFFFFF:
            codes.add(code)
    return sorted(codes)


def _wxid_candidates(account_root):
    raw = Path(account_root).name
    candidates = [raw] if raw else []
    normalized = normalize_wxid(raw)
    if normalized and normalized not in candidates:
        candidates.append(normalized)
    return candidates


def _find_v2_templates(attach_dir, max_templates=3, max_files=96):
    if not os.path.isdir(attach_dir):
        return []
    for suffix in ("_t.dat", ".dat"):
        out = []
        seen = set()
        examined = 0
        for root, dirs, files in os.walk(attach_dir):
            dirs.sort()
            for name in sorted(files):
                if not name.endswith(suffix):
                    continue
                examined += 1
                try:
                    with open(os.path.join(root, name), "rb") as stream:
                        head = stream.read(0x20)
                except OSError:
                    continue
                if len(head) >= 0x1F and head[:6] == V2_MAGIC:
                    template = head[0xF:0x1F]
                    if template not in seen:
                        seen.add(template)
                        out.append(template)
                        if len(out) >= max_templates:
                            return out
                if examined >= max_files and out:
                    return out
        if out:
            return out
    return []


def _verify_aes_key(aes_key, template):
    try:
        decrypted = _aes_ecb_decrypt(aes_key.encode("ascii")[:16], template)
    except (WechatImageError, UnicodeEncodeError):
        return False
    return any(decrypted.startswith(magic) for magic in _IMAGE_MAGICS)


def derive_image_keys(account_path, kvcomm_dir=None):
    """从本机 kvcomm 缓存文件名派生并验证 V2 图片 AES/XOR key。"""
    db_storage, account_root = _account_paths(account_path)
    attach_dir = account_root / "msg" / "attach"
    templates = _find_v2_templates(str(attach_dir))
    if not templates:
        raise WechatImageError(
            "在 %s 下找不到 V2 图片模板；请先在微信中查看 1-2 张图片" % attach_dir
        )
    if kvcomm_dir is not None:
        candidates = [os.path.expanduser(kvcomm_dir)]
    else:
        candidates = _kvcomm_candidates(str(db_storage))
    kv_dir = next((item for item in candidates if os.path.isdir(item)), None)
    if not kv_dir:
        raise WechatImageError(
            "未找到 kvcomm 缓存目录，无法派生 V2 图片密钥"
        )
    codes = _kvcomm_codes(kv_dir)
    if not codes:
        raise WechatImageError("kvcomm 目录缺少 key_<uin>_*.statistic 文件")
    wxids = _wxid_candidates(account_root)
    if not wxids:
        raise WechatImageError("无法从账号目录名推断 wxid")
    for wxid in wxids:
        for code in codes:
            xor_key = code & 0xFF
            aes_key = hashlib.md5(
                ("%d%s" % (code, wxid)).encode("utf-8")
            ).hexdigest()[:16]
            if all(_verify_aes_key(aes_key, template) for template in templates):
                return {
                    "uin": code,
                    "wxid": wxid,
                    "aes_key": aes_key,
                    "xor_key": xor_key,
                }
    raise WechatImageError("kvcomm 中的 uin 候选均未通过 V2 图片模板校验")


def _detect_format(data):
    if data[:3] == b"\xff\xd8\xff":
        return "jpg"
    if data[:4] == b"\x89PNG":
        return "png"
    if data[:3] == b"GIF":
        return "gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if data[:2] == b"BM":
        return "bmp"
    if data[:4] == b"II*\x00":
        return "tif"
    if data[:4] == b"wxgf":
        return "wxgf"
    return "bin"


def _decode_old_xor(data):
    if len(data) < 16:
        raise WechatImageError("图片 .dat 文件太小")
    magics = (
        (b"\xff\xd8\xff", "jpg"),
        (b"\x89\x50\x4e\x47", "png"),
        (b"GIF", "gif"),
        (b"RIFF", "webp"),
        (b"BM", "bmp"),
        (b"II*\x00", "tif"),
    )
    header = data[:16]
    for magic, fmt in magics:
        if magic[0] == 0:
            continue
        key = header[0] ^ magic[0]
        if all((header[i] ^ key) == magic[i] for i in range(len(magic))):
            if fmt == "webp" and len(data) >= 12:
                dec_head = bytes(b ^ key for b in data[:12])
                if dec_head[8:12] != b"WEBP":
                    continue
            return bytes(b ^ key for b in data), fmt
    raise WechatImageError("无法识别图片 .dat 加密格式或 XOR key")


def decode_dat_file(dat_path, aes_key=None, xor_key=None):
    """解密单个 .dat 图片，返回 (明文字节, 格式)。"""
    try:
        with open(dat_path, "rb") as stream:
            data = stream.read()
    except OSError as exc:
        raise WechatImageError("无法读取图片文件：%s" % exc) from exc
    if len(data) < 15:
        raise WechatImageError("图片 .dat 文件太小")
    sig = data[:6]
    if sig in (V2_MAGIC, V1_MAGIC):
        if sig == V1_MAGIC:
            key = V1_FIXED_AES_KEY
        else:
            if aes_key is None:
                raise WechatImageError("V2 图片需要 AES key")
            key = (
                aes_key.encode("ascii")[:16]
                if isinstance(aes_key, str) else bytes(aes_key)[:16]
            )
        if len(key) != 16:
            raise WechatImageError("图片 AES key 长度无效")
        if xor_key is None:
            raise WechatImageError("图片需要 XOR key")
        if type(xor_key) is not int or not 0 <= xor_key <= 255:
            raise WechatImageError("图片 XOR key 无效")
        aes_size, xor_size = struct.unpack_from("<LL", data, 6)
        aligned = ((aes_size // 16) + 1) * 16
        if aes_size <= 0 or xor_size < 0 or 15 + aligned + xor_size > len(data):
            raise WechatImageError("图片 .dat 长度字段无效")
        decrypted = _unpad_pkcs7(_aes_ecb_decrypt(key, data[15:15 + aligned]))
        offset = 15 + aligned
        raw_end = len(data) - xor_size
        if raw_end < offset:
            raise WechatImageError("图片 .dat 明文段范围无效")
        raw = data[offset:raw_end]
        xor_part = bytes(b ^ xor_key for b in data[raw_end:])
        result = decrypted + raw + xor_part
        return result, _detect_format(result)
    return _decode_old_xor(data)


def extract_md5_from_packed_info(blob):
    """从 packed_info_data 或消息文本中提取 32 位 hex 文件 MD5。"""
    if blob is None:
        return None
    if isinstance(blob, str):
        text = blob.lower()
        matches = _MD5_RE.findall(text)
        return matches[0] if matches else None
    if not isinstance(blob, (bytes, bytearray)):
        return None
    raw = bytes(blob)
    marker = b"\x12\x22\x0a\x20"
    idx = raw.find(marker)
    if idx >= 0 and idx + len(marker) + 32 <= len(raw):
        candidate = raw[idx + len(marker):idx + len(marker) + 32]
        try:
            text = candidate.decode("ascii").lower()
            if _MD5_RE.fullmatch(text) and int(text, 16) >= 0:
                return text
        except (UnicodeDecodeError, ValueError):
            pass
    matches = _MD5_RE.findall(raw.decode("ascii", errors="ignore").lower())
    return matches[0] if matches else None


def find_image_dat_files(account_path, username, md5, *, session_only=False):
    """按发送者目录优先、全局兜底的顺序返回物理 .dat 路径列表。"""
    md5 = (md5 or "").lower()
    if not _MD5_RE.fullmatch(md5):
        raise WechatImageError("图片 MD5 格式无效")
    _db_storage, account_root = _account_paths(account_path)
    attach_dir = account_root / "msg" / "attach"
    if not attach_dir.is_dir():
        return []
    owner_hash = hashlib.md5(username.encode("utf-8")).hexdigest()
    patterns = []
    if username and username != "@chatroom":
        patterns.append(str(attach_dir / owner_hash / "*" / "Img" / (md5 + "*.dat")))
    if not session_only:
        patterns.append(str(attach_dir / "*" / "*" / "Img" / (md5 + "*.dat")))
    found = []
    seen = set()
    for pattern in patterns:
        for path in sorted(glob.glob(pattern)):
            if path in seen:
                continue
            candidate = Path(path)
            if candidate.is_symlink() or not candidate.is_file():
                continue
            seen.add(path)
            found.append(path)
        if found:
            break

    def rank(path):
        name = os.path.basename(path)
        stem = name[:-4]
        if stem.endswith("_h"):
            return (0, path)
        if stem.endswith("_t"):
            return (2, path)
        return (1, path)
    found.sort(key=rank)
    return found


def _wxgf_preview(payload):
    """Decode the main HEVC still locally, with no temporary plaintext files."""
    if not payload.startswith(b"wxgf") or len(payload) > 32 * 1024 * 1024:
        return None
    # A WXGF may contain a separate tiny auxiliary picture. Start at the
    # largest Annex B stream, never feed the container header to the decoder.
    starts = [m.start() for m in re.finditer(b"\x00\x00\x00\x01\x40\x01", payload)]
    if not starts:
        return None
    start, end = max(zip(starts, starts[1:] + [len(payload)]), key=lambda pair: pair[1] - pair[0])
    # launchd does not inherit the user's Homebrew PATH.
    binary = next((p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg")
                   if os.access(p, os.X_OK)), None)
    if not binary:
        return None
    try:
        result = subprocess.run(
            [binary, "-nostdin", "-loglevel", "error", "-threads", "1", "-max_pixels", "40000000",
             "-protocol_whitelist", "pipe", "-f", "hevc", "-i", "pipe:0", "-frames:v", "1",
             "-threads", "1", "-f", "image2pipe", "-c:v", "mjpeg", "-q:v", "2", "pipe:1"],
            input=payload[start:end], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=6, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode == 0 and result.stdout.startswith(b"\xff\xd8\xff") and result.stdout.endswith(b"\xff\xd9"):
        return result.stdout
    return None


class ImageResolver:
    """把一条图片消息解析为物理 .dat 路径并解密为标准图片文件。"""

    def __init__(self, account_path, target_username, output_dir):
        if not isinstance(target_username, str) or not target_username or "\x00" in target_username:
            raise WechatImageError("target_username 无效")
        self.db_storage, self.account_root = _account_paths(account_path)
        self.target_username = target_username
        output_path = Path(os.path.expanduser(os.fspath(output_dir))).absolute()
        try:
            common = os.path.commonpath(
                [str(self.account_root.resolve()), str(output_path.resolve())]
            )
        except ValueError:
            common = None
        if common == str(self.account_root.resolve()):
            raise WechatImageError("图片输出目录不能位于微信账号数据目录内")
        self.output_dir = output_path
        self._keys = None
        self._key_error = None

    def _ensure_keys(self):
        if self._keys is not None:
            return self._keys
        if self._key_error is not None:
            raise WechatImageError(self._key_error)
        try:
            self._keys = derive_image_keys(self.db_storage)
        except WechatImageError as exc:
            self._key_error = str(exc)
            raise
        return self._keys

    def _write_output(self, md5, fmt, payload):
        self.output_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.output_dir, 0o700)
        output_path = self.output_dir / ("%s.%s" % (md5, fmt))
        fd, tmp_path = tempfile.mkstemp(
            prefix=md5 + ".", suffix=".tmp", dir=str(self.output_dir)
        )
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "wb") as stream:
                stream.write(payload)
            os.replace(tmp_path, output_path)
            os.chmod(output_path, 0o600)
        except BaseException:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise
        return str(output_path)

    def resolve(self, local_id=None, packed_info_data=None, content_text=None, *,
                in_memory=False, thumbnail=False, session_only=False):
        md5 = (
            extract_md5_from_packed_info(packed_info_data)
            or extract_md5_from_packed_info(content_text)
        )
        if not md5:
            return {
                "kind": "image",
                "image_error": "无法从图片消息解析文件 MD5",
            }
        dat_paths = find_image_dat_files(
            self.db_storage, self.target_username, md5, session_only=session_only
        )
        if session_only:
            directory = self.account_root.resolve() / "msg" / "attach" / hashlib.md5(
                self.target_username.encode("utf-8")).hexdigest()
            dat_paths = [p for p in dat_paths if directory in Path(p).resolve().parents]
            if in_memory:
                # A cached bubble is larger than the tiny thumbnail, but is not an original.
                root = self.account_root.resolve()
                for bubble in (root / "cache").glob("*/Message/" + directory.name + "/Bubble/" + md5 + "_b.dat"):
                    if (not bubble.is_symlink() and bubble.is_file() and bubble.resolve() == bubble
                            and re.fullmatch(r"\d{4}-\d{2}", bubble.parents[3].name)):
                        dat_paths.append(str(bubble))
                dat_paths.sort(key=lambda name: name.endswith("_t.dat"))
        if thumbnail:
            dat_paths.sort(key=lambda name: not name.endswith("_t.dat"))
        base = {
            "kind": "image",
            "image_md5": md5,
            "image_dat_paths": dat_paths,
        }
        if not dat_paths:
            base["image_error"] = "未找到对应的图片 .dat 文件"
            return base
        keys = None
        key_error = None
        try:
            keys = self._ensure_keys()
        except WechatImageError as exc:
            key_error = str(exc)
        last_error = None
        saw_wxgf = False
        for dat_path in dat_paths:
            try:
                payload, fmt = decode_dat_file(
                    dat_path,
                    aes_key=keys["aes_key"] if keys else None,
                    xor_key=keys["xor_key"] if keys else None,
                )
            except WechatImageError as exc:
                last_error = str(exc)
                continue
            if fmt == "wxgf":
                saw_wxgf = True
                jpeg = _wxgf_preview(payload) if in_memory else None
                if not jpeg:
                    continue
                payload, fmt = jpeg, "jpg"
            if fmt not in _STANDARD_FORMATS:
                last_error = "解密结果不是可识别的图片格式：%s" % fmt
                continue
            if in_memory:
                return {"image_bytes": payload, "image_format": fmt,
                        "original": dat_path.endswith("_h.dat"),
                        "thumbnail": dat_path.endswith(("_t.dat", "_b.dat")),
                        "bubble": dat_path.endswith("_b.dat"),
                        "unsupported": saw_wxgf and dat_path.endswith(("_t.dat", "_b.dat"))}
            try:
                output_path = self._write_output(md5, fmt, payload)
            except OSError as exc:
                base["image_error"] = "写入解密图片失败：%s" % exc
                return base
            base.update({
                "image_path": output_path,
                "image_format": fmt,
                "image_source_path": dat_path,
            })
            return base
        if key_error:
            base["image_error"] = key_error
        elif saw_wxgf:
            base["image_error"] = "图片为 wxgf/HEVC 格式，未找到可用的标准图片副本"
        else:
            base["image_error"] = last_error or "图片解密失败"
        return base
