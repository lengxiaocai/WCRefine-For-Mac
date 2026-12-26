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


def voice_fixture(test):
    env = fixture.ConsoleTests()
    test.addCleanup(env.doCleanups)
    env.setUp()
    table = fixture.events.table_for(fixture.PEER)
    env.con.execute(
        f"INSERT INTO {table} VALUES(NULL,2,unixepoch(),34,?,NULL)",
        ('<msg><voicemsg voicelength="5000"/></msg>',),
    )
    env.scan()
    return env


class VoiceConsoleTests(unittest.TestCase):
    def test_scoped_import_and_cached_asr(self):
        import base64
        from unittest import mock

        env = voice_fixture(self)
        model = env.model
        msg = model.messages(fixture.PEER, 1, "", 80)["rows"][-1]
        args = dict(session=fixture.PEER, ref=msg["ref"], time=msg["time"])
        self.assertIn("error", model.handle("transcribe", args))
        self.assertIn("error", model.handle("importvoice", dict(args, audio="!!!!")))
        raw = voice.wav_bytes(b"\0" * 160000)
        audio = base64.b64encode(raw).decode()
        with mock.patch.object(voice, "pcm16", return_value=b"\0" * 160000):
            self.assertIn("error", model.handle("importvoice", dict(args, audio=audio, time=1)))
            self.assertTrue(model.handle("importvoice", dict(args, audio=audio))["ok"])
            self.assertIn("error", model.handle("importvoice", dict(args, audio=audio)))
        self.assertEqual(model.handle("attachment", dict(args, mode="voice"))["payload"], raw)
        self.assertIn(
            "error", model.handle("attachment", dict(args, mode="voice", session=fixture.ROOM))
        )
        with mock.patch.object(
            voice, "recognize", return_value=dict(text="希望按钮放大", engine="SenseVoice")
        ) as run:
            for _ in range(2):
                self.assertEqual(model.handle("transcribe", args)["text"], "希望按钮放大")
            run.assert_called_once_with(raw)
        card = model.messages(fixture.PEER, 1, "按钮放大", 80)["rows"][0]["card"]
        self.assertTrue(card["imported"])
        self.assertIn("SenseVoice", card["source"])
        table = fixture.events.table_for(fixture.PEER)
        env.con.execute(f"UPDATE {table} SET real_sender_id=1 WHERE local_type=34")
        self.assertFalse(model.messages(fixture.PEER, 1, "按钮放大", 80)["rows"])

    def test_web_voice_fallback_and_copy(self):
        import test_wechat_web as web
        from unittest import mock

        if not web.sync_playwright or not web.CHROME.is_file():
            self.skipTest("requires installed Chrome")
        env = voice_fixture(self)
        with (
            web.sync_playwright() as driver,
            mock.patch.object(voice, "pcm16", return_value=b"\0" * 160000),
            mock.patch.object(
                voice, "recognize", return_value=dict(text="希望增加打印", engine="SenseVoice")
            ),
        ):
            browser = driver.chromium.launch(executable_path=str(web.CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1440, "height": 860})
            page.set_default_timeout(5000)
            errors = []
            page.on("pageerror", lambda e: errors.append(e.message))
            page.on("dialog", lambda d: d.accept())
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="wxid_peer"]').click()
            page.locator('[data-do="transcribe"]').click()
            page.locator('#mediaView input[type="file"]').set_input_files(
                dict(name="voice.wav", mimeType="audio/wav", buffer=voice.wav_bytes(b"\0" * 160000))
            )
            page.get_by_text("播放导入音频", exact=True).click()
            page.locator("#mediaView audio").wait_for()
            page.locator('[data-do="closeMedia"]').click()
            page.locator('[data-do="transcribe"]').click()
            page.locator("#mediaView").filter(has_text="希望增加打印").wait_for()
            page.locator('[data-do="closeMedia"]').click()
            page.locator(".msgcard").filter(has_text="希望增加打印").locator(
                '[data-do="copyVoice"]'
            ).wait_for()
            self.assertEqual(errors, [])
            browser.close()
