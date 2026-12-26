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
        for invalid in (None, b"", data[1:], data[:-1], data + data, b"\xff" * 80,
                        packed_text("识别中", 0), packed_text("aeskey=secret"), packed_text("a\0b")):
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
            ('<msg><voicemsg aeskey="SECRET" voicelength="3500"/></msg>', packed_text("希望增加打印功能")),
        )
        result = env.model.messages(fixture.PEER, 1, "打印", 80)
        self.assertEqual(len(result["rows"]), 1)
        msg = result["rows"][0]
        self.assertEqual(msg["card"]["detail"], "希望增加打印功能")
        self.assertEqual(msg["card"]["duration"], 3.5)
        self.assertNotIn("SECRET", str(result))
        self.assertFalse(env.model.messages(fixture.ROOM, 1, "希望增加打印功能", 80)["rows"])
