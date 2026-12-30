"""Local UI regression test. Only use an installed Chrome and synthetic data."""
import base64
import unittest
from unittest import mock
from pathlib import Path

import test_wechat_console as fixture

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None

CHROME = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")


@unittest.skipUnless(sync_playwright and CHROME.is_file(), "Requires installed Playwright and Chrome")
class WorkspaceTests(unittest.TestCase):
    def test_focus_at_scroll_edges_and_narrow_desk(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        overview = env.model.overview

        def many_clients(*args, **kwargs):
            data = overview(*args, **kwargs)
            sample = data["sessions"][0]
            data["sessions"].extend(dict(sample, id=f"demo_{i}", name="项目组 " + str(i))
                                    for i in range(65))
            return data

        env.model.overview = many_clients
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1280, "height": 838})
            page.set_default_timeout(4500)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.click("nav [data-id=desk]")
            page.click("#work [data-do=directory]")
            self.assertTrue(page.locator(".client-search").evaluate("e=>e===document.activeElement"))
            rows = page.locator(".directory-profile")
            self.assertEqual(rows.count(), 30)
            self.assertEqual(page.inner_text(".directory-page"), "1 / 3")
            page.keyboard.press("ArrowDown")

            def assert_focus_visible(container):
                # Include the painted outline, which scrollWidth does not measure.
                self.assertTrue(page.locator(container).evaluate("""box=>{
                  const el=document.activeElement, s=getComputedStyle(el);
                  const d=parseFloat(s.outlineWidth)+parseFloat(s.outlineOffset);
                  const r=el.getBoundingClientRect(), b=box.getBoundingClientRect();
                  return box.contains(el) && d>0 && r.left-d>=b.left && r.top-d>=b.top &&
                    r.right+d<=b.left+box.clientWidth && r.bottom+d<=b.top+box.clientHeight;
                }"""), container)

            assert_focus_visible(".directory-list")
            page.set_viewport_size({"width": 320, "height": 640})
            top = page.locator(".client-search").bounding_box()["y"]
            rows.last.focus()
            assert_focus_visible(".directory-list")
            self.assertEqual(page.locator(".client-search").bounding_box()["y"], top)
            page.keyboard.press("PageDown")
            page.click(".directory-footer .next")
            self.assertEqual(page.inner_text(".directory-page"), "3 / 3")
            self.assertTrue(page.is_disabled(".directory-footer .next"))
            self.assertEqual(rows.count(), 7)
            self.assertIn("demo_64", rows.last.inner_text())
            rows.last.click()
            self.assertEqual(page.input_value("#editor [name=session]"), "demo_64")
            page.keyboard.press("Escape")
            page.click("#work [data-do=directory]")
            self.assertEqual(page.inner_text(".directory-page"), "3 / 3")
            self.assertTrue(rows.last.evaluate("e=>e===document.activeElement"))
            page.click(".directory-footer .previous")
            self.assertEqual(page.inner_text(".directory-page"), "2 / 3")
            page.fill(".client-search", "demo_64")
            self.assertEqual(rows.count(), 1)
            self.assertEqual(page.locator(".directory-list").evaluate("e=>e.scrollTop"), 0)
            self.assertFalse(page.is_visible(".directory-page"))
            for width in (320, 390, 780, 1280):
                page.set_viewport_size({"width":width, "height":720})
                self.assertFalse(page.locator(
                    "#mediaView,.client-directory,.directory-list,.directory-entry,.directory-footer,.client-directory .tabs"
                ).evaluate_all("els=>els.some(e=>e.scrollWidth>e.clientWidth+1)"), width)
            page.click("#mediaView [data-do=closeMedia]")
            for width in (320, 390, 780, 820, 1280):
                page.set_viewport_size({"width": width, "height": 720})
                self.assertFalse(page.locator("#work,.desk-tabs,.desk-tabs button").evaluate_all(
                    "els=>els.some(e=>e.scrollWidth>e.clientWidth+1)"), width)
            page.keyboard.press("Meta+k")
            page.locator("#commandItems button").first.focus()
            assert_focus_visible("#commandItems")
            browser.close()

    def test_live_updates_keep_images_focus_and_message_actions(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        for i in range(80):
            env.insert(fixture.ROOM, 2, "历史消息 %d" % i)
        env.picture_fixture()
        room = fixture.events.table_for(fixture.ROOM)

        def incoming(text):
            env.con.execute("INSERT INTO %s(real_sender_id,create_time,local_type,message_content) "
                            "VALUES(2,unixepoch(),1,?)" % room, (text,))
            env.scan()

        incoming("保留这条消息")
        env.model.handle("task", dict(session=fixture.ROOM, title="保持记录"))
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1440, "height": 800})
            page.set_default_timeout(5000)
            errors = []
            page.on("pageerror", lambda e: errors.append(e.message))
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator(".photo img").wait_for()
            page.locator("[data-do=focusSearch]").click()
            page.fill("#search", "未提交的搜索")
            page.evaluate("""() => {
              window.kept = ['.photo img', '.line:last-child', '.person.active .avatar',
                '.person:not(.active)', '#inspector .avatar', '#types button'].map(s=>document.querySelector(s));
              window.removed = [];
              new MutationObserver(records=>{
                for(const record of records) for(const node of record.removedNodes)
                  if(node.nodeType===1 && (node.matches('.photo img') || node.querySelector('.photo img')))
                    window.removed.push(node.nodeName);
              }).observe(document.querySelector('#messages'), {childList:true,subtree:true});
            }""")
            env.insert(fixture.PEER, 2, "其他会话收到消息")
            env.scan()
            page.locator('#people .threadRow:first-child [data-id="wxid_peer"]').wait_for()
            self.assertEqual(page.evaluate("window.kept.map(el=>el?.isConnected)"), [True]*6)
            for text in ("第一条新消息", "第二条新消息"):
                incoming(text)
                page.locator(".line:last-child").filter(has_text=text).wait_for()
            self.assertEqual(page.evaluate("window.kept.map(el=>el?.isConnected)"), [True]*6)
            self.assertEqual(page.evaluate("window.removed"), [])
            self.assertEqual(page.input_value("#search"), "未提交的搜索")
            self.assertTrue(page.evaluate("document.activeElement.id==='search'"))
            self.assertEqual(page.locator(".line").count(), 80)
            page.locator(".line").filter(has_text="保留这条消息").locator('[data-do=compose]').click()
            self.assertIn("保留这条消息", page.locator("#editor blockquote").inner_text())
            page.keyboard.press("Escape")
            page.locator(".line").filter(has_text="保留这条消息").locator('[data-do=from]').click()
            self.assertEqual(page.input_value('#editor [name=title]'), "保留这条消息")
            page.keyboard.press("Escape")
            with page.expect_request("**/api/messages"):
                page.route("**/api/messages", lambda route: (
                    page.locator("#messages").evaluate("box=>box.scrollTop=240"), route.continue_()
                ), times=1)
                incoming("上翻时的新消息")
            page.locator("#jump").wait_for()
            self.assertEqual(page.locator("#messages").evaluate("box=>box.scrollTop"), 240)
            page.locator("#jump").click()
            page.locator(".line:last-child").filter(has_text="上翻时的新消息").wait_for()
            page.locator('nav [data-id=ledger]').click()
            page.locator(".record").wait_for()
            page.evaluate("""() => {
              window.recordNode=document.querySelector('.record');
              window.selectNode=document.querySelector('.ledger-tools select');
              window.oldSeq=find(sid).seq;
            }""")
            incoming("台账页面收到消息")
            for _ in range(100):
                if page.evaluate("find(sid).seq>window.oldSeq && !updating"):
                    break
                page.wait_for_timeout(50)
            else:
                self.fail("台账未收到新消息更新")
            self.assertTrue(page.evaluate("window.recordNode.isConnected && window.selectNode.isConnected"))
            self.assertFalse(errors)
            browser.close()

    def test_automatic_stickers_inline_faces_and_live_badges(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        text = "示例[发呆][捂脸][保留原文]<script>"
        env.insert(fixture.ROOM, 2, text)
        env.con.execute("INSERT INTO %s VALUES(NULL,2,unixepoch(),47,?,NULL)" %
                        fixture.events.table_for(fixture.ROOM),
                        ('<msg><emoji cdnurl="https://vweixinf.tc.qq.com/example"/></msg>',))
        env.scan()
        session = env.args.wechat_account / "session/session.db"
        session.parent.mkdir()
        with fixture.console.connect(session, True) as db:
            db.execute("CREATE TABLE SessionTable(username,summary,unread_count)")
            db.execute("INSERT INTO SessionTable VALUES(?,?,0)", (fixture.ROOM, text))
        faces = fixture.console.expressions.index({"expression_4.png": png, "2_05.png": png,
            "newemoji-config.xml": "<newemoji><emoji><cn-value>[捂脸]</cn-value><fileName>2_05.png</fileName></emoji></newemoji>".encode()})
        with mock.patch.object(fixture.console.expressions, "catalog", return_value=faces), \
             mock.patch.object(fixture.console.cards, "official_image", return_value={"payload": png, "mime":"image/png"}) as fetch, \
             sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            dialogs = []
            page.on("dialog", lambda d: (dialogs.append(d.type), d.dismiss()))
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator(".sticker img").wait_for()
            self.assertFalse(dialogs)
            self.assertTrue(fetch.called)
            bubble = page.locator(".bubble").filter(has_text="示例")
            self.assertEqual(bubble.text_content(), text)
            self.assertEqual(bubble.locator(".wx-face img").count(), 2)
            self.assertEqual(page.locator(".snippet .wx-face img").count(), 2)
            self.assertTrue(bubble.locator("img").first.evaluate("async img=>{await img.decode();return !!img.naturalWidth}"))
            page.locator(".sticker").click()
            page.locator(".media-body img").wait_for()
            page.keyboard.press("Escape")
            for count in (1, 125, 0):
                with fixture.console.connect(session, True) as db:
                    db.execute("UPDATE SessionTable SET unread_count=?", (count,))
                for selector in ("nav .unread", "#people .unread"):
                    if count:
                        page.locator(selector).filter(has_text="99+" if count>99 else str(count)).wait_for()
                    else:
                        page.locator(selector).wait_for(state="detached")
                if count == 1:
                    page.locator("#display").click()
                    page.locator("#types").get_by_text("未读",exact=True).click()
                    self.assertEqual(page.locator(".person").count(),1)
                    self.assertIn("(1)",page.title())
                    page.locator("#people .person").click()
                    page.locator("nav .unread").wait_for(state="detached")
                    page.locator("#people .person").wait_for(state="detached")
                    page.locator("#refresh").click()
                    page.locator("#types").get_by_text("全部",exact=True).click()
                    page.locator("#people .person").first.wait_for()
                    self.assertEqual(page.locator("#people .unread").count(), 0)
            self.assertNotIn("99+",page.title())
            browser.close()

    def test_image_click_before_thumbnail_and_automatic_full_size(self):
        import threading
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        png = env.quote_fixture()
        bridge = env.model.bridge
        bridge.probe = mock.Mock(return_value=(None, ["loadimage"]))
        bridge.submit = mock.Mock(return_value={"submitted": True, "original": True})
        gate = threading.Event()
        self.addCleanup(gate.set)
        original = env.model.picture
        def delayed(session, ref, thumb):
            if thumb:
                gate.wait(5)
            return original(session, ref, thumb)
        env.model.picture = delayed
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            photo = page.locator(".photo:not(.quoted-photo)")
            self.assertFalse(photo.locator("img").count())
            active_requests = []
            page.on("request", lambda r: active_requests.append(r.post_data_json) if r.url.endswith("/loadimage") else None)
            bridge.submit.assert_not_called()
            photo.click()
            page.locator('#viewer span').filter(has_text="正在下载原图").wait_for()
            bridge.submit.assert_called_once_with("loadimage", fixture.ROOM, server_id=7199254740993123456)
            page.locator('#viewer span').filter(has_text="仅有缩略图").wait_for()
            self.assertGreater(page.locator("#viewer img").bounding_box()["width"], 400)
            gate.set()
            path = next(env.root.rglob("*_t.dat"))
            bubble = env.args.wechat_account.parent / "cache/2026-12/Message" / path.parents[2].name / "Bubble"
            bubble.mkdir(parents=True)
            (bubble / path.name.replace("_t.dat","_b.dat")).write_bytes(path.read_bytes())
            page.locator('#viewer span').filter(has_text="缓存预览图").wait_for()
            path.with_name(path.name.replace("_t.dat","_h.dat")).write_bytes(bytes(b ^ 0x5A for b in png))
            page.locator('#viewer span').filter(has_text="原图 ·").wait_for()
            page.keyboard.press("Escape")
            page.locator(".quoted-photo").click()
            page.locator('#viewer span').filter(has_text="原图 ·").wait_for()
            self.assertEqual(len(active_requests), 1)
            self.assertEqual(set(active_requests[0]), {"session", "ref"})
            page.locator("#viewer img").click()
            page.locator("#viewer img.zoom").wait_for()
            page.keyboard.press("Escape")
            self.assertFalse(page.locator("#viewer").is_visible())
            browser.close()

    def test_image_retry_after_wechat_reconnects_with_viewer_open(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.quote_fixture()
        bridge = env.model.bridge
        bridge.probe = mock.Mock(return_value=(None, []))
        bridge.submit = mock.Mock(return_value={"error": "微信未连接"})
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator(".quoted-photo").click()
            label = page.locator("#viewer span")
            label.filter(has_text="微信未连接").wait_for()
            bridge.probe.return_value = (None, ["loadimage"])
            bridge.submit.reset_mock()
            bridge.submit.return_value = {"submitted": True, "original": False}
            label.get_by_role("button", name="重新读取").click()
            label.filter(has_text="正在下载普通大图").wait_for()
            path = next(env.root.rglob("*_t.dat"))
            path.with_name(path.name.replace("_t.dat", ".dat")).write_bytes(path.read_bytes())
            label.filter(has_text="普通大图 ·").wait_for()
            self.assertTrue(page.locator("#viewer img").is_visible())
            bridge.submit.assert_called_once_with("loadimage", fixture.ROOM, server_id=7199254740993123456)
            browser.close()

    def test_original_timeout_keeps_standard_image_and_close_cancels_poll(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.quote_fixture()
        path = next(env.root.rglob("*_t.dat"))
        path.with_name(path.name.replace("_t.dat",".dat")).write_bytes(path.read_bytes())
        bridge = env.model.bridge
        bridge.probe = mock.Mock(return_value=(None, ["loadimage"]))
        bridge.submit = mock.Mock(return_value={"submitted": True, "original": True})
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.evaluate("() => { sleepUntilRetry = () => new Promise(r => setTimeout(r, 10)); }")
            page.locator(".quoted-photo").click()
            label = page.locator("#viewer span")
            label.filter(has_text="可能已过期").wait_for()
            self.assertIn("普通大图", label.inner_text())
            self.assertTrue(page.locator("#viewer img").is_visible())
            bridge.submit.assert_called_once()
            page.keyboard.press("Escape")
            env.model.image_requests.clear()
            bridge.submit.return_value = {"error": "微信已离线"}
            page.evaluate("""() => {
                sleepUntilRetry = ms => ms === 800 ? new Promise(r => window.resumePoll = r)
                    : new Promise(r => setTimeout(r, ms));
            }""")
            page.locator(".photo:not(.quoted-photo)").click()
            label.filter(has_text="微信已离线").wait_for()
            page.keyboard.press("Escape")
            page.evaluate("window.resumePoll()")
            self.assertFalse(page.locator("#viewer").is_visible())
            self.assertEqual(bridge.submit.call_count, 2)
            browser.close()

    def test_chat_toolbar_actions_and_keyboard(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1280, "height": 820})
            page.set_default_timeout(5000)
            errors = []
            page.on("pageerror", lambda error: errors.append(error.message))
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            toolbar = page.get_by_role("group", name="会话操作")
            toolbar.wait_for()
            self.assertTrue(toolbar.locator(".toolCount").is_hidden())
            page.evaluate("""() => {
                window.keptToolbar = document.querySelector(".toolbar");
                find(sid).prefs.enabled = true;
                data.tasks = Array.from({length: 105}, () => ({session:sid, status:"进行中"}));
                renderInspector();
            }""")
            self.assertEqual(toolbar.locator(".toolCount").inner_text(), "99+")
            self.assertTrue(toolbar.locator(".dot").is_visible())
            self.assertIn("105 个待办", toolbar.locator("[data-do=details]").get_attribute("aria-label"))
            self.assertTrue(page.evaluate("window.keptToolbar.isConnected"))
            for width in (1920, 1440, 1161, 1024, 781, 768, 691, 690, 541, 540, 421, 390, 320):
                page.set_viewport_size({"width": width, "height": 720})
                # matchMedia changes the inspector on the next frame, which also
                # changes the available width for the container query.
                page.wait_for_function("() => document.querySelector('#inspector').hidden === (innerWidth < 1440)")
                controls = toolbar.locator("button:visible")
                self.assertEqual(controls.count(), 6, width)
                stacked = page.locator("#chat").evaluate("el => el.clientWidth <= 540")
                self.assertEqual(toolbar.locator("button span:visible").count(), 6 if stacked else 4, width)
                self.assertEqual(toolbar.locator("[data-do=details] svg").is_hidden(), stacked, width)
                self.assertTrue(controls.evaluate_all("""buttons => buttons.every((b,i) =>
                    !i || buttons[i-1].getBoundingClientRect().right <= b.getBoundingClientRect().left + 0.5
                )"""), width)
                self.assertEqual(controls.evaluate_all("""buttons => buttons.filter(b =>
                    b.scrollWidth > b.clientWidth + 1 || b.scrollHeight > b.clientHeight + 1 ||
                    b.clientWidth < 44 || b.clientHeight < 40 ||
                    b.getBoundingClientRect().left < 0 || b.getBoundingClientRect().right > innerWidth
                ).map(b => b.dataset.do)"""), [], width)
            toolbar.locator("[data-do=compose]").focus()
            for key, action in (("ArrowLeft", "details"), ("Home", "compose"), ("ArrowRight", "suggest"),
                                ("Tab", "add"), ("End", "details")):
                page.keyboard.press(key)
                self.assertEqual(page.evaluate("document.activeElement.dataset.do"), action)
            page.keyboard.press("Enter")
            page.locator("#inspector").wait_for()
            self.assertEqual(page.locator('#chat [data-do=details][aria-expanded=true]').count(), 2)
            page.keyboard.press("Escape")
            self.assertTrue(toolbar.locator("[data-do=details]:focus").is_visible())
            self.assertEqual(page.locator('#chat [data-do=details][aria-expanded=false]').count(), 2)
            for action, heading in (("add", "新增事项"), ("summary", "生成会话总结"), ("prefs", "会话设置")):
                button = toolbar.locator(f"[data-do={action}]")
                button.click()
                self.assertEqual(page.inner_text("#editor h2"), heading)
                page.keyboard.press("Escape")
                page.keyboard.press(button.get_attribute("aria-keyshortcuts").lower())
                self.assertEqual(page.inner_text("#editor h2"), heading)
                page.keyboard.press("Escape")
            self.assertEqual(errors, [])
            browser.close()

    def test_local_workspace(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.handle("prefs", dict(session=fixture.ROOM, enabled=True, keyword="打印",
                                       answer="已记录需求", pinned=True, label="产品交流小组" * 7))
        env.insert(fixture.ROOM, 2, "打印版式" * 50)
        env.scan()
        env.model.process_rules()
        env.model.handle("task", dict(session=fixture.ROOM, title="确认演示时间",
                                      status="进行中", category="跟进"))
        env.model.handle("report", dict(session=fixture.ROOM, content="讨论打印版式"))
        errors = []
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1440, "height": 820})
            page.set_default_timeout(5000)
            page.on("pageerror", lambda error: errors.append(error.message))
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator("#inspector").wait_for()
            for action, heading in (("edit", "编辑事项"), ("review", "审核回复")):
                page.locator(f"#inspector [data-do={action}]").click()
                self.assertEqual(page.locator("#editor h2").inner_text(), heading)
                page.keyboard.press("Escape")
            page.locator("#inspector [data-do=readSummary]").click()
            self.assertEqual(page.locator(".media-body").inner_text(), "讨论打印版式")
            page.keyboard.press("Escape")
            page.locator("#display").click()
            self.assertEqual(page.locator(".snippet").count(), 0)
            page.locator("#display").click()
            self.assertEqual(page.locator(".snippet").count(), 2)

            page.keyboard.press("Meta+k")
            page.keyboard.press("ArrowDown")
            page.keyboard.press("Enter")
            page.locator("#records .record").wait_for()
            page.keyboard.press("Meta+k")
            page.fill("#commandInput", fixture.ROOM)
            page.keyboard.press("Enter")
            page.locator("#chat .line").first.wait_for()
            for width in (1440, 1161, 1024, 781, 780, 390, 320):
                page.set_viewport_size({"width": width, "height": 720})
                page.locator("[data-do=focusSearch]").click()
                self.assertTrue(page.locator("#search").is_visible())
                overflow = page.locator("main,main>section,header,.line,.bar,.bottom,.toolbar").evaluate_all(
                    "els => els.filter(e=>e.scrollWidth>e.clientWidth+1).map(e=>e.id||e.className)")
                self.assertEqual(overflow, [], width)
                page.locator("[data-do=clearSearch]").click()
            page.locator("#chat header [data-do=details]").click()
            page.locator("#inspector").wait_for()
            page.keyboard.press("Escape")
            page.locator("#inspector").wait_for(state="hidden")
            page.locator("[data-do=back]").click()
            page.locator("#people").wait_for()
            page.set_viewport_size({"width": 390, "height": 720})
            page.locator("#commands").click()
            page.locator("#closePalette").click()
            self.assertFalse(page.locator("#palette").is_visible())
            self.assertEqual(errors, [])
            browser.close()

    def test_reply_with_or_without_quoted_text(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.add_init_script("Object.defineProperty(navigator,'clipboard',{value:{writeText:async t=>{window.copied=t}}})")
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator('.line [data-do=compose]').first.click()
            page.locator("#editor textarea").fill("好的")
            page.locator("#editor [type=submit]").click()
            self.assertIn("小叶",page.evaluate("window.copied"))
            self.assertTrue(page.evaluate("window.copied").endswith("\n好的"))
            page.locator('.line [data-do=compose]').first.click()
            page.locator("#editor textarea").fill("好的")
            page.uncheck("[name=includeQuote]")
            page.locator("#editor [type=submit]").click()
            self.assertEqual(page.evaluate("window.copied"),"好的")
            page.keyboard.press("Escape")
            page.locator(".toolbar [data-do=compose]").click()
            self.assertFalse(page.locator("#editor blockquote").count())
            page.locator("#editor textarea").fill("测试回复")
            page.locator("#editor [type=submit]").click()
            page.locator("#modal").wait_for(state="hidden")
            self.assertEqual(page.evaluate("window.copied"),"测试回复")
            browser.close()

    def test_delete_requires_wechat_confirmation(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        path = env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with fixture.console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,summary)")
            db.execute("CREATE TABLE SessionDeleteTable(username,delete_time)")
            db.executemany("INSERT INTO SessionTable VALUES(?,'测试')",[(fixture.ROOM,),(fixture.PEER,)])
        env.model.handle("report",dict(session=fixture.ROOM,content="保留总结"))
        env.model.handle("prefs",dict(session=fixture.ROOM,label="本机备注"))
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width":1440,"height":800})
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator('#inspector [data-do=deleteChat]').click()
            self.assertIn("产品交流小组",page.locator("#editor").inner_text())
            page.keyboard.press("Escape")
            self.assertFalse(page.locator("#deleteNotice").is_visible())
            button=page.locator('#people [data-session="123@chatroom"]')
            for cancel in (True,False):
                button.click()
                self.assertFalse(page.is_checked('[name=includeRecords]'))
                page.locator("#editor .danger").click()
                page.locator("#deleteNotice").wait_for()
                self.assertEqual(page.locator("#people .person").count(),2)
                self.assertIn("等待微信",page.locator("#deleteNotice").inner_text())
                if cancel:
                    page.locator('[data-do=cancelDelete]').click()
                    page.locator("#deleteNotice").wait_for(state="hidden")
                    with fixture.console.connect(env.model.data) as db:
                        self.assertFalse(db.execute("SELECT 1 FROM deletion_requests").fetchall())
            with fixture.console.connect(path, True) as db:
                db.execute("DELETE FROM SessionTable WHERE username=?", (fixture.ROOM,))
                db.execute("INSERT INTO SessionDeleteTable VALUES(?,unixepoch())",(fixture.ROOM,))
            button.wait_for(state="detached")
            page.locator("#chat h2").filter(has_text="小叶").wait_for()
            self.assertEqual(len(env.model.overview()["reports"]),1)
            self.assertEqual(page.locator("#people .person").count(),1)
            page.reload()
            page.locator(".person").wait_for()
            self.assertEqual(page.locator(".person").count(),1)
            browser.close()

    def test_reload_preserves_only_open_reply_for_same_account_and_recipient(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.bridge.probe = mock.Mock(return_value=(None, ["send"]))
        env.model.bridge.submit = mock.Mock()
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator(".line [data-do=compose]").first.click()
            page.locator("#editor textarea").fill("<草稿>\n未提交")
            page.locator("[name=includeQuote]").uncheck()
            quote = page.inner_text("#editor blockquote")
            page.reload()
            page.locator("#failure").filter(has_text="已恢复").wait_for()
            self.assertIn(fixture.ROOM, page.inner_text("#editor .replyTarget"))
            self.assertEqual(page.input_value("#editor textarea"), "<草稿>\n未提交")
            self.assertEqual(page.inner_text("#editor blockquote"), quote)
            self.assertFalse(page.is_checked("[name=includeQuote]"))
            self.assertTrue(page.is_enabled("#editor [type=submit]"))
            with page.expect_response("**/api/overview"):
                page.keyboard.press("Escape")
            self.assertIsNone(page.evaluate("sessionStorage.getItem('openReply')"))
            page.locator(".toolbar [data-do=compose]").click()
            page.locator("#editor textarea").fill("账号切换")
            old_scope = env.model.reply_scope
            env.model.reply_scope = "new-account"
            self.assertIn("账号已变化", env.model.submit_chat("send", dict(
                name="产品交流小组", text="账号切换", replyScope=old_scope), fixture.ROOM)["error"])
            page.reload()
            page.locator(".person").first.wait_for()
            self.assertFalse(page.is_visible("#modal"))
            self.assertIsNone(page.evaluate("sessionStorage.getItem('openReply')"))
            env.model.bridge.submit.assert_not_called()
            browser.close()

    def test_unknown_send_retains_reply_without_automatic_retry(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.bridge.probe = mock.Mock(return_value=(None, ["send"]))
        env.model.submit_chat = mock.Mock(return_value={"error":"微信未确认发送","unknown":True})
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width":1440, "height":800})
            page.set_default_timeout(5000)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.locator('#people [data-id="123@chatroom"]').click()
            page.locator(".toolbar [data-do=compose]").click()
            page.locator("#editor textarea").fill("待核对的回复")
            page.locator("#editor [type=submit]").click()
            page.locator("#failure").filter(has_text="微信未确认发送").wait_for()
            self.assertTrue(page.locator("#editor [type=submit]").is_disabled())
            self.assertTrue(page.locator("[data-do=copyReply]").is_enabled())
            self.assertEqual(page.input_value("#editor textarea"), "待核对的回复")
            page.reload()
            page.locator("#failure").filter(has_text="未确认发送").wait_for()
            self.assertEqual(page.input_value("#editor textarea"), "待核对的回复")
            self.assertTrue(page.is_disabled("#editor [type=submit]"))
            self.assertTrue(page.is_enabled("[data-do=copyReply]"))
            page.evaluate("document.querySelector('#editor').requestSubmit()")
            env.model.submit_chat.assert_called_once()
            browser.close()

    def test_default_native_actions_without_extra_dialogs(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        path = env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with fixture.console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username,unread_count,last_clear_unread_timestamp)")
            db.execute("INSERT INTO SessionTable VALUES(?,2,100)", (fixture.ROOM,))
            db.execute("CREATE TABLE SessionDeleteTable(username,delete_time)")
        env.model.handle("prefs", dict(session=fixture.ROOM, enabled=True, keyword="导出", answer="草稿"))
        env.insert(fixture.ROOM, 2, "请问如何导出")
        env.scan()
        env.model.process_rules()
        bridge = env.model.bridge
        bridge.probe = mock.Mock(return_value=(None, ["read", "send", "deletechat"]))
        bridge.submit = mock.Mock(return_value={"submitted": True})
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1440, "height": 800})
            page.set_default_timeout(6000)
            dialogs, errors = [], []
            page.on("dialog", lambda dialog: (dialogs.append(dialog.type), dialog.dismiss()))
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.goto((env.root / "微信会话管理.html").as_uri())
            with page.expect_response("**/api/read"):
                page.locator('#people [data-id="123@chatroom"]').click()
            bridge.submit.assert_called_once_with("read", fixture.ROOM)
            page.locator(".line [data-do=compose]").first.click()
            page.locator("#editor textarea").fill("回复内容")
            page.locator("#editor [type=submit]").click()
            page.locator("#modal").wait_for(state="hidden")
            self.assertIsNone(page.evaluate("sessionStorage.getItem('openReply')"))
            args = bridge.submit.call_args.args
            self.assertEqual(args[:2], ("send", fixture.ROOM))
            self.assertTrue(args[2].endswith("」\n回复内容"))
            page.locator('#inspector [data-do=review]').click()
            page.locator("#editor textarea").fill("修改后的回复")
            send = page.locator('[data-do=sendDraft]')
            bridge.submit.return_value = {"error":"发送失败"}
            send.click()
            page.locator("#failure").wait_for()
            self.assertEqual(env.model.overview()["drafts"][0]["status"], "待审核")
            bridge.submit.return_value = {"submitted":True}
            with page.expect_response("**/api/draft"):
                send.click()
            bridge.submit.assert_called_with("send", fixture.ROOM, "修改后的回复")
            self.assertEqual(env.model.overview()["drafts"][0]["status"], "已处理")
            self.assertEqual(page.locator('#people [data-do=deleteNow]').count(), 0)
            page.locator('#inspector [data-do=deleteNow]').click()
            page.locator("#deleteNotice").wait_for()
            bridge.submit.assert_called_with("deletechat", fixture.ROOM, "")
            self.assertEqual(bridge.submit.call_count, 5)
            self.assertEqual(page.locator("#people .person").count(), 2)
            self.assertEqual((dialogs, errors), ([], []))
            browser.close()
