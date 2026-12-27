"""Synthetic group only; do not send, mark read or save profile edits."""

import unittest
from unittest import mock
import test_wechat_console as fixture
from test_wechat_web import CHROME, sync_playwright


@unittest.skipUnless(sync_playwright and CHROME.exists(), "requires installed Chrome")
class PortraitWebTests(unittest.TestCase):
    def setUp(self):
        env = self.env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.con.execute("INSERT INTO Name2Id VALUES('other_speaker')")
        env.insert(fixture.ROOM, 4, "我主要负责销售，麻烦发文字")
        env.insert(fixture.ROOM, 2, "我负责门店运营，请直接发文字给我")
        env.insert(fixture.ROOM, 2, "点击导出就闪退了，能否看一下进度？")
        env.scan()
        env.model.bridge.submit = mock.Mock()
        driver = sync_playwright().start()
        self.addCleanup(driver.stop)
        browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
        self.addCleanup(browser.close)
        p = self.page = browser.new_page(viewport={"width": 1280, "height": 820})
        p.set_default_timeout(5000)
        p.goto((env.root / "微信会话管理.html").as_uri())
        p.locator('#people [data-id="123@chatroom"]').click()
        p.locator("#chat header [data-do=portrait]").wait_for()

    def test_member_selection_width_and_append(self):
        p = self.page
        p.click("#chat header [data-do=portrait]")
        p.locator(".portrait-title").wait_for()
        self.assertIn("门店运营", p.inner_text(".portrait"))
        self.assertNotIn("负责销售", p.inner_text(".portrait"))
        p.select_option(".portrait-person", "other_speaker")
        p.locator(".portrait-source").filter(has_text="负责销售").first.wait_for()
        self.assertNotIn("门店运营", p.inner_text(".portrait"))
        p.reload()
        p.locator(".portrait-title").wait_for()
        self.assertEqual(p.input_value(".portrait-person"), "other_speaker")
        self.assertNotIn("门店运营", p.inner_text(".portrait"))
        self.assertNotIn("负责销售", p.evaluate("sessionStorage.getItem('openPortrait')"))
        for width in (1280, 390, 320):
            p.set_viewport_size({"width": width, "height": 720})
            self.assertFalse(
                p.locator("#mediaView,.portrait,.portrait-meter").evaluate_all(
                    "els=>els.some(el=>el.scrollWidth>el.clientWidth+1)"
                )
            )
        p.click(".portrait-append")
        p.locator("#editor textarea[name=notes]").wait_for()
        self.assertIn("销售", p.input_value("#editor textarea[name=notes]"))
        self.assertFalse(self.env.model.overview()["clients"])
        self.env.model.bridge.submit.assert_not_called()

    def test_append_preserves_client_notes_and_requires_manual_save(self):
        p = self.page
        p.click("#chat header [data-do=prefs]")
        p.keyboard.press("Escape")
        if not p.is_visible("#inspector"):
            p.click("#chat header [data-do=details]")
        p.click("#inspector [data-do=client]")
        p.fill("#editor [name=notes]", "原来的草稿")
        p.click("#editor [data-do=portrait]")
        p.click(".portrait-append")
        notes = p.input_value("#editor [name=notes]")
        self.assertTrue(notes.startswith("原来的草稿"))
        self.assertIn("门店运营", notes)
        self.assertFalse(self.env.model.overview()["clients"])
