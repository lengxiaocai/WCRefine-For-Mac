"""Synthetic voice fixtures only."""

import unittest
from unittest import mock

import test_wechat_desk as base
import wechat_console as console
import wechat_jobs as jobs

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


class VoiceDeskTests(unittest.TestCase):
    setUp = base.DeskTests.setUp
    watch = base.DeskTests.watch
    add = base.DeskTests.add
    run_at = base.DeskTests.run_at
    status = base.DeskTests.status
    items = base.DeskTests.items
    cli = base.DeskTests.cli

    def queue_voice(self):
        self.watch(
            base.B,
            mode="智能客服",
            question="如何打印？",
            answer="选择打印",
            authorizeFaq=True,
            media=True,
        )
        self.add("<msg><voicemsg/></msg>", base.B, kind=34)
        self.run_at()
        self.assertEqual(self.status()["jobs"][0]["state"], "排队中")

    def test_pending_voice_blocks_faq_and_risk_survives_manual_edit(self):
        self.queue_voice()
        self.add("如何打印？", base.B, offset=80)
        self.run_at(120)
        self.model.submit_chat.assert_not_called()
        self.model.handle("task", dict(session=base.B, id=1, version=1, detail="人工意见"))
        with mock.patch.object(
            jobs.voice_notes, "analyze", return_value=dict(text="支付失败", engine="SenseVoice")
        ):
            jobs.run_one(self.model)
        self.assertEqual(next(t for t in self.items() if t["id"] == 1)["detail"], "人工意见")
        self.assertEqual(next(r for r in self.status()["inbox"] if r["task"] == 1)["state"], "需人工")
        self.assertEqual(self.model.overview()["drafts"][0]["status"], "已忽略")
        self.assertTrue(self.model.messages(base.B, 1, "支付失败", 80)["rows"])

    def test_delayed_asr_splits_and_preserves_original_ref(self):
        self.queue_voice()
        jobs.run_one(self.model)
        self.assertEqual(self.status()["jobs"][0]["state"], "需复核")
        self.assertFalse(jobs.run_one(self.model))
        with console.connect(self.model.data, True) as db:
            db.execute("UPDATE desk_jobs SET updated=updated-31")
        with mock.patch.object(
            jobs.voice_notes,
            "analyze",
            return_value=dict(text="希望增加打印按钮。另一个问题，导出闪退", engine="SenseVoice"),
        ):
            self.assertTrue(jobs.run_one(self.model))
        items = self.items()
        self.assertCountEqual([t["category"] for t in items], ["故障", "需求"])
        for t in items:
            refs = self.model.handle("evidence", dict(session=base.B, id=t["id"]))["refs"]
            self.assertEqual([r["ref"] for r in refs], ["message_0.db#2"])
        self.assertIn("打印按钮", next(t for t in items if t["category"] == "需求")["detail"])
        self.assertFalse(jobs.run_one(self.model))
        self.model.submit_chat.assert_not_called()

    def test_revoked_analysis_does_not_cache_transcript(self):
        self.queue_voice()

        def revoke(*args):
            self.model.handle("client", dict(session=base.B, watching=False, media=False))
            return dict(text="账号异常", engine="SenseVoice")

        with mock.patch.object(jobs.voice_notes, "analyze", side_effect=revoke):
            jobs.run_one(self.model)
        self.assertEqual(self.status()["jobs"][0]["state"], "已取消")
        self.assertFalse(self.model.messages(base.B, 1, "账号异常", 80)["rows"])
        self.assertNotIn("账号异常", str(self.items()))

    def exhausted_voice(self):
        self.queue_voice()
        jobs.run_one(self.model)
        with console.connect(self.model.data, True) as db:
            db.execute("UPDATE desk_jobs SET attempts=3 WHERE kind='附件分析'")
        msg = self.model.messages(base.B, 1, "", 80)["rows"][-1]
        return dict(session=base.B, ref=msg["ref"], time=msg["time"])

    def test_late_import_and_recognition_resume_once(self):
        args = self.exhausted_voice()
        with mock.patch.object(jobs.voice_notes, "decode_import", return_value=b"clip"):
            result = self.model.handle("importvoice", dict(args, audio="audio"))
        self.assertEqual(result["resumed"], 1)
        with mock.patch.object(
            voice, "recognize", return_value=dict(text="希望增加打印", engine="SenseVoice")
        ) as run:
            self.assertFalse(self.model.handle("transcribe", args)["resumed"])
            self.assertTrue(jobs.run_one(self.model))
            self.assertFalse(jobs.run_one(self.model))
            run.assert_called_once()
        self.assertEqual([t["category"] for t in self.items()], ["需求"])
        self.model.submit_chat.assert_not_called()

    def test_native_transcript_after_retries_requires_committed_scan(self):
        args = self.exhausted_voice()
        table = fixture.events.table_for(base.B)
        self.env.con.execute(f"ALTER TABLE {table} ADD COLUMN packed_info_data BLOB")
        self.env.con.execute(
            f"UPDATE {table} SET packed_info_data=? WHERE local_type=34", (packed_text("导出闪退"),)
        )
        self.cli("scan", "--session", base.B, "--days", "1")
        self.assertFalse(jobs.run_one(self.model))
        self.model.handle("extract", dict(session=base.B, days=1))
        self.assertTrue(jobs.run_one(self.model))
        self.assertEqual([t["category"] for t in self.items() if t["source"] == args["ref"]], ["故障"])

    def test_no_auto_resume_when_closed_or_disabled(self):
        args = self.exhausted_voice()
        key = jobs.voice_notes.identity(self.model, base.B, args["ref"])
        with console.connect(self.model.data, True) as db:
            for wrong in [(base.A, *key[1:]), (*key[:2], key[2] + 1, key[3]), (*key[:3], "other")]:
                self.assertFalse(jobs.voice_notes.resume_analysis(db, wrong))
            db.execute("UPDATE tasks SET status='已完成'")
            self.assertFalse(jobs.voice_notes.resume_analysis(db, key))
            db.execute("UPDATE tasks SET status='待确认'")
        self.model.handle("client", dict(session=base.B, watching=False))
        with console.connect(self.model.data, True) as db:
            self.assertFalse(jobs.voice_notes.resume_analysis(db, key))

    def test_delayed_voice_beyond_recent_messages_is_still_found(self):
        self.queue_voice()
        table = fixture.events.table_for(base.B)
        self.env.con.execute(f"ALTER TABLE {table} ADD COLUMN packed_info_data BLOB")
        self.env.con.execute(
            f"UPDATE {table} SET packed_info_data=? WHERE local_type=34",
            (packed_text("希望增加双面打印"),),
        )
        with self.env.con:
            self.env.con.execute(
                f"""WITH RECURSIVE ids(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM ids WHERE x<5001)
                INSERT INTO {table}(real_sender_id,create_time,local_type,message_content)
                SELECT 2,?,1,'后续消息' FROM ids""",
                (self.now + 50,),
            )
        with mock.patch.object(console, "body", wraps=console.body) as read_text:
            self.assertTrue(jobs.run_one(self.model))
            self.assertEqual(self.items()[0]["category"], "需求")
            read_text.assert_not_called()
        self.assertIn("希望增加双面打印", self.items()[0]["detail"])
        self.model.submit_chat.assert_not_called()

    def test_transcript_words_cannot_set_job_state(self):
        self.queue_voice()
        text = "希望增加需人工核对选项，提示原消息不可用"
        with mock.patch.object(
            jobs.voice_notes, "analyze", return_value=dict(text=text, engine="SenseVoice")
        ):
            self.assertTrue(jobs.run_one(self.model))
        self.assertEqual(self.status()["jobs"][0]["state"], "待审核")
        self.assertIn(text, self.items()[0]["detail"])
        self.model.submit_chat.assert_not_called()

    def test_analysis_save_failure_rolls_back_then_allows_retry(self):
        self.queue_voice()
        result = dict(text="导出闪退。另一个需求，希望增加打印", engine="SenseVoice")
        original = jobs.ledger.save

        def fail_update(db, session, req, *args):
            if req.get("id"):
                raise ValueError("不要泄露此内容")
            return original(db, session, req, *args)

        with mock.patch.object(jobs.voice_notes, "analyze", return_value=result):
            with mock.patch.object(jobs.ledger, "save", side_effect=fail_update):
                self.assertTrue(jobs.run_one(self.model))
            job = self.status()["jobs"][0]
            self.assertEqual(job["state"], "失败")
            self.assertNotIn("不要泄露此内容", job["result"])
            self.assertEqual(len(self.items()), 1)
            self.assertFalse(self.model.messages(base.B, 1, "增加打印", 80)["rows"])
            self.model.handle("retryjob", dict(session=base.B, id=job["id"]))
            self.assertTrue(jobs.run_one(self.model))
        self.assertCountEqual([t["category"] for t in self.items()], ["需求", "故障"])
        self.assertFalse(jobs.run_one(self.model))
        self.model.submit_chat.assert_not_called()
