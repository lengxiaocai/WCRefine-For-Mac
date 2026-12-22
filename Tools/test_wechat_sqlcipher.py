"""Fictional-data tests for wechat_sqlcipher and shared WeChat fixtures.

所有账号、群、消息和密钥均为临时生成的虚构数据；测试不读取真实微信目录。
"""

import ctypes
import hashlib
import hmac
import json
import os
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import wechat_sqlcipher as wc

PAGE_SZ = 4096
_SQLITE = None


def _sqlite_lib():
    global _SQLITE
    if _SQLITE is not None:
        return _SQLITE
    lib = ctypes.CDLL("/usr/lib/libsqlite3.dylib")
    lib.sqlite3_open_v2.argtypes = [
        ctypes.c_char_p,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.c_int,
        ctypes.c_char_p,
    ]
    lib.sqlite3_open_v2.restype = ctypes.c_int
    lib.sqlite3_file_control.argtypes = [
        ctypes.c_void_p,
        ctypes.c_char_p,
        ctypes.c_int,
        ctypes.c_void_p,
    ]
    lib.sqlite3_file_control.restype = ctypes.c_int
    lib.sqlite3_exec.argtypes = [
        ctypes.c_void_p,
        ctypes.c_char_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
    ]
    lib.sqlite3_exec.restype = ctypes.c_int
    lib.sqlite3_errmsg.argtypes = [ctypes.c_void_p]
    lib.sqlite3_errmsg.restype = ctypes.c_char_p
    lib.sqlite3_close.argtypes = [ctypes.c_void_p]
    lib.sqlite3_close.restype = ctypes.c_int
    _SQLITE = lib
    return lib


def sql_literal(value):
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, bytes):
        return "X'%s'" % value.hex()
    return "'%s'" % str(value).replace("'", "''")


def insert_sql(table, columns, values):
    return "INSERT INTO %s (%s) VALUES (%s)" % (
        table,
        ", ".join(columns),
        ", ".join(sql_literal(value) for value in values),
    )


def create_reserved_sqlite(path, statements):
    """用系统 SQLite 创建 reserve=80 的明文库，贴近微信 SQLCipher 页面布局。"""
    lib = _sqlite_lib()
    db = ctypes.c_void_p()
    rc = lib.sqlite3_open_v2(
        str(path).encode("utf-8"), ctypes.byref(db), 6, None
    )  # SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
    if rc != 0:
        raise RuntimeError("sqlite3_open_v2 failed: %d" % rc)
    try:
        reserve = ctypes.c_int(80)
        rc = lib.sqlite3_file_control(db, b"main", 38, ctypes.byref(reserve))
        if rc != 0:
            raise RuntimeError("sqlite3_file_control reserve failed: %d" % rc)
        all_sql = ["PRAGMA page_size = 4096"] + list(statements)
        for statement in all_sql:
            rc = lib.sqlite3_exec(
                db, statement.encode("utf-8"), None, None, None
            )
            if rc != 0:
                message = lib.sqlite3_errmsg(db).decode("utf-8", "replace")
                raise RuntimeError("sqlite3_exec failed: %s" % message)
    finally:
        lib.sqlite3_close(db)
    data = Path(path).read_bytes()
    if len(data) % PAGE_SZ != 0 or data[20] != 80:
        raise RuntimeError("fixture did not create reserve=80 SQLite pages")


def encrypt_sqlcipher(src_path, dst_path, enc_key, salt):
    """按 SQLCipher 4 页面格式加密明文库，仅用于测试。"""
    plaintext = Path(src_path).read_bytes()
    if len(plaintext) % PAGE_SZ != 0:
        raise RuntimeError("plaintext size is not page aligned")
    mac_key = wc.derive_mac_key(enc_key, salt)
    output = bytearray()
    for index in range(0, len(plaintext), PAGE_SZ):
        page = plaintext[index : index + PAGE_SZ]
        pgno = index // PAGE_SZ + 1
        iv = hashlib.sha256(salt + struct.pack(">I", pgno)).digest()[:16]
        if pgno == 1:
            ciphertext = wc._aes_cbc(
                wc._kCCEncrypt, enc_key, iv, page[16 : PAGE_SZ - wc.RESERVE_SZ]
            )
            tag = hmac.new(
                mac_key,
                ciphertext + iv + struct.pack("<I", 1),
                hashlib.sha512,
            ).digest()
            output += salt + ciphertext + iv + tag
        else:
            ciphertext = wc._aes_cbc(
                wc._kCCEncrypt, enc_key, iv, page[: PAGE_SZ - wc.RESERVE_SZ]
            )
            tag = hmac.new(
                mac_key,
                ciphertext + iv + struct.pack("<I", pgno),
                hashlib.sha512,
            ).digest()
            output += ciphertext + iv + tag
    Path(dst_path).write_bytes(bytes(output))


class WechatCryptoFixtureMixin:
    def make_encrypted_db(self, statements, *, rel="message/message_0.db"):
        plain = Path(self.tmp) / ("plain_%s" % rel.replace("/", "_"))
        encrypted = Path(self.tmp) / ("enc_%s" % rel.replace("/", "_"))
        create_reserved_sqlite(plain, statements)
        enc_key = hashlib.sha256((rel + "-key").encode()).digest()
        salt = hashlib.sha256((rel + "-salt").encode()).digest()[:16]
        encrypt_sqlcipher(plain, encrypted, enc_key, salt)
        return plain, encrypted, enc_key, salt


class SqlcipherTests(WechatCryptoFixtureMixin, unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)

    def sample_statements(self):
        return [
            "CREATE TABLE t (a TEXT, b INTEGER)",
            insert_sql("t", ["a", "b"], ["虚构文字\n第二行", 1]),
            insert_sql("t", ["a", "b"], ["包含 NUL 文本", 2]),
            insert_sql("t", ["a", "b"], ["third", 3]),
        ]

    def test_decrypt_roundtrip_and_wrong_key(self):
        plain, encrypted, enc_key, _salt = self.make_encrypted_db(
            self.sample_statements()
        )
        self.assertFalse(wc.is_plaintext_sqlite(encrypted))
        out = self.tmp / "out" / "message_0.db"
        pages, patched = wc.decrypt_database_with_wal(
            str(encrypted), str(out), enc_key
        )
        self.assertGreaterEqual(pages, 2)
        self.assertEqual(patched, 0)
        self.assertEqual(out.read_bytes(), plain.read_bytes())
        self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o600)
        connection = sqlite3.connect("file:%s?mode=ro" % out, uri=True)
        try:
            rows = connection.execute("SELECT a, b FROM t ORDER BY b").fetchall()
        finally:
            connection.close()
        self.assertEqual(rows[0][0], "虚构文字\n第二行")
        self.assertEqual(len(rows), 3)

        wrong_key = bytes([enc_key[0] ^ 1]) + enc_key[1:]
        with self.assertRaises(wc.WechatDecryptError):
            wc.decrypt_database(str(encrypted), str(self.tmp / "bad.db"), wrong_key)
        self.assertFalse((self.tmp / "bad.db").exists())

    def test_decrypt_wal_frame(self):
        plain, encrypted, enc_key, salt = self.make_encrypted_db(
            self.sample_statements()
        )
        out = self.tmp / "with_wal.db"
        wc.decrypt_database(str(encrypted), str(out), enc_key)

        # 构造 v2 明文库：在已有多页之后追加数据，取变化后的第 2 页作为 WAL 帧。
        plain2 = self.tmp / "plain_v2.db"
        create_reserved_sqlite(plain2, self.sample_statements())
        statements_v2 = self.sample_statements() + [
            insert_sql("t", ["a", "b"], ["后续新增虚构消息", 4])
        ]
        plain2.unlink()
        create_reserved_sqlite(plain2, statements_v2)
        page2 = plain2.read_bytes()[PAGE_SZ : 2 * PAGE_SZ]
        self.assertEqual(len(page2), PAGE_SZ)

        iv = b"wal-test-iv-0123"
        ciphertext = wc._aes_cbc(
            wc._kCCEncrypt, enc_key, iv, page2[: PAGE_SZ - wc.RESERVE_SZ]
        )
        mac_key = wc.derive_mac_key(enc_key, salt)
        tag = hmac.new(
            mac_key, ciphertext + iv + struct.pack("<I", 2), hashlib.sha512
        ).digest()
        encrypted_page = ciphertext + iv + tag
        wal_header = bytearray(32)
        struct.pack_into(">I", wal_header, 16, 0x11223344)
        struct.pack_into(">I", wal_header, 20, 0x55667788)
        frame_header = bytearray(24)
        struct.pack_into(">I", frame_header, 0, 2)
        struct.pack_into(">I", frame_header, 8, 0x11223344)
        struct.pack_into(">I", frame_header, 12, 0x55667788)
        Path(str(encrypted) + "-wal").write_bytes(
            bytes(wal_header) + bytes(frame_header) + encrypted_page
        )
        out.unlink()
        pages, patched = wc.decrypt_database_with_wal(
            str(encrypted), str(out), enc_key
        )
        self.assertGreaterEqual(pages, 2)
        self.assertEqual(patched, 1)
        connection = sqlite3.connect("file:%s?mode=ro" % out, uri=True)
        try:
            count = connection.execute("SELECT COUNT(*) FROM t").fetchone()[0]
        finally:
            connection.close()
        self.assertGreaterEqual(count, 4)

    def test_key_file_validation_and_lookup(self):
        enc_hex = "ab" * 32
        keys = {
            "_comment": "metadata",
            "message/message_0.db": {"enc_key": enc_hex},
        }
        stripped = wc.strip_key_metadata(keys)
        self.assertNotIn("_comment", stripped)
        self.assertEqual(
            wc.get_key_info(stripped, "message\\message_0.db")["enc_key"], enc_hex
        )
        self.assertIsNone(wc.get_key_info(stripped, "../message/message_0.db"))
        self.assertIsNone(wc.get_key_info(stripped, "/message/message_0.db"))
        path = self.tmp / "keys.json"
        path.write_text(json.dumps(keys), encoding="utf-8")
        loaded = wc.load_keys(path)
        self.assertEqual(loaded, stripped)
        path.write_text("{broken", encoding="utf-8")
        with self.assertRaises(wc.WechatDecryptError):
            wc.load_keys(path)
        path.write_text(json.dumps({"message/message_0.db": {"enc_key": "xyz"}}), encoding="utf-8")
        with self.assertRaises(wc.WechatDecryptError):
            wc.load_keys(path)

    def test_cli_decrypts_one_database(self):
        _, encrypted, enc_key, _salt = self.make_encrypted_db(self.sample_statements())
        db_dir = self.tmp / "db_storage"
        (db_dir / "message").mkdir(parents=True)
        target = db_dir / "message" / "message_0.db"
        target.write_bytes(encrypted.read_bytes())
        keys = self.tmp / "all_keys.json"
        keys.write_text(
            json.dumps({"message/message_0.db": {"enc_key": enc_key.hex()}}),
            encoding="utf-8",
        )
        out_dir = self.tmp / "decrypted"
        result = subprocess.run(
            [
                sys.executable,
                "-B",
                str(Path(__file__).with_name("wechat_sqlcipher.py")),
                "--db-dir",
                str(db_dir),
                "--keys-file",
                str(keys),
                "--out-dir",
                str(out_dir),
                "--db",
                "message/message_0.db",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((out_dir / "message" / "message_0.db").is_file())
        self.assertNotIn(enc_key.hex(), result.stdout)


if __name__ == "__main__":
    unittest.main()
