"""Browser tests with synthetic messages and stub agents."""

from unittest import TestCase, mock, skipUnless

import test_wechat_console as fixture
from test_wechat_web import CHROME, sync_playwright


@skipUnless(sync_playwright and CHROME.exists(), "requires local Chrome")
class ReplyWebTests(TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.env.model.bridge.probe = mock.Mock(return_value=(None, ["send"]))
        self.env.model.bridge.submit = mock.Mock()
        installed = mock.patch(
            "wechat_reply_agents.installed",
            return_value={"gemini": ("Gemini CLI", "fake"), "claude": ("Claude Code", "another")},
        )
        installed.start()
        self.addCleanup(installed.stop)
        runner = mock.patch("wechat_reply_agents.run", return_value="你希望打印哪几列？")
        self.run_agent = runner.start()
        self.addCleanup(runner.stop)
        driver = sync_playwright().start()
        self.addCleanup(driver.stop)
        browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
        self.addCleanup(browser.close)
        page = self.page = browser.new_page(viewport={"width": 1280, "height": 800})
        page.set_default_timeout(5000)
        page.goto((self.env.root / "微信会话管理.html").as_uri())
        page.locator('#people [data-id="123@chatroom"]').click()

    def test_preview_replace_recover_and_no_send(self):
        p = self.page
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        local = p.input_value("#editor textarea")
        self.assertIn("打印", local)
        self.assertTrue(p.is_disabled("#draftGenerate"))
        p.click("#draftContext summary")
        self.assertIn("打印", p.inner_text("#draftLines"))
        self.run_agent.assert_not_called()
        p.select_option("#draftAgent", "claude")
        p.click("#draftGenerate")
        p.locator("#draftUndo").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        self.assertEqual(self.run_agent.call_args.args[0], "claude")
        p.click("#draftUndo")
        self.assertEqual(p.input_value("#editor textarea"), local)
        p.fill("#editor textarea", "我自己写的内容")
        p.select_option("#draftAgent", "gemini")
        p.click("#draftGenerate")
        p.locator("#draftAlternative").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "我自己写的内容")
        self.assertEqual(self.run_agent.call_args.args[0], "gemini")
        for width in [390, 320]:
            p.set_viewport_size({"width": width, "height": 720})
            self.assertFalse(
                p.locator("#editor,#replyAssist,.draftRow,#modal").evaluate_all(
                    "els=>els.some(el=>el.scrollWidth>el.clientWidth+1)"
                )
            )
        p.click("#draftUse")
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        p.reload()
        p.locator("#failure").filter(has_text="已恢复").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        self.assertEqual(self.run_agent.call_count, 2)
        self.env.model.bridge.submit.assert_not_called()

    def test_quoted_message_and_stale_preview(self):
        p = self.page
        p.locator(".line [data-do=compose]").first.click()
        p.click("#draftLocal")
        p.locator("#draftAgents").wait_for()
        self.assertIn("导出", p.input_value("#editor textarea"))
        self.assertNotIn("打印", p.text_content("#draftLines"))
        p.keyboard.press("Escape")
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        before = p.input_value("#editor textarea")
        self.env.insert(fixture.ROOM, 2, "不要公开这条新消息")
        p.select_option("#draftAgent", "gemini")
        p.click("#draftGenerate")
        p.locator("#draftStatus").filter(has_text="已变化").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), before)
        self.run_agent.assert_not_called()
        self.env.model.bridge.submit.assert_not_called()
