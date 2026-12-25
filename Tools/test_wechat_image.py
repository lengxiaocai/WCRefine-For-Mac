"""Fictional-data tests for image message path resolution and .dat decryption."""

import ctypes
import hashlib
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

import wechat_image as wi
from test_wechat_sqlcipher import create_reserved_sqlite, insert_sql
from wechat_history import read_wechat_conversation


def _aes_ecb_encrypt(key, data):
    fn = wi._commoncrypto()
    out = ctypes.create_string_buffer(len(data))
    moved = ctypes.c_size_t(0)
    status = fn(
        0, 0, 2, bytes(key), len(key), None,
        bytes(data), len(data), out, len(out), ctypes.byref(moved),
    )
    if status != 0 or moved.value != len(data):
        raise RuntimeError("AES-ECB encrypt failed")
    return out.raw[:moved.value]


def make_v2_dat(image_bytes, aes_key_ascii, xor_key, aes_plain_len=32):
    key = aes_key_ascii.encode("ascii")[:16]
    plain = image_bytes[:aes_plain_len]
    pad_len = 16 - (len(plain) % 16)
    padded = plain + bytes([pad_len]) * pad_len
    ciphertext = _aes_ecb_encrypt(key, padded)
    rest = image_bytes[aes_plain_len:]
    xor_part = bytes(b ^ xor_key for b in rest)
    header = b"\x07\x08V2\x08\x07" + struct.pack(
        "<LL", aes_plain_len, len(rest)
    ) + b"\x01"
    return header + ciphertext + xor_part


class ImageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.account = self.tmp / "xwechat_files" / "wxid_self_abcd"
        self.db_storage = self.account / "db_storage"
        self.db_storage.mkdir(parents=True)
        self.uin = 123456789
        self.wxid_norm = "wxid_self"
        self.aes_key = hashlib.md5(
            ("%d%s" % (self.uin, self.wxid_norm)).encode()
        ).hexdigest()[:16]
        self.xor_key = self.uin & 0xFF
        kvcomm = self.tmp / "app_data" / "net" / "kvcomm"
        kvcomm.mkdir(parents=True)
        (kvcomm / ("key_%d_demo.statistic" % self.uin)).write_bytes(b"x")

        self.image_bytes = (
            b"\x89PNG\r\n\x1a\n" + b"fictional-image-payload-" * 8
        )
        self.md5 = hashlib.md5(self.image_bytes).hexdigest()
        img_dir = (
            self.account / "msg" / "attach"
            / hashlib.md5(b"wxid_target").hexdigest()
            / "2026-12" / "Img"
        )
        img_dir.mkdir(parents=True)
        self.dat_path = img_dir / (self.md5 + "_h.dat")
        self.dat_path.write_bytes(
            make_v2_dat(self.image_bytes, self.aes_key, self.xor_key)
        )
        self.packed = (
            b"\x08\x02\x1a\x28\x08\x80\x0b\x10\x82\x0c\x22\x20"
            + self.md5.encode("ascii")
        )

    def test_derive_image_keys_from_kvcomm_and_decode(self):
        keys = wi.derive_image_keys(self.db_storage)
        self.assertEqual(keys["uin"], self.uin)
        self.assertEqual(keys["aes_key"], self.aes_key)
        self.assertEqual(keys["xor_key"], self.xor_key)
        payload, fmt = wi.decode_dat_file(
            str(self.dat_path), keys["aes_key"], keys["xor_key"]
        )
        self.assertEqual(fmt, "png")
        self.assertEqual(payload, self.image_bytes)
        self.assertEqual(wi.extract_md5_from_packed_info(self.packed), self.md5)

    def test_wxgf_full_image_and_thumbnail_use_separate_paths(self):
        resolver = wi.ImageResolver(self.db_storage, "wxid_target", self.tmp / "out")
        thumb = self.dat_path.with_name(self.md5 + "_t.dat")
        thumb.write_bytes(self.dat_path.read_bytes())
        vps = b"\x00\x00\x00\x01\x40\x01"
        stream = vps + b"main" * 40
        payload = b"wxgf" + b"x"*32 + vps + b"aux" + stream
        self.dat_path.write_bytes(make_v2_dat(payload, self.aes_key, self.xor_key))
        jpeg = b"\xff\xd8\xffjpeg\xff\xd9"
        with mock.patch.object(wi.os, "access", return_value=True), mock.patch.object(
                wi.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, jpeg)) as run:
            def read(thumb=False):
                return resolver.resolve(content_text=self.md5, in_memory=True, thumbnail=thumb, session_only=True)
            self.assertTrue(read(True)["thumbnail"])
            run.assert_not_called()
            full = read()
            self.assertEqual((full["image_bytes"],full["thumbnail"]), (jpeg,False))
            self.assertEqual(run.call_args.kwargs["input"],stream)
            self.assertFalse((self.tmp / "out").exists())
            run.side_effect = subprocess.TimeoutExpired("ffmpeg", 6)
            fallback = read()
            self.assertTrue(fallback["thumbnail"] and fallback["unsupported"])
            self.assertEqual(fallback["image_bytes"],self.image_bytes)

    def test_cached_bubble_never_crosses_session_or_outranks_full_image(self):
        resolver = wi.ImageResolver(self.db_storage, "wxid_target", self.tmp / "out")
        thumb = self.dat_path.with_name(self.md5 + "_t.dat")
        self.dat_path.rename(thumb)
        folder = self.account / "cache/2026-12/Message"
        own = folder / hashlib.md5(b"wxid_target").hexdigest() / "Bubble"
        other = folder / hashlib.md5(b"other").hexdigest() / "Bubble"
        for entry in (own, other):
            entry.mkdir(parents=True)
        foreign = other / (self.md5 + "_b.dat")
        foreign.write_bytes(thumb.read_bytes())
        bubble = own / foreign.name
        def read():
            return resolver.resolve(content_text=self.md5, in_memory=True, session_only=True)
        self.assertFalse(read()["bubble"])
        bubble.symlink_to(foreign)
        self.assertFalse(read()["bubble"])
        bubble.unlink()
        bubble.write_bytes(thumb.read_bytes())
        self.assertTrue(read()["bubble"])
        self.assertTrue(read()["thumbnail"])
        self.dat_path.write_bytes(thumb.read_bytes())
        self.assertFalse(read()["thumbnail"])

    def test_resolver_outputs_readable_image_path(self):
        out_dir = self.tmp / "decoded-images"
        resolver = wi.ImageResolver(self.db_storage, "wxid_target", out_dir)
        info = resolver.resolve(1, self.packed, "")
        self.assertEqual(info["kind"], "image")
        self.assertEqual(info["image_md5"], self.md5)
        self.assertEqual(info["image_format"], "png")
        self.assertEqual(info["image_source_path"], str(self.dat_path))
        self.assertIn(str(self.dat_path), info["image_dat_paths"])
        image_path = Path(info["image_path"])
        self.assertTrue(image_path.is_file())
        self.assertEqual(image_path.read_bytes(), self.image_bytes)
        self.assertEqual(image_path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(out_dir.stat().st_mode & 0o777, 0o700)

    def test_resolver_rejects_output_inside_wechat_data(self):
        with self.assertRaises(wi.WechatImageError):
            wi.ImageResolver(
                self.db_storage, "wxid_target", self.db_storage / "images"
            )

    def test_old_xor_and_missing_dat(self):
        xor_dat = self.tmp / "old.dat"
        xor_dat.write_bytes(bytes(b ^ 0x5A for b in self.image_bytes))
        payload, fmt = wi.decode_dat_file(str(xor_dat))
        self.assertEqual((payload, fmt), (self.image_bytes, "png"))
        resolver = wi.ImageResolver(self.db_storage, "wxid_target", self.tmp / "out")
        missing = resolver.resolve(
            2, ("f" * 32).encode("ascii"), ""
        )
        self.assertEqual(missing["image_md5"], "f" * 32)
        self.assertEqual(missing["image_dat_paths"], [])
        self.assertIn("image_error", missing)

    def test_history_integration_returns_image_metadata(self):
        message_dir = self.db_storage / "message"
        message_dir.mkdir()
        table = "Msg_" + hashlib.md5(b"wxid_target").hexdigest()
        create_reserved_sqlite(message_dir / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_target"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER, packed_info_data BLOB)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content", "packed_info_data"],
                [7, 3, 1700000000, 2, b"compressed-image-placeholder", None, self.packed],
            ),
        ])
        rows = list(read_wechat_conversation(
            self.account, {}, "wxid_target", include_non_text=True,
            image_dir=self.tmp / "out",
        ))
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertEqual(row["text"], "[图片]")
        self.assertEqual(row["kind"], "image")
        self.assertEqual(row["image_md5"], self.md5)
        self.assertEqual(row["image_format"], "png")
        self.assertTrue(Path(row["image_path"]).is_file())
        self.assertEqual(row["image_dat_paths"], [str(self.dat_path)])

    def test_skill_cli_copies_image_fields(self):
        (self.db_storage / "contact").mkdir()
        create_reserved_sqlite(self.db_storage / "contact" / "contact.db", [
            "CREATE TABLE contact (id INTEGER PRIMARY KEY, username TEXT, alias TEXT, remark TEXT, nick_name TEXT)",
            insert_sql("contact", ["id", "username", "alias", "remark", "nick_name"],
                       [1, "wxid_target", "litang0908", "", "李唐"]),
        ])
        message_dir = self.db_storage / "message"
        message_dir.mkdir()
        table = "Msg_" + hashlib.md5(b"wxid_target").hexdigest()
        create_reserved_sqlite(message_dir / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_target"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER, packed_info_data BLOB)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content", "packed_info_data"],
                [7, 3, 1700000000, 2, b"image", None, self.packed],
            ),
        ])
        keys = self.tmp / "keys.json"
        keys.write_text("{}", encoding="utf-8")
        out_dir = self.tmp / "skill-images"
        result = subprocess.run(
            [
                sys.executable, "-B",
                str(Path(__file__).with_name("wechat_skill.py")),
                "history", "--wechat-account", str(self.account),
                "--keys-file", str(keys), "--contact", "litang0908",
                "--resolve-images", "--image-dir", str(out_dir), "--json",
            ],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        row = payload["messages"][0]
        self.assertTrue(row["outgoing"] is False)
        self.assertEqual(row["speaker"], "李唐")
        self.assertEqual(row["text"], "[图片]")
        self.assertEqual(row["kind"], "image")
        self.assertEqual(row["image_md5"], self.md5)
        self.assertTrue(Path(row["image_path"]).is_file())
        self.assertEqual(Path(row["image_path"]).read_bytes(), self.image_bytes)


if __name__ == "__main__":
    unittest.main()
