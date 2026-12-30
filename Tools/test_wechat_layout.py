"""Conversation list, reading and reply layout, tested only with synthetic data."""
import re
import unittest
from unittest import mock

import test_wechat_console as fixture
from test_wechat_web import CHROME, sync_playwright

WECHAT, LOCAL, PLAIN = fixture.ROOM, fixture.PEER, "demo_0"


class StyleTests(unittest.TestCase):
    """Every page draws from one palette and one set of corners."""

    def setUp(self):
        self.css = (fixture.console.WEB / "app.css").read_text("utf-8")

    def test_colours_come_from_the_shared_palette(self):
        rules = self.css[self.css.index("}", self.css.index(":root {")):]
        stray = [c for c in re.findall(r"#[0-9a-fA-F]{3,8}\b", rules) if len(c) not in (5, 9)]
        # Only the full-screen media viewer and video covers use their own dark surface.
        self.assertLessEqual(set(stray), {"#fff", "#1e1e24"})
        self.assertNotRegex(self.css, r"(--[\w-]+): var\(\1\)")

    def test_corners_and_shadows_stay_uniform(self):
        self.assertLessEqual(set(re.findall(r"border-radius: ([^;]+);", self.css)),
                             {"var(--radius)", "var(--radius-small)", "var(--radius-panel)", "var(--radius-pill)",
                              "0", "50%", "0 0 var(--radius-panel) var(--radius-panel)"})
        self.assertLessEqual(set(re.findall(r"box-shadow: ([^;]+);", self.css)), {"var(--lift)", "var(--overlay)", "none"})
        self.assertNotIn("gradient(", self.css)


@unittest.skipUnless(sync_playwright and CHROME.is_file(), "Requires installed Playwright and Chrome")
class LayoutTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()

    def many_sessions(self):
        overview = self.env.model.overview

        def expanded(*args, **kwargs):
            data = overview(*args, **kwargs)
            sessions = {s["id"]: s for s in data["sessions"]}
            peer = sessions[LOCAL]
            peer.update(prefs=dict(peer["prefs"], pinned=True))
            sessions[WECHAT].update(nativePinned=True, unread=128, name="很长的会话名称" * 8)
            data["sessions"] = [sessions[WECHAT], peer] + [
                dict(peer, id="demo_%d" % i, name="同事 %d" % i, prefs=dict(peer["prefs"], pinned=False))
                for i in range(20)]
            return data

        self.env.model.overview = expanded

    def open(self, driver, width=1280, height=800):
        browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
        page = browser.new_page(viewport={"width": width, "height": height})
        page.set_default_timeout(5000)
        self.errors = []
        page.on("pageerror", lambda e: self.errors.append(e.message))
        page.goto((self.env.root / "微信会话管理.html").as_uri())
        page.locator("#people .person").first.wait_for()
        return browser, page

    def test_rows_are_ruled_and_pins_are_labelled_icons_in_both_densities(self):
        self.many_sessions()
        self.env.model.handle("task", dict(session=WECHAT, title="确认时间", status="进行中"))
        with sync_playwright() as driver:
            browser, page = self.open(driver)
            row = lambda uid: page.locator('.threadRow:has(.person[data-id="%s"])' % uid)
            for _ in range(2):
                self.assertTrue(page.locator(".threadRow").evaluate_all("""rows => rows.every((r, i) => {
                  const s = getComputedStyle(r), next = rows[i + 1]?.getBoundingClientRect().top;
                  return s.borderBottomStyle === 'solid' && parseFloat(s.borderBottomWidth) > 0 &&
                    s.borderBottomColor !== 'rgb(255, 255, 255)' &&
                    (next === undefined || Math.abs(next - r.getBoundingClientRect().bottom) < 0.5);
                })"""))
                for uid, label in ((WECHAT, "微信置顶"), (LOCAL, "本机置顶")):
                    pin = row(uid).locator(".pin")
                    self.assertTrue(pin.is_visible())
                    self.assertEqual(pin.get_attribute("title"), label)
                    self.assertEqual(pin.inner_text(), "")
                    self.assertEqual(page.get_by_role("button", name=label).count(), 1)
                self.assertEqual(row(PLAIN).locator(".pin").count(), 0)
                self.assertNotIn("置顶", page.inner_text("#people"))
                self.assertEqual(page.get_by_role("button", name="1 项待办").count(), 1)
                for width in (320, 390, 781, 1024, 1440):
                    page.set_viewport_size({"width": width, "height": 720})
                    self.assertFalse(page.locator("#people,.threadRow,.person,.entry").evaluate_all(
                        "els=>els.some(e=>e.scrollWidth>e.clientWidth+1)"), width)
                    # The pin, unread count and time never overlap.
                    self.assertTrue(row(WECHAT).evaluate("""r => {
                      const boxes = ['b.cut', '.kind', '.pin', '.unread', 'time']
                        .map(s => r.querySelector(s).getBoundingClientRect());
                      return boxes.every(b => b.width > 0) && boxes.every((a, i) => boxes.slice(i + 1).every(b =>
                        a.right <= b.left + .5 || b.right <= a.left + .5 || a.bottom <= b.top + .5 || b.bottom <= a.top + .5));
                    }"""), width)
                page.click("#display")
            row(WECHAT).hover()
            self.assertEqual(row(WECHAT).locator("time").evaluate("e=>getComputedStyle(e).visibility"), "hidden")
            self.assertTrue(row(WECHAT).locator(".pin").is_visible())
            self.assertEqual(self.errors, [])
            browser.close()

    def test_list_keyboard_navigation_and_empty_result(self):
        self.many_sessions()
        with sync_playwright() as driver:
            browser, page = self.open(driver)
            focused = lambda: page.evaluate("document.activeElement.dataset.id || document.activeElement.id")
            page.keyboard.press("/")
            page.keyboard.press("ArrowDown")
            self.assertEqual(focused(), WECHAT)
            page.keyboard.press("ArrowDown")
            page.keyboard.press("ArrowDown")
            self.assertEqual(focused(), PLAIN)
            self.assertEqual(page.locator("#people .person[tabindex='0']").count(), 1)
            page.evaluate("people()")
            self.assertEqual(focused(), PLAIN)
            page.keyboard.press("Enter")
            page.locator('.person.active[data-id="%s"]' % PLAIN).wait_for()
            page.keyboard.press("End")
            self.assertEqual(focused(), "demo_19")
            page.keyboard.press("Home")
            page.keyboard.press("ArrowUp")
            self.assertEqual(focused(), "filter")
            page.keyboard.type("没有这个会话")
            self.assertEqual(page.locator(".person").count(), 0)
            page.get_by_role("button", name="显示全部会话").click()
            self.assertEqual(page.locator(".person").count(), 22)
            self.assertEqual(focused(), "filter")
            page.set_viewport_size({"width": 390, "height": 720})
            page.click("[data-do=back]")
            self.assertEqual(focused(), PLAIN)
            page.click('.person[data-id="%s"]' % LOCAL)
            page.click("[data-do=back]")
            self.assertEqual(focused(), LOCAL)
            self.assertEqual(self.errors, [])
            browser.close()

    def test_consecutive_messages_share_a_heading_without_losing_sender_or_time(self):
        for text in ("第一句", "第二句", "第三句"):
            self.env.insert(WECHAT, 1, text)
        self.env.scan()
        with sync_playwright() as driver:
            browser, page = self.open(driver)
            page.click('.person[data-id="%s"]' % WECHAT)
            line = lambda text: page.locator(".line").filter(has_text=text)
            line("第三句").wait_for()
            has = lambda text: line(text).evaluate("e=>e.classList.contains('follow')")
            self.assertEqual([has(t) for t in ("第一句", "第二句", "第三句")], [False, True, True])
            self.assertEqual(line("第二句").locator(".who").evaluate("e=>e.firstChild.data"), "我")
            line("第二句").hover()
            self.assertEqual(line("第二句").locator(".who time").evaluate("e=>getComputedStyle(e).opacity"), "1")
            self.env.insert(WECHAT, 2, "对方回应")
            self.env.scan()
            line("对方回应").wait_for()
            self.assertFalse(has("对方回应"))
            self.assertTrue(has("第三句"))
            self.assertEqual(self.errors, [])
            browser.close()

    def test_reply_keeps_chat_visible_and_shortcut_submits_once(self):
        path = self.env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with fixture.console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username)")
            db.execute("INSERT INTO SessionTable VALUES(?)", (WECHAT,))
        bridge = self.env.model.bridge
        bridge.probe = mock.Mock(return_value=(None, ["send"]))
        bridge.submit = mock.Mock(return_value={"submitted": True})
        with sync_playwright() as driver:
            browser, page = self.open(driver, 1440, 860)
            page.click('.person[data-id="%s"]' % WECHAT)
            page.click(".toolbar [data-do=compose]")
            dialog, chat = page.locator("#modal").bounding_box(), page.locator("#chat").bounding_box()
            self.assertGreaterEqual(dialog["x"], chat["x"])
            self.assertLessEqual(dialog["x"] + dialog["width"], chat["x"] + chat["width"])
            self.assertGreater(dialog["y"] - chat["y"], 200)
            page.keyboard.press("Meta+Enter")
            page.keyboard.type("第一行")
            page.keyboard.press("Enter")
            page.keyboard.type("第二行")
            bridge.submit.assert_not_called()
            page.keyboard.press("Meta+Enter")
            page.locator("#modal").wait_for(state="hidden")
            bridge.submit.assert_called_once_with("send", WECHAT, "第一行\n第二行")
            for width, height in ((1024, 480), (390, 520), (320, 480)):
                page.set_viewport_size({"width": width, "height": height})
                page.evaluate("prefs(sid)")
                self.assertFalse(page.locator("#modal").evaluate("e=>e.classList.contains('replying')"))
                # Save stays in reach, and Tab never hides a field behind the fixed actions.
                for name in ("label", "keyword", "answer"):
                    page.locator("#editor [name=%s]" % name).focus()
                    self.assertTrue(page.evaluate("""() => {
                      const f = document.activeElement.getBoundingClientRect();
                      const a = document.querySelector('#editor > .actions').getBoundingClientRect();
                      const d = document.querySelector('#modal').getBoundingClientRect();
                      return a.bottom <= d.bottom + 1 && f.top < a.top && f.bottom <= a.top + 1;
                    }"""), (width, name))
                self.assertFalse(page.locator("#modal,#editor").evaluate_all(
                    "els=>els.some(e=>e.scrollWidth>e.clientWidth+1)"), width)
                page.keyboard.press("Escape")
            self.assertEqual(self.errors, [])
            browser.close()


if __name__ == "__main__":
    unittest.main()
