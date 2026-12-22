"""Fictional-data tests for link/file/video/voice/emoji media resolution."""

import hashlib
import io
import json
import sys
import tempfile
import types
import unittest
import wave
from pathlib import Path
from unittest import mock

import wechat_media
from test_wechat_sqlcipher import create_reserved_sqlite, insert_sql
from wechat_history import read_wechat_conversation


class MediaTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.account = self.tmp / "xwechat_files" / "wxid_self_abcd"
        self.db_storage = self.account / "db_storage"
        (self.db_storage / "message").mkdir(parents=True)
        self.file_dir = self.account / "msg" / "file" / "2026-12"
        self.file_dir.mkdir(parents=True)
        self.sample_file = self.file_dir / "虚构文档.txt"
        self.sample_file.write_text("fictional", encoding="utf-8")
        self.video_md5 = "a" * 32
        video_dir = self.account / "msg" / "video" / "2026-12"
        video_dir.mkdir(parents=True)
        self.video_file = video_dir / (self.video_md5 + ".mp4")
        self.video_file.write_bytes(b"fictional-mp4")
        self.video_thumb = video_dir / (self.video_md5 + "_thumb.jpg")
        self.video_thumb.write_bytes(b"\xff\xd8\xff-fictional-thumb")
        wav_buf = io.BytesIO()
        with wave.open(wav_buf, "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(24000)
            wav.writeframes(b"\x00\x00" * 400)
        self.voice_wav = wav_buf.getvalue()
        create_reserved_sqlite(self.db_storage / "message" / "media_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_target"]),
            "CREATE TABLE VoiceInfo (chat_name_id INTEGER, local_id INTEGER, voice_data BLOB, create_time INTEGER)",
            insert_sql(
                "VoiceInfo",
                ["chat_name_id", "local_id", "voice_data", "create_time"],
                [1, 6, self.voice_wav, 1700000006],
            ),
        ])

        target = "wxid_target"
        table = "Msg_" + hashlib.md5(target.encode()).hexdigest()
        link_xml = (
            "<msg><appmsg><title>虚构链接</title>"
            "<url>https://example.invalid/doc</url><type>5</type></appmsg></msg>"
        )
        file_xml = (
            "<msg><appmsg><title>虚构文档.txt</title><type>6</type>"
            "<appattach><totallen>123</totallen><fileext>txt</fileext>"
            "</appattach></appmsg></msg>"
        )
        missing_xml = (
            "<msg><appmsg><title>不存在.zip</title><type>6</type>"
            "<appattach><totallen>999</totallen></appattach></appmsg></msg>"
        )
        quote_xml = (
            "<msg><appmsg><title>引用标题</title><type>57</type>"
            "<refermsg><displayname>李唐</displayname>"
            "<content>原内容</content></refermsg></appmsg></msg>"
        )
        video_xml = (
            '<msg><videomsg length="12345" playlength="12" '
            'thumbwidth="180" thumbheight="320" aeskey="videoshouldnotel" />'
            "</msg>"
        )
        voice_xml = (
            '<msg><voicemsg length="31259" voicelength="16614" '
            'voiceformat="4" aeskey="secretsecretsecret" /></msg>'
        )
        emoji_xml = (
            '<msg><emoji md5="%s" len="4567" /></msg>' % ("b" * 32)
        )
        packed_video = b"\x08\x01\x10\x02\x22\x20" + self.video_md5.encode()
        rows = [
            (1, 49, 1700000001, 2, link_xml, None, None),
            (2, 49, 1700000002, 2, file_xml, None, None),
            (3, 49, 1700000003, 2, missing_xml, None, None),
            (4, 49, 1700000004, 2, quote_xml, None, None),
            (5, 43, 1700000005, 2, video_xml, None, packed_video),
            (6, 34, 1700000006, 2, voice_xml, None, None),
            (7, 47, 1700000007, 2, emoji_xml, None, None),
        ]
        statements = [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, target]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER, packed_info_data BLOB)" % table,
        ]
        for row in rows:
            statements.append(insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content", "packed_info_data"],
                row,
            ))
        create_reserved_sqlite(
            self.db_storage / "message" / "message_0.db", statements
        )

    def test_media_metadata_and_paths(self):
        out_dir = self.tmp / "media-out"
        rows = list(read_wechat_conversation(
            self.account, {}, "wxid_target",
            include_non_text=True, resolve_media=True, image_dir=out_dir,
        ))
        by_kind = {}
        for row in rows:
            by_kind.setdefault(row["kind"], []).append(row)

        link = by_kind["link"][0]
        self.assertEqual(link["link_title"], "虚构链接")
        self.assertEqual(link["link_url"], "https://example.invalid/doc")
        self.assertEqual(link["app_type"], 5)

        files = by_kind["file"]
        found = next(item for item in files if item["file_name"] == "虚构文档.txt")
        self.assertEqual(found["file_path"], str(self.sample_file))
        self.assertEqual(found["file_paths"], [str(self.sample_file)])
        self.assertEqual(found["file_size"], 123)
        self.assertEqual(found["file_ext"], "txt")
        self.assertTrue(found["file_extraction_supported"])
        self.assertEqual(found["file_extractor"], "plain")
        self.assertEqual(found["file_text"], "fictional")
        self.assertTrue(Path(found["file_text_path"]).is_file())
        self.assertEqual(Path(found["file_text_path"]).read_text(encoding="utf-8"), "fictional")
        self.assertEqual(Path(found["file_text_path"]).stat().st_mode & 0o777, 0o600)
        missing = next(item for item in files if item["file_name"] == "不存在.zip")
        self.assertEqual(missing["file_paths"], [])
        self.assertIn("file_error", missing)
        self.assertNotIn("file_text", missing)

        quote = by_kind["quote"][0]
        self.assertEqual(quote["quote_from"], "李唐")
        self.assertEqual(quote["quote_content"], "原内容")

        video = by_kind["video"][0]
        self.assertEqual(video["video_md5"], self.video_md5)
        self.assertEqual(video["video_path"], str(self.video_file))
        self.assertEqual(video["video_thumb_path"], str(self.video_thumb))
        self.assertEqual(video["video_declared_size"], 12345)
        self.assertEqual(video["video_duration"], 12)

        voice = by_kind["voice"][0]
        self.assertEqual(voice["voice_format"], "4")
        self.assertEqual(voice["voice_duration_ms"], 16614)
        self.assertEqual(voice["voice_duration_seconds"], 16.6)
        self.assertEqual(voice["voice_size_bytes"], 31259)
        self.assertTrue(voice["voice_playable"])
        self.assertEqual(voice["voice_decoder"], "passthrough")
        self.assertTrue(Path(voice["voice_path"]).is_file())
        self.assertTrue(Path(voice["voice_raw_path"]).is_file())
        with wave.open(voice["voice_path"], "rb") as wav:
            self.assertEqual(wav.getframerate(), 24000)
            self.assertGreater(wav.getnframes(), 0)
        self.assertEqual(Path(voice["voice_path"]).stat().st_mode & 0o777, 0o600)
        dumped = json.dumps(rows, ensure_ascii=False)
        self.assertNotIn("secretsecretsecret", dumped)
        self.assertNotIn("aeskey", dumped.lower())

        emoji = by_kind["emoji"][0]
        self.assertEqual(emoji["emoji_md5"], "b" * 32)
        self.assertEqual(emoji["emoji_size_bytes"], 4567)

    def test_video_thumbnail_only(self):
        self.video_file.unlink()
        rows = list(read_wechat_conversation(
            self.account, {}, "wxid_target",
            include_non_text=True, resolve_media=True,
        ))
        video = next(row for row in rows if row.get("kind") == "video")
        self.assertEqual(video["video_paths"], [])
        self.assertEqual(video["video_thumb_path"], str(self.video_thumb))
        self.assertIn("video_error", video)

    def test_voice_silk_decode_and_mock_transcription(self):
        account = self.tmp / "xwechat_files" / "wxid_self_cafe"
        message_dir = account / "db_storage" / "message"
        message_dir.mkdir(parents=True)
        table = "Msg_" + hashlib.md5(b"wxid_target").hexdigest()
        voice_xml = (
            '<msg><voicemsg length="321" voicelength="1200" '
            'voiceformat="4" aeskey="shouldnotleak"/></msg>'
        )
        create_reserved_sqlite(message_dir / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_target"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER, packed_info_data BLOB)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content", "packed_info_data"],
                [9, 34, 1700000100, 2, voice_xml, None, None],
            ),
        ])
        create_reserved_sqlite(message_dir / "media_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_target"]),
            "CREATE TABLE VoiceInfo (chat_name_id INTEGER, local_id INTEGER, voice_data BLOB, create_time INTEGER)",
            insert_sql(
                "VoiceInfo",
                ["chat_name_id", "local_id", "voice_data", "create_time"],
                [1, 9, b"\x02#!SILK_V3fictional-silk", 1700000100],
            ),
        ])
        fake_pysilk = types.ModuleType("pysilk")

        def fake_decode(inp, out, rate):
            self.assertEqual(inp.read(), b"#!SILK_V3fictional-silk")
            self.assertEqual(rate, 24000)
            out.write(b"\x00\x00" * 240)

        fake_pysilk.decode = fake_decode
        out_dir = self.tmp / "voice-out"
        with mock.patch.dict(sys.modules, {"pysilk": fake_pysilk}):
            rows = list(read_wechat_conversation(
                account, {}, "wxid_target",
                include_non_text=True, resolve_media=True,
                image_dir=out_dir,
            ))
        voice = next(row for row in rows if row.get("kind") == "voice")
        self.assertEqual(voice["voice_decoder"], "pysilk")
        self.assertTrue(voice["voice_playable"])
        self.assertTrue(Path(voice["voice_path"]).is_file())
        with wave.open(voice["voice_path"], "rb") as wav:
            self.assertEqual(wav.getframerate(), 24000)
            self.assertEqual(wav.getnframes(), 240)
        self.assertNotIn("shouldnotleak", json.dumps(voice, ensure_ascii=False))

        fake_whisper = types.ModuleType("whisper")

        class FakeModel:
            def transcribe(self, path):
                return {"text": " 虚构语音转写 ", "language": "zh"}

        fake_whisper.load_model = lambda name: FakeModel()
        with mock.patch.dict(
            sys.modules, {"pysilk": fake_pysilk, "whisper": fake_whisper}
        ), mock.patch.object(wechat_media, "_whisper_model", None):
            rows = list(read_wechat_conversation(
                account, {}, "wxid_target",
                include_non_text=True, resolve_media=True,
                image_dir=out_dir, transcribe_voice=True,
            ))
        voice = next(row for row in rows if row.get("kind") == "voice")
        self.assertEqual(voice["voice_text"], "虚构语音转写")
        self.assertEqual(voice["voice_language"], "zh")

    def test_voice_silk_missing_decoder_reports_error(self):
        account = self.tmp / "xwechat_files" / "wxid_self_demo"
        message_dir = account / "db_storage" / "message"
        message_dir.mkdir(parents=True)
        table = "Msg_" + hashlib.md5(b"wxid_target").hexdigest()
        voice_xml = '<msg><voicemsg length="10" voicelength="500" voiceformat="4"/></msg>'
        create_reserved_sqlite(message_dir / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_target"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER, packed_info_data BLOB)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content", "packed_info_data"],
                [1, 34, 1700000000, 2, voice_xml, None, None],
            ),
        ])
        create_reserved_sqlite(message_dir / "media_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_target"]),
            "CREATE TABLE VoiceInfo (chat_name_id INTEGER, local_id INTEGER, voice_data BLOB, create_time INTEGER)",
            insert_sql(
                "VoiceInfo",
                ["chat_name_id", "local_id", "voice_data", "create_time"],
                [1, 1, b"\x02#!SILK_V3fictional", 1700000000],
            ),
        ])
        with mock.patch.dict(sys.modules, {"pysilk": None}):
            rows = list(read_wechat_conversation(
                account, {}, "wxid_target",
                include_non_text=True, resolve_media=True,
                image_dir=self.tmp / "voice-out2",
            ))
        voice = next(row for row in rows if row.get("kind") == "voice")
        self.assertIn("pysilk", voice["voice_error"])
        self.assertTrue(Path(voice["voice_raw_path"]).is_file())
        self.assertNotIn("voice_path", voice)


if __name__ == "__main__":
    unittest.main()
