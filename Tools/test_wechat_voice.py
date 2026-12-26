"""Synthetic voice fixtures only."""

import unittest

import test_wechat_console as fixture
import wechat_history as history
import wechat_voice as voice


def packed_text(text, status=2):
    data = text.encode()
    assert len(data) < 120
    return bytes([42, len(data) + 4, 8, status, 18, len(data)]) + data


class VoiceTests(unittest.TestCase):
    def test_only_completed_native_text(self):
        data = packed_text("导出报表时闪退")
        self.assertEqual(voice.native_text(data), "导出报表时闪退")
        for invalid in (
            None,
            b"",
            data[1:],
            data[:-1],
            data + data,
            b"\xff" * 80,
            packed_text("识别中", 0),
            packed_text("aeskey=secret"),
            packed_text("a\0b"),
        ):
            self.assertEqual(voice.native_text(invalid), "")
        row = (1700000100, 34, 2, "<msg><voicemsg/></msg>", None, 8, data)
        msg = history._parse_message(row, {2: "peer"}, "me", False, True)
        self.assertEqual(msg["voice_text"], "导出报表时闪退")
        self.assertEqual(msg["text"], "[语音] 导出报表时闪退")

    def test_console_can_search_transcript_without_audio(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        table = fixture.events.table_for(fixture.PEER)
        env.con.execute(f"ALTER TABLE {table} ADD COLUMN packed_info_data BLOB")
        env.con.execute(
            f"INSERT INTO {table} VALUES(NULL,2,unixepoch(),34,?,NULL,?)",
            (
                '<msg><voicemsg aeskey="SECRET" voicelength="3500"/></msg>',
                packed_text("希望增加打印功能"),
            ),
        )
        result = env.model.messages(fixture.PEER, 1, "打印", 80)
        self.assertEqual(len(result["rows"]), 1)
        msg = result["rows"][0]
        self.assertEqual(msg["card"]["detail"], "希望增加打印功能")
        self.assertEqual(msg["card"]["duration"], 3.5)
        self.assertNotIn("SECRET", str(result))
        self.assertFalse(env.model.messages(fixture.ROOM, 1, "希望增加打印功能", 80)["rows"])

    def test_offline_worker_bounds_and_empty_result(self):
        from unittest import mock

        with mock.patch.object(voice.subprocess, "run") as call:
            with self.assertRaises(voice.VoiceError):
                voice.recognize(b"not audio")
            call.assert_not_called()
            call.return_value = mock.Mock(returncode=0, stdout=b"\0" * (66 * 32000))
            with self.assertRaises(voice.VoiceError):
                voice.pcm16(voice.wav_bytes(b""))
            call.side_effect = [
                mock.Mock(returncode=0, stdout=b"\0" * 32000),
                mock.Mock(returncode=0, stdout=b'{"text":""}'),
            ]
            with self.assertRaisesRegex(voice.VoiceError, "未识别"):
                voice.recognize(voice.wav_bytes(b"\0" * 32000))

    def test_voice_wrong_timestamp_cannot_be_played(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        with fixture.console.connect(env.args.wechat_account / "message/media_0.db", True) as db:
            db.execute("CREATE TABLE Name2Id(user_name TEXT)")
            db.execute("INSERT INTO Name2Id VALUES(?)", (fixture.PEER,))
            db.execute("CREATE TABLE VoiceInfo(chat_name_id,local_id,voice_data,create_time)")
            db.execute("INSERT INTO VoiceInfo VALUES(1,7,?,100)", (voice.wav_bytes(b"\0" * 32000),))
        at = env.model.attachments
        for stamp in (99, 100):
            at.remember(fixture.PEER, "ref", dict(kind="voice", i=7, time=stamp))
            result = at.resolve(fixture.PEER, "ref", "voice")
            self.assertEqual("payload" in result, stamp == 100)
