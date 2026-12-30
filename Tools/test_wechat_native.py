"""The console must never use UI automation to control WeChat."""
from pathlib import Path
import unittest
import wechat_native as native


class NativeTests(unittest.TestCase):
    def test_unavailable_operations_explain_the_limit(self):
        self.assertIn("未删除", native.UNAVAILABLE["deletechat"])
        self.assertIn("未更改", native.UNAVAILABLE["read"])

    def test_no_ui_automation_fallback(self):
        for name in ("wechat_native.py", "wechat_console.py"):
            source = Path(__file__).with_name(name).read_text()
            for marker in ("--element-index", "osascript", "CGEventPost", "AXUIElementPerformAction",
                           "--mouse-button", "press-key", "restore-window"):
                self.assertNotIn(marker, source)


class BridgeTests(unittest.TestCase):
    def test_timeout_after_submission_is_never_retried(self):
        from unittest import mock
        bridge = native.Bridge(Path("/export/db_storage"), "wxid_self")
        self.assertIsNone(bridge.directory)
        with mock.patch.object(bridge, "probe", return_value=((1234, b"x"*32), ["send"])), \
             mock.patch.object(native, "exchange", side_effect=native.UnknownResult) as call:
            self.assertTrue(bridge.submit("send", "wxid_peer", "好的")["unknown"])
            self.assertIn("error", bridge.submit("send", "wxid_self", "好的"))
            self.assertEqual(call.call_count, 1)

    def test_legacy_refusal_is_action_specific_and_never_retried(self):
        from unittest import mock
        bridge = native.Bridge(Path("/export/db_storage"), "wxid_self")
        with mock.patch.object(bridge, "probe", return_value=((1, b"x"*32), list(native.ACTIONS))), \
             mock.patch.object(native, "exchange", return_value=0) as call:
            self.assertTrue(bridge.submit("send", "wxid_peer", "回复")["unknown"])
            self.assertIn("会话簿已读", bridge.submit("read", "wxid_peer")["error"])
            self.assertIn("保留", bridge.submit("deletechat", "wxid_peer")["error"])
            self.assertEqual(call.call_count, 3)

    def test_offline_native_protocol(self):
        import os
        import subprocess
        import tempfile
        from unittest import mock
        fixture = Path(__file__).resolve().parents[1] / "build/test_console_native"
        if not fixture.is_file():
            self.skipTest("Build the offline Tools/test_console_native.mm fixture first")
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(native, "CONTAINER", Path(tmp).resolve()):
            root = native.CONTAINER / "Documents/xwechat_files/wxid_self_abcd/db_storage"
            path = root / "session/session.db"
            path.parent.mkdir(parents=True)
            path.touch()
            bridge = native.Bridge(root, "wxid_self")
            with subprocess.Popen([fixture, path, bridge.directory], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE) as child:
                try:
                    self.assertEqual(child.stdout.readline(), b"ready\n")
                    endpoint, actions = bridge.probe()
                    self.assertEqual(actions, ["read", "send", "deletechat", "loadimage", "forwardmedia"])
                    check = dict(action="relaycheck", account="wxid_self", session="inbox@weclaw", text="WCR-"+"f"*32)
                    self.assertEqual(native.exchange(endpoint, check), 2)
                    for change in (dict(text="WCR-test"), dict(session="wxid_peer"), dict(action="send")):
                        self.assertEqual(native.exchange(endpoint, dict(check, **change)), 0)
                    media = dict(source="inbox@weclaw", server_id=7199254740993123457)
                    for kind in (3, 43):
                        self.assertTrue(bridge.submit("forwardmedia", "wxid_peer", kind=kind, **media)["submitted"])
                    self.assertTrue(bridge.submit("forwardmedia", "wxid_peer", kind=49, **media)["unknown"])
                    command = dict(action="forwardmedia", account="wxid_self", session="wxid_peer",
                                   source="inbox@weclaw", serverID=media["server_id"], kind=3)
                    for change in (dict(kind=1), dict(kind=3.0), dict(kind=3+2**32), dict(serverID=True),
                                   dict(source="wxid_peer"), dict(session="filehelper"), dict(account="other")):
                        self.assertEqual(native.exchange(endpoint, dict(command, **change)), 0)
                    for i, expected in enumerate(({"submitted": True, "original": True},
                                                  {"submitted": True, "original": False}, {"cached": True}), 1):
                        self.assertEqual(bridge.submit("loadimage", "123@chatroom",
                                                       server_id=7199254740993123456+i), expected)
                    for invalid in (0, -1, True, "1", 1.5, 2**63+1, None):
                        self.assertEqual(native.exchange(endpoint, dict(action="loadimage", account="wxid_self",
                            session="123@chatroom", serverID=invalid)), 0)
                    with self.assertRaises(ConnectionError):
                        native.exchange((endpoint[0], os.urandom(32)), {"action":"send"})
                    self.assertTrue(bridge.submit("read", "123@chatroom")["submitted"])
                    self.assertTrue(bridge.submit("send", "wxid_peer", "「小叶：消息」\n好的")["submitted"])
                    self.assertTrue(bridge.submit("send", "wxid_peer", "未确认")["unknown"])
                    self.assertIn("未就绪", bridge.submit("send", "wxid_peer", "未就绪")["error"])
                    self.assertIn("核对收件人", bridge.submit("send", "wxid_peer", "拒绝")["error"])
                    self.assertTrue(bridge.submit("deletechat", "wxid_peer")["submitted"])
                    for text in (" ", "文"*1334, "a\0b"):
                        self.assertIn("error", bridge.submit("send", "wxid_peer", text))
                    for account in ("wxid_other", "wxid_self"):
                        self.assertEqual(native.exchange(endpoint, dict(account=account, action="deletechat",
                            session="wxid_peer" if account == "wxid_other" else "filehelper")), 0)
                    descriptor = bridge.directory / (str(child.pid)+".json")
                    descriptor.chmod(0o644)
                    self.assertEqual(bridge.probe(), (None, []))
                finally:
                    child.communicate(b"q", timeout=5)
