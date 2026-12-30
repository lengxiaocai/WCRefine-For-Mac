"""Attachment tests use synthetic accounts. Never perform a real share."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest import mock
import urllib.error
import urllib.request

import test_wechat_console as fixture
import test_wechat_web as web
import wechat_assistant
import wechat_share
import wechat_skill


class ShareTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.model = self.env.model
        self.model.bridge.probe = mock.Mock(return_value=(None, ["send"]))
        self.model.bridge.submit = mock.Mock(return_value={"submitted": True})
        self.model.bridge.directory = self.env.root
        overview = self.model.overview()
        room = next(s for s in overview["sessions"] if s["id"] == fixture.ROOM)
        self.header = dict(replyScope=overview["state"]["replyScope"], name=room["name"], session=room["id"])
        self.present = self.enter_mock(wechat_share, "present")
        self.present.return_value = {"shared": True}

    def enter_mock(self, obj, name):
        patcher = mock.patch.object(obj, name)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def post(self, files, body, *, auth=True, **overrides):
        header = json.dumps(dict(self.header, files=files, **overrides), ensure_ascii=False).encode()
        req = urllib.request.Request(self.env.url + "/api/sharefiles", data=header + body, headers={
            "Content-Type":"application/octet-stream", "X-Manifest-Length":str(len(header)),
            "Origin":self.env.url, "Authorization":"Bearer "+(self.env.token if auth else "wrong")})
        try:
            with urllib.request.urlopen(req, timeout=4) as result:
                return result.status, json.load(result)
        except urllib.error.HTTPError as exc:
            with exc:
                return exc.code, json.load(exc)

    def test_streaming_same_names_and_cleanup(self):
        first = b"x" * (256 * 1024 + 9)
        second = b"abc"
        files = [dict(name="演示.mp4", size=len(buf)) for buf in (first, second)]
        captured = []

        def share(paths, target):
            self.assertIn(fixture.ROOM, target)
            self.assertEqual([p.read_bytes() for p in paths], [first, second])
            for p in paths:
                self.assertEqual(p.stat().st_mode & 0o777, 0o600)
                self.assertEqual(p.name, "演示.mp4")
            captured.extend(paths)
            return {"cancelled": True}

        self.present.side_effect = share
        self.assertEqual(self.post(files, first+second), (200, {"cancelled":True}))
        self.assertFalse(any(p.exists() for p in captured))
        self.model.bridge.submit.assert_not_called()

    def test_invalid_batches_and_session_binding(self):
        files = [dict(name="a.pdf", size=1)]
        self.assertEqual(self.post(files, b"x", auth=False)[0], 403)
        for change in (dict(session="missing"),dict(name="wrong"),dict(replyScope="other"),
                       dict(path="/tmp/untrusted"),dict(session=fixture.PEER)):
            self.assertEqual(self.post(files,b"x",**change)[0], 400)
        for name in ("../doc","/tmp/a","..","a:b","a\\b","a\x00","\u202e.png",""):
            self.assertEqual(self.post([dict(name=name,size=1)],b"x")[0],400)
        for values,body in ((files*10,b"x"*10),(files,b"xx"),([] ,b"x"),
                            ([dict(name="x",size=True)],b"x"),([dict(name="x",size=0)],b"")):
            self.assertEqual(self.post(values,body)[0],400)
        with self.model.share_lock:
            self.assertEqual(self.post(files,b"x")[0],409)
        self.model.bridge.directory = None
        self.assertEqual(self.post(files,b"x")[0],400)
        self.present.assert_not_called()

    def test_truncation_and_changed_target(self):
        raw = json.dumps(dict(self.header,files=[dict(name="a",size=2)])).encode()
        for payload in (b"a", b"ab"):
            with self.assertRaises(ValueError):
                wechat_share.receive(io.BytesIO(raw+payload),len(raw)+2,len(raw),
                                     mock.Mock(side_effect=["first","second"]))
        with self.assertRaises(ValueError):
            wechat_share.receive(io.BytesIO(),wechat_share.MAX_BYTES+2,1,mock.Mock())
        self.present.assert_not_called()

    def cli(self, *args, session=fixture.ROOM):
        output = io.StringIO()
        with mock.patch.object(wechat_assistant,"model_for",return_value=self.model), contextlib.redirect_stdout(output):
            code = wechat_skill.main(["send","--session",session,*args])
        return code, json.loads(output.getvalue())

    def test_file_cli_dry_run_and_result_codes(self):
        paths = [self.env.root/name for name in ("hello.pdf","样本.jpg","video.mp4")]
        args = []
        for path in paths:
            path.write_bytes(b"data")
            args.extend(["--file",str(path)])
        self.present.return_value = {"ready":True}
        code, result = self.cli(*args)
        self.assertEqual((code,result["ready"],result["count"],result["bytes"]), (0,True,3,12))
        self.present.assert_called_once_with(paths,"",probe=True)
        self.present.reset_mock()
        self.present.return_value = {"cancelled": True}
        self.assertEqual(self.cli(*args,"--execute")[0],1)
        self.assertFalse(self.present.call_args.kwargs["probe"])
        self.assertIn(fixture.ROOM,self.present.call_args.args[1])
        self.present.return_value = wechat_share.UNKNOWN
        self.assertEqual(self.cli(*args,"--execute")[0],3)
        link = self.env.root/"link"
        link.symlink_to(paths[0])
        self.assertEqual(self.cli("--file",str(link),"--execute")[0],2)
        self.assertEqual(self.cli(*args,session="missing")[0],2)
        self.assertEqual(self.present.call_count,2)
        self.model.bridge.submit.assert_not_called()

    def test_text_cli_and_explicit_execution(self):
        self.assertTrue(self.cli("--text","测试文字")[1]["ready"])
        self.assertEqual(self.cli("--text","测"*1334,"--execute")[0],2)
        self.model.bridge.submit.assert_not_called()
        path = self.env.args.wechat_account/"session/session.db"
        path.parent.mkdir()
        with fixture.console.connect(path,True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count)")
            db.execute("INSERT INTO SessionTable VALUES(?,0)",(fixture.ROOM,))
        with mock.patch("sys.stdin", io.StringIO("示例回复\n")):
            code, result = self.cli("--stdin","--execute")
        self.assertEqual((code,result["submitted"]),(0,True))
        self.model.bridge.submit.assert_called_once_with("send",fixture.ROOM,"示例回复")
        self.present.assert_not_called()

    @unittest.skipUnless(web.sync_playwright and web.CHROME.exists(), "requires installed browser")
    def test_review_sharing_does_not_approve_or_send_the_draft(self):
        self.model.handle("prefs", dict(session=fixture.ROOM, enabled=True, keyword="导出", answer="保留草稿"))
        self.env.insert(fixture.ROOM, 2, "如何导出")
        self.env.scan()
        self.model.process_rules()
        with web.sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(web.CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(4000)
            page.goto((self.env.root/"微信会话管理.html").as_uri())
            page.click("nav [data-id=reply]")
            page.click("#records [data-do=review]")
            page.set_input_files(".reply-files input", dict(name="样例.txt",mimeType="text/plain",buffer=b"abc"))
            self.assertTrue(page.is_disabled("[data-do=sendDraft]"))
            page.click(".file-review button")
            page.locator(".reply-files [role=status]").filter(has_text="分享已完成").wait_for()
            self.assertTrue(page.is_enabled("[data-do=sendDraft]"))
            self.assertEqual(page.input_value("#editor textarea"),"保留草稿")
            self.assertEqual(self.model.overview()["drafts"][0]["status"], "待审核")
            self.model.bridge.submit.assert_not_called()
            browser.close()

    @unittest.skipUnless(web.sync_playwright and web.CHROME.exists(), "requires installed browser")
    def test_reply_attachments_in_browser(self):
        self.present.side_effect = [{"cancelled":True}, {"shared":True}, wechat_share.UNKNOWN]
        errors = []
        with web.sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(web.CHROME),headless=True)
            page = browser.new_page(viewport={"width":1280,"height":800})
            page.set_default_timeout(4000)
            page.on("pageerror",lambda e:errors.append(e.message))
            page.goto((self.env.root/"微信会话管理.html").as_uri())
            page.click(f'#people [data-id="{fixture.ROOM}"]')
            page.locator(".line [data-do=compose]").first.click()
            text = page.locator("#editor textarea")
            text.fill("这段文字留在本机")
            picker = page.locator(".reply-files input")
            send = page.locator(".file-review button")
            status = page.locator(".reply-files [role=status]")
            doc = dict(name="a<文档>.pdf",mimeType="application/pdf",buffer=b"%PDF")
            picker.set_input_files([doc]*10)
            self.assertIn("最多 9",status.inner_text())
            picker.set_input_files(doc)
            text.evaluate("""el=>{
              const dt=new DataTransfer();
              dt.items.add(new File(["PNG"],"截图.png",{type:"image/png"}));
              el.dispatchEvent(new ClipboardEvent("paste",{clipboardData:dt,bubbles:true,cancelable:true}));
              const files=new DataTransfer();
              files.items.add(new File(["movie"],"视频.mp4",{type:"video/mp4"}));
              el.dispatchEvent(new DragEvent("drop",{dataTransfer:files,bubbles:true,cancelable:true}));
            }""")
            rows = page.locator(".file-queue .row")
            self.assertEqual(rows.count(),3)
            self.assertIn("a<文档>.pdf",rows.first.inner_text())
            self.assertTrue(page.is_disabled("#editor [type=submit]"))
            self.assertNotIn("截图.png",page.evaluate("sessionStorage.getItem('openReply')"))
            for width in (1280,375,320):
                page.set_viewport_size({"width":width,"height":740})
                self.assertFalse(page.locator("#modal,#editor,.reply-files,.file-queue,.file-review").evaluate_all(
                    "es=>es.some(e=>e.scrollWidth>e.clientWidth+1)"))
            send.click()
            status.filter(has_text="已取消").wait_for()
            self.assertEqual(rows.count(),3)
            rows.last.locator("button").click()
            self.assertEqual(rows.count(),2)
            send.click()
            status.filter(has_text="分享已完成").wait_for()
            self.assertEqual(rows.count(),0)
            self.assertEqual(text.input_value(),"这段文字留在本机")
            self.assertFalse(page.is_disabled("#editor [type=submit]"))
            text.fill("")
            picker.set_input_files(doc)
            send.click()
            status.filter(has_text="结果未知").wait_for()
            self.assertTrue(send.is_disabled())
            page.keyboard.press("Escape")
            page.click(".toolbar [data-do=compose]")
            self.assertEqual(rows.count(),0)
            self.assertEqual(self.present.call_count,3)
            self.model.bridge.submit.assert_not_called()
            self.assertFalse(errors)
            browser.close()


class HelperTests(unittest.TestCase):
    def test_share_sheet_exclusive_between_web_and_cli(self):
        import fcntl
        with wechat_share.HELPER.open("rb") as handle, mock.patch.object(subprocess,"run") as run:
            fcntl.flock(handle,fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = wechat_share.present([Path("private.pdf")],"peer")
            self.assertIn("正在分享",result["error"])
            run.assert_not_called()

    def test_no_retry_or_recipient_on_command_line(self):
        with mock.patch.object(subprocess,"run",side_effect=subprocess.TimeoutExpired("swift",330)) as run:
            self.assertTrue(wechat_share.present([Path("private.pdf")],"peer")["unknown"])
        run.assert_called_once()
        self.assertNotIn("private.pdf",str(run.call_args.args))
        self.assertNotIn("peer",str(run.call_args.args))
