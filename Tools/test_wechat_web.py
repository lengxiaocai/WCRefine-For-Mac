"""Local UI regression test. Only use an installed Chrome and synthetic data."""
import unittest
from pathlib import Path

import test_wechat_console as fixture

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None

CHROME = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")


@unittest.skipUnless(sync_playwright and CHROME.is_file(), "Requires installed Playwright and Chrome")
class WorkspaceTests(unittest.TestCase):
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
