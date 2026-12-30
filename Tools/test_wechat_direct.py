"""Offline media submissions. No real credentials, uploads or contacts."""
import hashlib
import io
import json
from unittest import mock
import unittest

import test_wechat_console as fixture
import test_wechat_web as web
import wechat_direct as direct
import wechat_assistant
import wechat_skill
import contextlib

SOURCE = "inbox@weclaw"


class DirectTests(unittest.TestCase):
    def setUp(self):
        env = self.env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        self.model = env.model
        self.bridge = env.model.bridge
        self.bridge.directory = env.root
        self.bridge.probe = mock.Mock(return_value=((1, b"x"*32), ["send", "forwardmedia"]))
        self.bridge.submit = mock.Mock(side_effect=self.submit)
        room = next(s for s in env.model.overview()["sessions"] if s["id"] == fixture.ROOM)
        self.request = dict(session=fixture.ROOM, name=room["name"], replyScope=env.model.reply_scope)
        path = env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with fixture.console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count)")
            db.executemany("INSERT INTO SessionTable VALUES(?,0)", [(SOURCE,), (fixture.ROOM,)])
        env.con.execute("INSERT INTO Name2Id VALUES(?)", (SOURCE,))
        env.con.execute("CREATE TABLE %s(local_id INTEGER PRIMARY KEY AUTOINCREMENT, real_sender_id INTEGER,"
                        "create_time INTEGER,local_type INTEGER,message_content TEXT,WCDB_CT_message_content INTEGER)"
                        % direct.events.table_for(SOURCE))
        for session in (SOURCE, fixture.ROOM):
            env.con.execute("ALTER TABLE %s ADD COLUMN server_id INTEGER" % direct.events.table_for(session))
        self.paths = [env.root / name for name in ("图.png", "test.mp4", "说明.pdf")]
        for path in self.paths:
            path.write_bytes(path.name.encode())
        self.patch(direct, "BOT_HOME", env.root)
        self.patch(direct, "account", mock.Mock(return_value=("test@im.wechat","token","test-im-bot")))
        self.api = self.patch(direct.Bot, "api", mock.Mock(side_effect=self.get_updates))
        self.exchange = self.patch(direct.native, "exchange", mock.Mock(return_value=2))
        self.upload = self.patch(direct.Bot, "upload", mock.Mock(side_effect=self.upload_media))
        self.share = self.patch(direct.share, "present", mock.Mock(side_effect=AssertionError))

    def patch(self, obj, name, value):
        patch = mock.patch.object(obj, name, value)
        self.addCleanup(patch.stop)
        return patch.start()

    def get_updates(self, endpoint, **params):
        self.assertEqual(endpoint, "getupdates")
        challenge = self.exchange.call_args.args[1]
        self.assertEqual(challenge["session"], SOURCE)
        return dict(msgs=[dict(from_user_id="test@im.wechat",message_type=1,context_token="context",
                              item_list=[dict(type=1,text_item=dict(text=challenge["text"]))])])

    def insert(self, session, sender, kind, xml, server_id):
        with fixture.console.connect(self.model.root / "message/message_0.db", True) as conn:
            conn.execute("INSERT INTO %s VALUES(NULL,?,unixepoch(),?,?,NULL,?)" %
                         direct.events.table_for(session), (sender, kind, xml, server_id))

    def upload_media(self, stream, name, kind, size, digest):
        self.assertEqual(hashlib.md5(stream.read()).hexdigest(), digest)
        inner = {"image":f'<img md5="{digest}"/>', "video":f'<videomsg md5="{digest}"/>',
                 "file":f'<appmsg><title>{name}</title><type>6</type><md5>{digest}</md5>'
                        f'<appattach><totallen>{size}</totallen></appattach></appmsg>'}[kind]
        self.xml = f"<msg>{inner}</msg>"
        self.insert(SOURCE, 4, direct.TYPES[kind][2], self.xml, 100+self.upload.call_count)

    def submit(self, action, session, *, source, server_id, kind):
        self.assertEqual((action, session, source, server_id),
                         ("forwardmedia", fixture.ROOM, SOURCE, 100+self.upload.call_count))
        self.insert(session, 1, kind, self.xml, server_id+100)
        return dict(submitted=True)

    def cli(self, *args):
        stdout = io.StringIO()
        with mock.patch.object(wechat_assistant,"model_for",return_value=self.model), contextlib.redirect_stdout(stdout):
            code = wechat_skill.main(["send","--session",fixture.ROOM,"--direct", *args,
                                      *[x for p in self.paths for x in ("--file",str(p))]])
        return code, json.loads(stdout.getvalue())

    def test_dry_and_execute(self):
        self.assertTrue(self.cli()[1]["ready"])
        self.exchange.assert_not_called()
        self.api.assert_not_called()
        code, result = self.cli("--execute")
        self.assertEqual(code,0,result)
        self.assertTrue(result["recorded"])
        self.assertEqual([i["status"] for i in result["items"]], ["recorded"]*3)
        self.assertEqual(self.bridge.submit.call_count,3)
        self.share.assert_not_called()

    def test_stops_before_upload_on_mismatch(self):
        self.api.side_effect = lambda *a, **kw: {"msgs":[]}
        self.assertEqual(self.cli("--execute")[1]["stage"],"verifyRelay")
        self.upload.assert_not_called()
        self.bridge.submit.assert_not_called()

    def test_no_fallback_or_retry(self):
        self.bridge.probe.return_value = (None, ["send"])
        self.assertEqual(self.cli("--execute")[0],2)
        self.exchange.assert_not_called()
        self.bridge.probe.return_value = ((1, b"x"*32), ["send","forwardmedia"])
        self.bridge.submit.side_effect = lambda *a,**kw: dict(unknown=True)
        self.assertEqual(self.cli("--execute")[0],3)
        self.assertEqual(self.bridge.submit.call_count,1)
        self.assertEqual(self.upload.call_count,1)

    def test_missing_xml_digest_requires_exact_original_and_new_local_id(self):
        data = b"original"
        sha = hashlib.sha256(data).digest()
        proof = "image", "image.png", len(data), hashlib.md5(data).hexdigest(), sha
        before = direct.watermark(self.model, SOURCE)
        self.insert(SOURCE, 4, 3, '<msg><img hdlength="8"/></msg>', 801)
        with mock.patch.object(self.model, "picture") as picture:
            for original, payload in ((False, data), (True, b"mismatch"), (True, data)):
                picture.return_value = dict(original=original, image_bytes=payload)
                if original and payload == data:
                    self.assertEqual(direct.wait_message(self.model,SOURCE,before,*proof,timeout=0),801)
                else:
                    with self.assertRaises(direct.RelayError):
                        direct.wait_message(self.model,SOURCE,before,*proof,timeout=0)
            with self.assertRaises(direct.RelayError):
                direct.wait_message(self.model,SOURCE,direct.watermark(self.model,SOURCE),*proof,timeout=0)

    def test_partial_batch_has_no_retry(self):
        def fail_second(*args):
            if self.upload.call_count == 2:
                raise direct.RelayError("上传失败")
            self.upload_media(*args)
        self.upload.side_effect = fail_second
        code, result = self.cli("--execute")
        self.assertEqual(code,2)
        self.assertTrue(result["partial"])
        self.assertEqual([i["status"] for i in result["items"]], ["recorded","pending","pending"])
        self.assertEqual(self.bridge.submit.call_count,1)

    @unittest.skipUnless(web.sync_playwright and web.CHROME.exists(), "requires installed browser")
    def test_direct_web_no_sheet(self):
        with web.sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(web.CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.goto((self.env.root/"微信会话管理.html").as_uri())
            page.click(f'#people [data-id="{fixture.ROOM}"]')
            page.locator(".line [data-do=compose]").first.click()
            page.fill("#editor textarea","保留正文")
            page.set_input_files(".reply-files input", [str(p) for p in self.paths])
            for width in (1280,375,320):
                page.set_viewport_size({"width":width,"height":740})
                self.assertFalse(page.locator("#modal,#editor,.reply-files,.file-review").evaluate_all(
                    "es=>es.some(e=>e.scrollWidth>e.clientWidth+1)"))
            page.get_by_role("button", name="直发附件").click()
            page.locator(".reply-files [role=status]").filter(has_text="核对 3 条").wait_for()
            self.assertEqual(page.input_value("#editor textarea"),"保留正文")
            self.assertEqual(self.bridge.submit.call_count,3)
            self.share.assert_not_called()
            browser.close()

    def test_media_proof(self):
        self.assertFalse(direct.matches('<msg><img md5="a"/></msg>',"image","b","",1))
        self.assertFalse(direct.matches('<msg><appmsg><type>5</type><md5>a</md5></appmsg></msg>',"file","a","",1))


class UploadTests(unittest.TestCase):
    def test_stream_upload_and_media_envelopes(self):
        with mock.patch.object(direct,"account",return_value=("test@im.wechat","test-token","test-im-bot")), \
             mock.patch.object(direct.http.client,"HTTPSConnection") as connect:
            bot = direct.Bot()
            bot.context = "fresh"
            conn = connect.return_value
            reply = conn.getresponse.return_value
            reply.status = 200
            reply.getheader.return_value = "media"
            for kind, upload, message in (("image",1,2), ("video",2,5), ("file",3,4)):
                connect.reset_mock()
                reply.read.side_effect = [b'{"upload_param":"opaque"}',b'{"ret":0}']
                content = b"test"*65536
                bot.upload(io.BytesIO(content), "sample", kind, len(content), hashlib.md5(content).hexdigest())
                self.assertEqual([c.args[0] for c in connect.call_args_list], [direct.API,direct.CDN,direct.API])
                alloc, send = conn.request.call_args_list
                self.assertEqual(json.loads(alloc.args[2])["media_type"], upload)
                self.assertEqual(sum(len(c.args[0]) for c in conn.send.call_args_list),len(content)+16)
                data = json.loads(send.args[2])["msg"]
                self.assertEqual(data["to_user_id"],"test@im.wechat")
                self.assertEqual(data["context_token"], "fresh")
                self.assertEqual(data["item_list"][0]["type"],message)
                self.assertNotIn("test-token",str(conn.putheader.call_args_list))

    def test_redirect_or_rejection_cannot_send(self):
        with mock.patch.object(direct,"account",return_value=("test@im.wechat","test-token","test-im-bot")), \
             mock.patch.object(direct.http.client,"HTTPSConnection") as connect:
            reply = connect.return_value.getresponse.return_value
            reply.status = 200
            bot = direct.Bot()
            bot.context = "fresh"
            for response in (b'{"ret":-2}', b'{"upload_full_url":"https://example.org/c2c/upload"}'):
                reply.read.return_value = response
                with self.assertRaises(direct.RelayError):
                    bot.upload(io.BytesIO(b"x"),"a","file",1,hashlib.md5(b"x").hexdigest())
            self.assertEqual(connect.call_count,2)
            connect.return_value.send.assert_not_called()
