"""只读解密微信 4.x（macOS）的 SQLCipher 4 数据库。

实现参考自 https://github.com/9Ashwin/wechat-mac-extract 的
decrypt_db.py / key_utils.py，仅保留本机离线所需部分：

- SQLCipher 4，AES-256-CBC（每页独立 IV）、HMAC-SHA512、reserve=80、
  page_size=4096，mac_key = PBKDF2-HMAC-SHA512(enc_key, salt ^ 0x3a, 2)。
- AES 由系统自带 CommonCrypto 完成（ctypes 调用），不依赖 PyCryptodome，
  不需要安装第三方 Python 包。
- 只读输入文件；输出文件以 0600 权限创建。不联网、不打印密钥内容。

密钥文件由 build/wechat-find-keys 生成，格式为：
    {"message/message_0.db": {"enc_key": "<64 hex>"}, ...}
相对路径指向账号目录下的 db_storage。
"""

import argparse
import ctypes
import hashlib
import hmac
import json
import os
import posixpath
import stat
import struct
import sys
from urllib.parse import quote

__all__ = [
    "WechatDecryptError",
    "is_plaintext_sqlite",
    "derive_mac_key",
    "decrypt_database",
    "decrypt_wal",
    "decrypt_database_with_wal",
    "strip_key_metadata",
    "get_key_info",
    "load_keys",
]

PAGE_SZ = 4096
KEY_SZ = 32
SALT_SZ = 16
IV_SZ = 16
HMAC_SZ = 64
RESERVE_SZ = 80  # IV(16) + HMAC(64)
SQLITE_HDR = b"SQLite format 3\x00"
WAL_HEADER_SZ = 32
WAL_FRAME_HEADER_SZ = 24


class WechatDecryptError(ValueError):
    """数据库、密钥文件或 SQLCipher 页面校验失败。"""


_commoncrypto = None


def _get_commoncrypto():
    global _commoncrypto
    if _commoncrypto is None:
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
        _commoncrypto = fn
    return _commoncrypto


# kCCEncrypt = 0, kCCDecrypt = 1
# kCCAlgorithmAES = 0, options = 0（CBC，无填充；SQLCipher 页面已按 16 字节对齐）
_kCCEncrypt = 0
_kCCDecrypt = 1
_kCCAlgorithmAES = 0


def _aes_cbc(operation, key, iv, data):
    if not isinstance(key, (bytes, bytearray)) or len(key) != KEY_SZ:
        raise WechatDecryptError("AES 密钥长度必须是 32 字节")
    if not isinstance(iv, (bytes, bytearray)) or len(iv) != IV_SZ:
        raise WechatDecryptError("AES IV 长度必须是 16 字节")
    if not isinstance(data, (bytes, bytearray)) or len(data) % 16:
        raise WechatDecryptError("AES 密文长度必须是 16 的倍数")
    if not data:
        return b""
    out = ctypes.create_string_buffer(len(data))
    moved = ctypes.c_size_t(0)
    status = _get_commoncrypto()(
        operation,
        _kCCAlgorithmAES,
        0,
        ctypes.c_char_p(bytes(key)),
        len(key),
        ctypes.c_char_p(bytes(iv)),
        ctypes.c_char_p(bytes(data)),
        len(data),
        out,
        len(out),
        ctypes.byref(moved),
    )
    if status != 0 or moved.value != len(data):
        raise WechatDecryptError("CommonCrypto AES 调用失败（状态 %d）" % status)
    return out.raw[:moved.value]


def derive_mac_key(enc_key, salt):
    """从 enc_key 派生 SQLCipher 4 的 HMAC 密钥。"""
    if not isinstance(enc_key, (bytes, bytearray)) or len(enc_key) != KEY_SZ:
        raise WechatDecryptError("enc_key 长度必须是 32 字节")
    if not isinstance(salt, (bytes, bytearray)) or len(salt) != SALT_SZ:
        raise WechatDecryptError("salt 长度必须是 16 字节")
    mac_salt = bytes(b ^ 0x3A for b in salt)
    return hashlib.pbkdf2_hmac("sha512", bytes(enc_key), mac_salt, 2, dklen=KEY_SZ)


def is_plaintext_sqlite(db_path):
    """判断文件是否是未加密的 SQLite 数据库。"""
    try:
        with open(db_path, "rb") as stream:
            return stream.read(16) == SQLITE_HDR
    except OSError:
        return False


def _decrypt_page(enc_key, page_data, pgno):
    if len(page_data) != PAGE_SZ:
        raise WechatDecryptError("第 %d 页大小不是 %d 字节" % (pgno, PAGE_SZ))
    iv_start = PAGE_SZ - RESERVE_SZ
    iv = page_data[iv_start : iv_start + IV_SZ]
    if pgno == 1:
        encrypted = page_data[SALT_SZ:iv_start]
        decrypted = _aes_cbc(_kCCDecrypt, enc_key, iv, encrypted)
        return SQLITE_HDR + decrypted + b"\x00" * RESERVE_SZ
    encrypted = page_data[:iv_start]
    decrypted = _aes_cbc(_kCCDecrypt, enc_key, iv, encrypted)
    return decrypted + b"\x00" * RESERVE_SZ


def _verify_page1(page1, enc_key):
    if len(page1) != PAGE_SZ:
        raise WechatDecryptError("数据库首页不足 %d 字节" % PAGE_SZ)
    salt = page1[:SALT_SZ]
    mac_key = derive_mac_key(enc_key, salt)
    hmac_data = page1[SALT_SZ : PAGE_SZ - RESERVE_SZ + IV_SZ]
    stored_hmac = page1[PAGE_SZ - HMAC_SZ :]
    digest = hmac.new(mac_key, hmac_data, hashlib.sha512)
    digest.update(struct.pack("<I", 1))
    if not hmac.compare_digest(digest.digest(), stored_hmac):
        raise WechatDecryptError(
            "Page 1 HMAC 验证失败（密钥不匹配、不是微信 SQLCipher 4 数据库或文件损坏）"
        )


def _read_page1(db_path):
    with open(db_path, "rb") as stream:
        return stream.read(PAGE_SZ)


def decrypt_database(db_path, out_path, enc_key):
    """把单个 SQLCipher 4 数据库解密到 out_path，返回解密页数。"""
    if not isinstance(enc_key, (bytes, bytearray)) or len(enc_key) != KEY_SZ:
        raise WechatDecryptError("enc_key 长度必须是 32 字节")
    enc_key = bytes(enc_key)
    if os.path.realpath(out_path) == os.path.realpath(db_path):
        raise WechatDecryptError("输出路径不能覆盖输入数据库")

    file_size = os.path.getsize(db_path)
    if file_size < PAGE_SZ:
        raise WechatDecryptError("数据库文件太小：%s" % db_path)

    page1 = _read_page1(db_path)
    _verify_page1(page1, enc_key)

    total_pages = (file_size + PAGE_SZ - 1) // PAGE_SZ
    out_dir = os.path.dirname(os.path.abspath(out_path))
    if out_dir:
        os.makedirs(out_dir, mode=0o700, exist_ok=True)
    fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "wb") as fout, open(db_path, "rb") as fin:
            for pgno in range(1, total_pages + 1):
                page = fin.read(PAGE_SZ)
                if len(page) < PAGE_SZ:
                    page = page + b"\x00" * (PAGE_SZ - len(page))
                fout.write(_decrypt_page(enc_key, page, pgno))
        os.chmod(out_path, 0o600)
    except BaseException:
        try:
            os.unlink(out_path)
        except OSError:
            pass
        raise
    return total_pages


def decrypt_wal(wal_path, decrypted_path, enc_key):
    """把 -wal 日志中的已提交页面回放到解密后的数据库，返回回放页数。"""
    if not os.path.exists(wal_path):
        return 0
    if not isinstance(enc_key, (bytes, bytearray)) or len(enc_key) != KEY_SZ:
        raise WechatDecryptError("enc_key 长度必须是 32 字节")
    wal_size = os.path.getsize(wal_path)
    if wal_size <= WAL_HEADER_SZ:
        return 0
    frame_size = WAL_FRAME_HEADER_SZ + PAGE_SZ
    patched = 0
    with open(wal_path, "rb") as wf, open(decrypted_path, "r+b") as df:
        wal_hdr = wf.read(WAL_HEADER_SZ)
        if len(wal_hdr) < WAL_HEADER_SZ:
            return 0
        wal_salt1 = struct.unpack(">I", wal_hdr[16:20])[0]
        wal_salt2 = struct.unpack(">I", wal_hdr[20:24])[0]
        while wf.tell() + frame_size <= wal_size:
            fh = wf.read(WAL_FRAME_HEADER_SZ)
            if len(fh) < WAL_FRAME_HEADER_SZ:
                break
            pgno = struct.unpack(">I", fh[0:4])[0]
            frame_salt1 = struct.unpack(">I", fh[8:12])[0]
            frame_salt2 = struct.unpack(">I", fh[12:16])[0]
            encrypted_page = wf.read(PAGE_SZ)
            if len(encrypted_page) < PAGE_SZ:
                break
            if pgno == 0 or pgno > 1000000:
                continue
            if frame_salt1 != wal_salt1 or frame_salt2 != wal_salt2:
                continue
            decrypted = _decrypt_page(bytes(enc_key), encrypted_page, pgno)
            df.seek((pgno - 1) * PAGE_SZ)
            df.write(decrypted)
            patched += 1
    return patched


def decrypt_database_with_wal(db_path, out_path, enc_key):
    """解密数据库并回放同名 -wal；返回 (页数, 回放页数)。"""
    pages = decrypt_database(db_path, out_path, enc_key)
    try:
        patched = decrypt_wal(db_path + "-wal", out_path, enc_key)
    except BaseException:
        try:
            os.unlink(out_path)
        except OSError:
            pass
        raise
    return pages, patched


def strip_key_metadata(keys):
    """移除密钥文件中下划线开头的元数据，返回新的映射。"""
    if not isinstance(keys, dict):
        raise WechatDecryptError("密钥文件顶层必须是对象")
    return {k: v for k, v in keys.items() if isinstance(k, str) and not k.startswith("_")}


def _is_safe_rel_path(path):
    if not isinstance(path, str) or not path or "\x00" in path:
        return False
    normalized = path.replace("\\", "/")
    if normalized.startswith("/"):
        return False
    parts = posixpath.normpath(normalized).split("/")
    return ".." not in parts and normalized == posixpath.normpath(normalized)


def _key_path_variants(rel_path):
    normalized = rel_path.replace("\\", "/")
    variants = []
    for candidate in (
        rel_path,
        normalized,
        normalized.replace("/", "\\"),
        normalized.replace("/", os.sep),
    ):
        if candidate not in variants:
            variants.append(candidate)
    return variants


def get_key_info(keys, rel_path):
    """按相对路径查找数据库密钥；拒绝包含 .. 或绝对路径的键。"""
    if not _is_safe_rel_path(rel_path):
        return None
    for candidate in _key_path_variants(rel_path):
        if candidate in keys and not candidate.startswith("_"):
            return keys[candidate]
    return None


def _decode_enc_key(key_info, rel_path):
    if not isinstance(key_info, dict):
        raise WechatDecryptError("密钥条目格式无效：%s" % rel_path)
    enc_hex = key_info.get("enc_key")
    if not isinstance(enc_hex, str) or len(enc_hex) != 64:
        raise WechatDecryptError("密钥条目缺少 64 位十六进制 enc_key：%s" % rel_path)
    try:
        enc_key = bytes.fromhex(enc_hex)
    except ValueError as exc:
        raise WechatDecryptError("enc_key 不是合法十六进制：%s" % rel_path) from exc
    if len(enc_key) != KEY_SZ:
        raise WechatDecryptError("enc_key 长度无效：%s" % rel_path)
    return enc_key


def load_keys(keys_path):
    """读取 all_keys.json；只做本地校验，不输出密钥内容。"""
    try:
        with open(os.path.expanduser(os.fspath(keys_path)), encoding="utf-8") as stream:
            raw = json.load(stream)
    except OSError as exc:
        raise WechatDecryptError("无法读取密钥文件：%s" % exc) from exc
    except json.JSONDecodeError as exc:
        raise WechatDecryptError("密钥文件不是合法 JSON：%s" % exc) from exc
    keys = strip_key_metadata(raw)
    for rel_path, key_info in keys.items():
        _decode_enc_key(key_info, rel_path)
    return keys


def resolve_enc_key(keys, rel_path):
    key_info = get_key_info(keys, rel_path)
    if key_info is None:
        raise WechatDecryptError(
            "密钥文件中没有 %s 的密钥；请对当前微信进程重新运行 build/wechat-find-keys"
            % rel_path
        )
    return _decode_enc_key(key_info, rel_path)


def _safe_target_rel(db_rel):
    if not isinstance(db_rel, str) or not db_rel or "\x00" in db_rel:
        raise WechatDecryptError("数据库相对路径无效")
    rel = db_rel.replace("\\", "/").lstrip("/")
    norm = posixpath.normpath(rel)
    if not norm or norm == "." or norm.startswith("..") or posixpath.isabs(norm):
        raise WechatDecryptError("不安全的数据库相对路径：%s" % db_rel)
    if not norm.endswith(".db") or norm.endswith("-wal") or norm.endswith("-shm"):
        raise WechatDecryptError("目标不是普通 .db 文件：%s" % norm)
    return norm


def _collect_db_files(db_dir, targets=None):
    db_dir = os.path.abspath(db_dir)
    if not os.path.isdir(db_dir):
        raise WechatDecryptError("数据库目录不存在：%s" % db_dir)
    if targets:
        found = []
        for target in targets:
            rel = _safe_target_rel(target)
            path = os.path.join(db_dir, rel)
            try:
                info = os.lstat(path)
            except OSError as exc:
                raise WechatDecryptError("目标数据库不存在：%s" % rel) from exc
            if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
                raise WechatDecryptError("目标必须是普通文件：%s" % rel)
            found.append((rel, path, info.st_size))
        return found

    files = []
    for root, dirs, names in os.walk(db_dir):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for name in sorted(names):
            if not name.endswith(".db") or name.endswith("-wal") or name.endswith("-shm"):
                continue
            path = os.path.join(root, name)
            try:
                info = os.lstat(path)
            except OSError:
                continue
            if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
                continue
            rel = os.path.relpath(path, db_dir).replace(os.sep, "/")
            files.append((rel, path, info.st_size))
    files.sort(key=lambda item: item[2])
    return files


def _verify_decrypted_sqlite(path):
    import sqlite3

    connection = None
    try:
        encoded = quote(
            os.path.abspath(path), safe="/", encoding="utf-8", errors="surrogateescape"
        )
        # 解密产物可能保留 WAL 头（write/read version=2），只读打开时没有
        # -shm/-wal 会失败；已回放过 WAL 的私有快照用 immutable=1 最合适。
        connection = sqlite3.connect(
            "file:%s?mode=ro&immutable=1" % encoded, uri=True
        )
        row = connection.execute(
            "SELECT name FROM sqlite_master WHERE type='table' LIMIT 1"
        ).fetchone()
        return True, (row[0] if row else "")
    except sqlite3.Error as exc:
        return False, str(exc)
    finally:
        if connection is not None:
            connection.close()


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="只读解密微信 4.x SQLCipher 数据库（参考 wechat-mac-extract）"
    )
    parser.add_argument("--db-dir", required=True, help="微信账号的 db_storage 目录")
    parser.add_argument("--keys-file", required=True, help="wechat-find-keys 生成的 all_keys.json")
    parser.add_argument("--out-dir", required=True, help="输出目录（会写入明文数据库）")
    parser.add_argument(
        "--db",
        action="append",
        help="只解密指定相对路径数据库，可重复指定，例如 --db message/message_0.db",
    )
    args = parser.parse_args(argv)

    try:
        keys = load_keys(args.keys_file)
        db_files = _collect_db_files(args.db_dir, args.db)
    except WechatDecryptError as exc:
        print("错误：%s" % exc, file=sys.stderr)
        return 2

    db_dir_abs = os.path.abspath(args.db_dir)
    out_dir_abs = os.path.abspath(args.out_dir)
    try:
        if os.path.commonpath([db_dir_abs, out_dir_abs]) == db_dir_abs:
            print("错误：输出目录不能位于微信数据库目录内", file=sys.stderr)
            return 2
    except ValueError:
        pass
    os.makedirs(args.out_dir, mode=0o700, exist_ok=True)
    print("加载 %d 个数据库密钥，共找到 %d 个数据库文件" % (len(keys), len(db_files)))
    success = 0
    failed = 0
    for rel, path, size in db_files:
        key_info = get_key_info(keys, rel)
        if key_info is None:
            print("跳过：%s（无密钥）" % rel)
            failed += 1
            continue
        try:
            enc_key = _decode_enc_key(key_info, rel)
            out_path = os.path.join(args.out_dir, rel)
            pages, patched = decrypt_database_with_wal(path, out_path, enc_key)
            ok, table = _verify_decrypted_sqlite(out_path)
            if not ok:
                print("失败：%s（解密后 SQLite 无法打开：%s）" % (rel, table), file=sys.stderr)
                try:
                    os.unlink(out_path)
                except OSError:
                    pass
                failed += 1
                continue
            print("成功：%s（%.1fMB，%d 页，WAL 回放 %d 页）" % (rel, size / 1024 / 1024, pages, patched))
            success += 1
        except (WechatDecryptError, OSError, ValueError) as exc:
            print("失败：%s（%s）" % (rel, exc), file=sys.stderr)
            failed += 1

    print("结果：%d 成功，%d 失败；明文输出目录仅本人可读写，请妥善保管" % (success, failed))
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
