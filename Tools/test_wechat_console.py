"""Synthetic console tests, without real contacts or external services."""
import base64
import json
from pathlib import Path
import re
import sqlite3
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import urllib.request
import urllib.error

import wechat_events as events
import wechat_console as console

ROOM, PEER, SELF = "123@chatroom", "wxid_peer", "wxid_self"


class ConsoleTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        db = self.root/"wxid_self_abcd/db_storage"
        (db/"message").mkdir(parents=True)
        (db/"contact").mkdir()
        self.args = SimpleNamespace(store=self.root/"events.sqlite",wechat_account=db,
                                    keys_file=self.root/"keys.json")
        self.args.keys_file.write_text("{}")
        with console.connect(db/"contact/contact.db",True) as contacts:
            contacts.execute("CREATE TABLE contact(username,remark,nick_name,alias)")
            contacts.executemany("INSERT INTO contact VALUES(?,?,NULL,NULL)",
                                 [(ROOM,"产品交流小组"),(PEER,"小叶"),(SELF,"我")])
        self.con = sqlite3.connect(db/"message/message_0.db",isolation_level=None)
        self.addCleanup(self.con.close)
        self.con.execute("CREATE TABLE Name2Id(user_name TEXT)")
        self.con.executemany("INSERT INTO Name2Id VALUES(?)",[(SELF,),(PEER,),(ROOM,)])
        for session in (PEER,ROOM):
            self.con.execute("CREATE TABLE %s(local_id INTEGER PRIMARY KEY AUTOINCREMENT,"
                             "real_sender_id INTEGER,create_time INTEGER,local_type INTEGER,"
                             "message_content TEXT, WCDB_CT_message_content INTEGER)" % events.table_for(session))
        self.insert(PEER,2,"可以导出吗？")
        self.insert(ROOM,2,"请问可以按月导出报表吗？")
        self.insert(ROOM,1,"可以，选择报表后点导出。")
        self.insert(ROOM,2,"好的，希望下周能一起看看打印功能。")
        with console.connect(self.args.store,True) as store:
            events.initialize(store)
        self.scan()
        self.server=console.serve(self.args,0)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.model=self.server.console
        self.url="http://"+self.server.host
        self.token=re.search(r"#([\w-]+)",(self.root/"微信会话管理.html").read_text())[1]

    def insert(self,session,sender,text):
        self.con.execute("INSERT INTO %s VALUES(NULL,?,unixepoch(),1,?,NULL)" %
                         events.table_for(session),(sender,text))

    def scan(self):
        with console.connect(self.args.store,True) as db:
            events.scan(db,self.args.wechat_account,self.args.keys_file,None,{})

    def test_web_assets_stay_with_running_server_and_validation_is_specific(self):
        original = (console.WEB / "app.js").read_bytes()
        with mock.patch.object(console, "WEB", self.root):
            with urllib.request.urlopen(self.url + "/app.js") as res:
                self.assertEqual(res.read(), original)
        request = urllib.request.Request(self.url + "/api/deletechat",
            data=json.dumps(dict(session=ROOM,confirmed=False)).encode(),
            headers={"Origin":self.url,"Authorization":"Bearer "+self.token})
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request)
        with caught.exception as res:
            self.assertEqual(res.status,400)
            self.assertIn("删除确认",json.load(res)["error"])

    def test_same_origin_and_token(self):
        for origin,key,status in [(self.url,self.token,200),(self.url,"no",403),
                                  ("https://example.org",self.token,403)]:
            req=urllib.request.Request(self.url+"/api/overview",data=b"{}",
                                       headers={"Origin":origin,"Authorization":"Bearer "+key})
            try:
                with urllib.request.urlopen(req) as res:
                    self.assertEqual(res.status,status)
                    self.assertEqual(len(json.load(res)["sessions"]),2)
            except urllib.error.HTTPError as exc:
                self.assertEqual(exc.code,status)
                exc.close()

    def test_session_previews_are_optional_scoped_and_plain(self):
        self.assertTrue(all(not s["preview"] for s in self.model.overview()["sessions"]))
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,summary,last_msg_type,last_msg_sub_type,"
                       "last_msg_sender,last_sender_display_name)")
            db.executemany("INSERT INTO SessionTable VALUES(?,?,?,?,?,?)", [
                (ROOM, "下周\n跟进", 1, 0, PEER, None),
                (PEER, "<msg><appmsg/></msg>", 49, 6, SELF, None),
                ("unknown", "不可见", 1, 0, PEER, None),
            ])
        previews = {s["id"]: s["preview"] for s in self.model.overview()["sessions"]}
        self.assertEqual(previews, {ROOM: "小叶：下周 跟进", PEER: "[文件]"})
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET summary=?,last_sender_display_name='小叶' WHERE username=?",
                       ("小叶：" + "字"*120, ROOM))
            db.execute("UPDATE SessionTable SET summary='aeskey=hidden' WHERE username=?", (PEER,))
        self.assertEqual(self.model.previews({ROOM, PEER}), {ROOM: "小叶：" + "字"*93, PEER: "[文件]"})
        with console.connect(path, True) as db:
            db.execute("ALTER TABLE SessionTable RENAME TO LegacySessionTable")
        self.assertEqual(self.model.previews({ROOM}), {})

    def test_wechat_list_uses_native_pins_and_draft_order_without_changing_message_time(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,sort_timestamp,last_timestamp,is_hidden)")
            db.executemany("INSERT INTO SessionTable VALUES(?,?,?,0)", [(ROOM, 300, 100), (PEER, 200, 200)])
        contact = self.args.wechat_account / "contact/contact.db"
        with console.connect(contact, True) as db:
            db.execute("ALTER TABLE contact ADD COLUMN flag INTEGER DEFAULT 0")

        def flag(uid, value):
            with console.connect(contact, True) as db:
                db.execute("UPDATE contact SET flag=? WHERE username=?", (value, uid))

        def order():
            return [s["id"] for s in self.model.overview()["sessions"]]

        self.assertEqual(order(), [ROOM, PEER])
        self.assertEqual(self.model.overview()["sessions"][0]["time"], 100)
        self.model.handle("prefs", dict(session=ROOM, pinned=True))
        flag(PEER, 0x843)
        self.assertEqual(order(), [PEER, ROOM])
        self.assertTrue(self.model.overview()["sessions"][0]["nativePinned"])
        flag(ROOM, 0x802)
        self.assertEqual(order(), [ROOM, PEER])
        flag(PEER, 3)
        flag(ROOM, 0x10000002)
        self.assertEqual(order(), [PEER, ROOM])
        flag(ROOM, 2)
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET is_hidden=1 WHERE username=?", (ROOM,))
        self.assertEqual(order(), [PEER, ROOM])
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET is_hidden=0,sort_timestamp=150 WHERE username=?", (ROOM,))
        self.assertEqual(order(), [ROOM, PEER])
        self.model.handle("prefs", dict(session=ROOM, pinned=False))
        self.assertEqual(order(), [PEER, ROOM])

    def test_unread_count_and_read_receipts_without_new_messages(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count)")
            db.executemany("INSERT INTO SessionTable VALUES(?,?)", [(ROOM,102),(PEER,-1),("ignored",3)])
        overview = self.model.overview()
        self.assertEqual({s["id"]:s["unread"] for s in overview["sessions"]}, {ROOM:102,PEER:0})
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET unread_count=0")
        self.assertTrue(self.model.wait_for_change(overview["cursor"],0.05)["changed"])
        self.assertFalse(any(s["unread"] for s in self.model.overview()["sessions"]))

    def test_mutes_and_local_unread_watermark(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count,last_clear_unread_timestamp)")
            db.executemany("INSERT INTO SessionTable VALUES(?,?,100)", [(ROOM,4),(PEER,2)])
        contacts = self.args.wechat_account/"contact/contact.db"
        with console.connect(contacts, True) as db:
            db.execute("ALTER TABLE contact ADD COLUMN chat_room_notify INTEGER DEFAULT 0")
            db.execute("ALTER TABLE contact ADD COLUMN flag INTEGER DEFAULT 0")
            db.execute("UPDATE contact SET flag=515 WHERE username=?", (PEER,))
        def sessions():
            return {s["id"]:s for s in self.model.overview()["sessions"]}
        snapshot = sessions()
        self.assertTrue(all(s["muted"] and s["unread"] == 0 for s in snapshot.values()))
        old = self.model.revision()
        with console.connect(contacts, True) as db:
            db.execute("UPDATE contact SET chat_room_notify=1 WHERE username=?", (ROOM,))
            db.execute("UPDATE contact SET flag=3 WHERE username=?", (PEER,))
        self.assertNotEqual(old, self.model.revision())
        snapshot = sessions()
        self.assertEqual((snapshot[ROOM]["unread"],snapshot[PEER]["unread"]), (4,2))
        read = dict(session=ROOM,seq=snapshot[ROOM]["seq"],cleared=100,nativeUnread=4)
        self.model.handle("read",read)
        self.assertEqual(sessions()[ROOM]["unread"],0)
        with console.connect(path, True) as db:
            self.assertEqual(db.execute("SELECT unread_count FROM SessionTable WHERE username=?", (ROOM,)).fetchone()[0],4)
            db.execute("UPDATE SessionTable SET unread_count=5 WHERE username=?", (ROOM,))
        self.assertEqual(sessions()[ROOM]["unread"],1)
        self.model.handle("read",dict(read,nativeUnread=5))
        self.model.handle("read",read)
        self.assertEqual(sessions()[ROOM]["unread"],0)
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET unread_count=1,last_clear_unread_timestamp=101 WHERE username=?", (ROOM,))
        self.assertEqual(sessions()[ROOM]["unread"],1)

    def test_read_changes_only_console_and_reports_unsynced_to_old_clients(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count,last_clear_unread_timestamp)")
            db.execute("INSERT INTO SessionTable VALUES(?,2,100)", (ROOM,))
        state = self.model.overview()
        self.assertEqual(state["state"]["nativeActions"], [])
        snapshot = next(s for s in state["sessions"] if s["id"] == ROOM)
        read = dict(session=ROOM, seq=snapshot["seq"], nativeUnread=2, cleared=100, sync=True)
        self.assertIn("未更改", self.model.handle("read",read)["warning"])
        updated = next(s for s in self.model.overview()["sessions"] if s["id"] == ROOM)
        self.assertEqual((updated["unread"], updated["nativeUnread"]), (0, 2))

    def test_delete_only_after_verified_native_removal(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,is_hidden)")
            db.execute("CREATE TABLE SessionDeleteTable(username,delete_time)")
            db.executemany("INSERT INTO SessionTable VALUES(?,0)",[(ROOM,),(PEER,)])
        self.model.overview()
        for uid in (ROOM,PEER):
            self.model.handle("report",dict(session=uid,content="独立记录"))
            self.model.handle("task",dict(session=uid,title="事项",status="待处理",category="跟进"))
            self.model.handle("prefs",dict(session=uid,note="备注"))
        request=dict(session=ROOM,name="产品交流小组",includeRecords=True)
        with self.assertRaises(ValueError):
            self.model.handle("watchdelete",request)
        self.assertTrue(self.model.handle("deletechat",dict(request,confirmed=True))["error"])
        with console.connect(self.model.data) as db:
            self.assertFalse(db.execute("SELECT 1 FROM deletion_requests").fetchall())
        self.assertTrue(self.model.handle("watchdelete",dict(request,confirmed=True))["watching"])
        with console.connect(path, True) as db:
            db.execute("UPDATE SessionTable SET is_hidden=1 WHERE username=?",(ROOM,))
            db.execute("INSERT INTO SessionDeleteTable VALUES(?,unixepoch())",(ROOM,))
        self.assertEqual(len(self.model.overview()["reports"]),2)
        with console.connect(path, True) as db:
            db.execute("DELETE FROM SessionTable WHERE username=?",(ROOM,))
        snapshot=self.model.overview()
        self.assertEqual([s["id"] for s in snapshot["sessions"]],[PEER])
        for table in ("reports","tasks"):
            self.assertEqual([s["session"] for s in snapshot[table]],[PEER])
        with self.assertRaises(ValueError):
            self.model.handle("messages",dict(session=ROOM))
        with console.connect(path, True) as db:
            db.execute("INSERT INTO SessionTable VALUES(?,0)",(ROOM,))
        self.assertEqual(len(self.model.overview()["sessions"]),2)

    def test_native_changes_bound_to_snapshot_and_verified_removal(self):
        path = self.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count,last_clear_unread_timestamp)")
            db.execute("CREATE TABLE SessionDeleteTable(username,delete_time)")
            db.execute("INSERT INTO SessionTable VALUES(?,2,100)", (ROOM,))
        self.model.handle("prefs", dict(session=ROOM, note="仅成功删除后清理"))
        self.model.handle("report", dict(session=ROOM, content="保留"))
        snapshot = next(s for s in self.model.overview()["sessions"] if s["id"] == ROOM)
        target = dict(session=ROOM, name=snapshot["name"], seq=snapshot["seq"])
        read = dict(target, nativeUnread=2, cleared=100)
        delete = dict(target, confirmed=True)
        with mock.patch.object(self.model.bridge, "submit", return_value={"submitted": True}) as submit:
            self.assertIn("warning", self.model.handle("read", dict(read, nativeUnread=1)))
            self.assertIn("error", self.model.handle("send", dict(target, text="文"*1334)))
            self.assertIn("error", self.model.handle("send", dict(target, name="其他", text="不要发送")))
            self.assertIn("error", self.model.handle("deletechat", dict(delete, seq=-1)))
            submit.assert_not_called()
            self.assertTrue(self.model.handle("read", read)["submitted"])
            submit.assert_called_once_with("read", ROOM)
            self.assertTrue(self.model.handle("send", dict(target, text="文"*1333+"!"))["submitted"])
            submit.assert_called_with("send", ROOM, "文"*1333+"!")
            submit.return_value = {"error":"未提交"}
            self.assertIn("error", self.model.handle("deletechat", delete))
            with console.connect(self.model.data) as db:
                self.assertFalse(db.execute("SELECT 1 FROM deletion_requests").fetchall())
            submit.return_value = {"submitted": True}
            self.assertTrue(self.model.handle("deletechat", delete)["watching"])
            self.assertIn("error", self.model.handle("deletechat", delete))
            self.assertEqual(submit.call_count, 4)
        self.assertEqual(len(self.model.overview()["sessions"]), 2)
        with console.connect(path, True) as db:
            db.execute("DELETE FROM SessionTable")
            db.execute("INSERT INTO SessionDeleteTable VALUES(?,unixepoch())", (ROOM,))
        result = self.model.overview()
        self.assertEqual(result["state"]["syncedDeletions"], [ROOM])
        self.assertEqual(len(result["reports"]), 1)
        with console.connect(self.model.data) as db:
            self.assertFalse(db.execute("SELECT 1 FROM prefs WHERE session=?", (ROOM,)).fetchone())

    def test_filtered_rules_and_history(self):
        self.model.handle("prefs",dict(session=ROOM,enabled=True,keyword="导出",answer="请从报表页导出"))
        self.insert(ROOM,1,"导出")
        self.insert(ROOM,2,"打印")
        self.insert(PEER,2,"导出")
        self.insert(ROOM,2,"还有导出吗？")
        self.scan()
        self.model.process_rules()
        self.model.process_rules()
        drafts=self.model.overview()["drafts"]
        self.assertEqual(len(drafts),1)
        self.assertEqual((drafts[0]["session"],drafts[0]["sender"]),(ROOM,PEER))
        self.model.handle("draft",dict(session=ROOM,id=drafts[0]["id"],answer="确认",status="已处理"))
        self.assertEqual(self.model.overview()["drafts"][0]["status"],"已处理")
        self.assertEqual(len(self.model.handle("messages",dict(session=ROOM,query="打印"))["rows"]),2)
        self.assertEqual(self.model.handle("messages",dict(session=PEER,query="打印"))["rows"],[])

    def picture_fixture(self):
        image = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        digest = "a"*32
        table = events.table_for(ROOM)
        folder = self.args.wechat_account.parent/"msg/attach"/table[4:]/"2026-12/Img"
        folder.mkdir(parents=True)
        (folder/(digest+"_t.dat")).write_bytes(bytes(b ^ 0x5A for b in image))
        self.con.execute("ALTER TABLE %s ADD COLUMN packed_info_data BLOB" % table)
        self.con.execute("INSERT INTO %s VALUES(NULL,2,unixepoch(),3,'',NULL,?)" % table,
                         (digest.encode(),))
        return image

    def quote_fixture(self):
        payload=self.picture_fixture()
        table=events.table_for(ROOM)
        self.con.execute("ALTER TABLE %s ADD COLUMN server_id INTEGER" % table)
        self.con.execute("UPDATE %s SET server_id=7199254740993123456 WHERE local_type=3" % table)
        content=("<msg><appmsg><type>57</type><title>引用图片测试</title><refermsg>"
                 "<type>3</type><displayname>H</displayname><svrid>7199254740993123456</svrid>"
                 "<content><![CDATA[<msg><img md5='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'/>"
                 "</msg>]]></content></refermsg></appmsg></msg>")
        for session in (ROOM,PEER):
            self.con.execute("INSERT INTO %s(real_sender_id,create_time,local_type,message_content) "
                             "VALUES(2,unixepoch(),49,?)" % events.table_for(session),(content,))
        return payload

    def test_quoted_image_outside_search_and_session_isolation(self):
        payload=self.quote_fixture()
        result=self.model.messages(ROOM,0,"引用图片测试",1)
        self.assertEqual(len(result["rows"]),1)
        q=result["rows"][0]["card"]["quote"]
        self.assertEqual(q["who"],"H")
        self.assertNotIn("7199254740993123456",str(result))
        for thumb in [True,False]:
            self.assertEqual(self.model.picture(ROOM,q["imageRef"],thumb)["image_bytes"],payload)
        self.assertIn("error",self.model.picture(PEER,q["imageRef"],True))
        other=self.model.messages(PEER,0,"引用图片测试",1)["rows"][0]["card"]["quote"]
        self.assertNotIn("imageRef",other)
        self.assertIn("未同步",other["text"])

    def test_full_image_may_have_a_second_message_digest(self):
        image = self.picture_fixture()
        thumb = next(self.root.rglob("*_t.dat"))
        other = "b"*32
        xml = '<msg><img cdnthumbmd5="%s" md5="%s"/></msg>' % ("c"*32, other)
        self.con.execute("UPDATE %s SET message_content=? WHERE local_type=3" % events.table_for(ROOM), (xml,))
        ref = next(r["ref"] for r in self.model.messages(ROOM,0,"",80)["rows"] if r["kind"] == 3)
        self.assertTrue(self.model.picture(ROOM, ref, False)["thumbnail"])
        thumb.with_name("a"*32+".dat").write_bytes(thumb.read_bytes())
        self.assertFalse(self.model.picture(ROOM, ref, False)["original"])
        thumb.with_name(other+"_h.dat").write_bytes(thumb.read_bytes())
        self.assertTrue(self.model.picture(ROOM, ref, True)["thumbnail"])
        full = self.model.picture(ROOM, ref, False)
        self.assertTrue(full["original"])
        self.assertFalse(full["thumbnail"])
        self.assertEqual(full["image_bytes"], image)
        self.assertIn("error", self.model.picture(PEER, ref, False))

    def test_request_uses_quoted_source_and_deduplicates(self):
        self.quote_fixture()
        ref = self.model.messages(ROOM,0,"引用图片测试",1)["rows"][0]["card"]["quote"]["imageRef"]
        params = dict(session=ROOM, ref=ref, serverID=100, path="/tmp/ignored")
        with mock.patch.object(self.model.bridge, "submit", return_value={"submitted": True}) as submit:
            for invalid in (dict(params,session=PEER), dict(params,ref="message_0.db#999")):
                self.assertIn("error", self.model.handle("loadimage",invalid))
            self.model.picture(ROOM,ref,True)
            submit.assert_not_called()
            for _ in range(2):
                self.assertTrue(self.model.handle("loadimage",params)["submitted"])
            submit.assert_called_once_with("loadimage",ROOM,server_id=7199254740993123456)

    def test_image_from_session_only(self):
        image = self.picture_fixture()
        ref=self.model.handle("messages",dict(session=ROOM))["rows"][-1]["ref"]
        for session, expected in ((ROOM,200),(PEER,404)):
            req=urllib.request.Request(self.url+"/api/image",
                data=json.dumps(dict(session=session,ref=ref,thumbnail=True)).encode(),
                headers={"Origin":self.url,"Authorization":"Bearer "+self.token})
            try:
                with urllib.request.urlopen(req) as res:
                    self.assertEqual(res.status,expected)
                    self.assertEqual(res.headers["Content-Type"],"image/png")
                    self.assertEqual(res.headers["Cache-Control"],"no-store")
                    self.assertEqual(res.headers["X-Thumbnail"],"1")
                    self.assertEqual(res.read(),image)
            except urllib.error.HTTPError as exc:
                self.assertEqual(exc.code,expected)
                exc.close()
        self.assertFalse(list(self.root.rglob("*.png")))

    @unittest.skipUnless(hasattr(events.select, "kqueue"), "macOS kqueue")
    def test_live_cursor_does_not_drop_changes_between_requests(self):
        old=self.model.overview()["cursor"]
        self.assertFalse(self.model.wait_for_change(old,0.02)["changed"])
        self.insert(ROOM,2,"新增跟进")
        self.scan()
        self.assertTrue(self.model.wait_for_change(old,0.02)["changed"])
        latest=self.model.overview()["cursor"]
        self.assertNotEqual(old,latest)
        self.model.handle("report",dict(session=ROOM,content="保存记录"))
        self.assertTrue(self.model.wait_for_change(latest,0.02)["changed"])

    def group_fixture(self):
        with console.connect(self.args.wechat_account/"contact/contact.db",True) as contact:
            contact.executescript("""
                ALTER TABLE contact ADD COLUMN id INTEGER;
                UPDATE contact SET id=rowid;
                ALTER TABLE contact ADD COLUMN small_head_url TEXT;
                CREATE TABLE chatroom_member(room_id INTEGER, member_id INTEGER);
            """)
            for i in range(10):
                contact.execute("INSERT INTO contact(username,id,small_head_url) VALUES(?,?,?)",
                                ("member%d"%i,10+i,"https://wx.qlogo.cn/p/%d"%i))
                contact.execute("INSERT INTO chatroom_member VALUES(1,?)",(10+i,))
        self.model.overview(True)

    def test_group_grid_is_scoped_and_official_avatar_wins(self):
        self.group_fixture()
        def avatar(**kwargs):
            return self.model.handle("avatar",dict(id=ROOM,**kwargs))
        self.assertEqual(avatar(),{"tiles":9})
        self.assertEqual(avatar(tile=9),{"missing":True})
        self.assertEqual(avatar(tile=-1),{"missing":True})
        self.assertEqual(self.model.handle("avatar",dict(id="member0")),{"missing":True})
        with mock.patch.object(console.cards,"official_image",return_value={"payload":b"img"}) as fetch:
            self.assertIn("payload",avatar(tile=0))
            self.assertEqual(fetch.call_args.args[0],"https://wx.qlogo.cn/p/0")
            self.model.avatars[ROOM]="https://wx.qlogo.cn/group"
            self.assertIn("payload",avatar())
            self.assertEqual(fetch.call_args.args[0],"https://wx.qlogo.cn/group")

    def video_quote_fixture(self):
        image=self.quote_fixture()
        table=events.table_for(ROOM)
        self.con.execute("UPDATE %s SET local_type=43 WHERE local_type=3"%table)
        self.con.execute("UPDATE %s SET message_content=replace(message_content,'<type>3</type>','<type>43</type>') WHERE local_type=49"%table)
        directory=self.args.wechat_account.parent/"msg/video/2026-12"
        directory.mkdir(parents=True)
        poster=directory/("a"*32+"_thumb.png")
        poster.write_bytes(image)
        return poster

    def test_quoted_video_has_its_own_poster(self):
        poster=self.video_quote_fixture()
        result=self.model.messages(ROOM,0,"引用图片测试",1)
        message=result["rows"][0]
        quote=message["card"]["quote"]
        self.assertNotEqual(quote["videoRef"],message["ref"])
        request=dict(session=ROOM,ref=quote["videoRef"],mode="poster")
        self.assertEqual(self.model.handle("attachment",request)["path"],poster)
        self.assertIn("error",self.model.handle("attachment",dict(request,session=PEER)))
        self.assertIn("error",self.model.handle("attachment",dict(request,mode="video")))

    def test_ledger(self):
        task=dict(session=ROOM,title="核对报表",category="需求",status="待处理",source="message_0.db#1")
        self.model.handle("task",task)
        row=self.model.overview()["tasks"][0]
        with self.assertRaises(ValueError):
            self.model.handle("task",dict(row,session=PEER))
        self.model.handle("task",dict(row,status="已完成"))
        self.model.handle("report",dict(session=ROOM,content="测试总结"))
        view=self.model.overview()
        self.assertEqual(view["tasks"][0]["status"],"已完成")
        self.assertEqual(view["reports"][0]["content"],"测试总结")
        self.assertEqual(view["tasks"][0]["source"],task["source"])


if __name__=="__main__":
    unittest.main()
