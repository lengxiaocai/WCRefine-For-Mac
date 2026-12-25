"""Use synthetic accessibility snapshots only. No real clicks."""
import unittest
from unittest import mock

import wechat_native as native


TREE = """0 standard 微信
    1 list 消息
        2 text 小组 [4条] 消息正文
    3 list 会话
        4 text 小组二 [4条] 另一条消息 12:15
        5 text 小组 [4条]  文字  12:14 消息免打扰
        6 text 小组 2 [4条] 12:12
    7 list 搜索
        8 text 小组 [4条] 文本"""


class NativeReadTests(unittest.TestCase):
    def test_exact_title_only_in_chat_list(self):
        # Orca currently uses one tab for each level.
        tree = TREE.replace("    ", "\t")
        self.assertEqual(native.unread_row(tree, "小组", 4), "5")
        self.assertIsNone(native.unread_row(tree, "小组", 5))
        self.assertIsNone(native.unread_row(tree, "小组.*", 4))
        self.assertIsNone(native.unread_row(tree.replace("小组二","小组"), "小组", 4))

    def test_native_click_must_be_targeted_and_background(self):
        snapshot = dict(window={"id":123}, treeText=TREE.replace("    ", "\t"))
        with mock.patch.object(native, "_action", side_effect=[dict(snapshot=snapshot),
                               dict(action={"delivery":"background"})]) as action:
            self.assertEqual(native.select_unread("小组", 4), "")
            action.assert_called_with("click", "--window-id", "123", "--element-index", "5")
        with mock.patch.object(native, "_action", return_value=dict(snapshot=snapshot)) as action:
            self.assertTrue(native.select_unread("未知会话", 1))
            action.assert_called_once_with("get-app-state")

    def test_open_selected_chat_without_typing_or_sending(self):
        tree = TREE.replace("    ", "\t").replace("[4条] ", "")
        names = ["小组", "小组二", "小组 2"]
        self.assertEqual(native.session_row(tree, "小组", names), "5")
        self.assertIsNone(native.session_row(tree, "小组", names[:2]))
        with mock.patch.object(native, "_show_wechat"), mock.patch.object(native, "_action",
                side_effect=[{"snapshot":{"window":{"id":3}, "treeText":tree}},
                             {"snapshot":{"treeText":"   10 text 小组(12)"}}]) as act:
            self.assertEqual(native.open_chat("小组", names), "")
            self.assertEqual([c.args[0] for c in act.call_args_list], ["get-app-state", "click"])

    def test_menu_does_not_select_a_destructive_command(self):
        snapshot = dict(window={"id":123},treeText=TREE.replace("    ","\t"))
        with mock.patch.object(native,"_show_wechat"), mock.patch.object(native,"_action",
                side_effect=[{"snapshot":snapshot},{"action":{"delivery":"foreground"}}]) as action:
            self.assertEqual(native.open_delete_menu("小组",["小组","小组 2"]),"")
            self.assertEqual(action.call_count,2)
            action.assert_called_with("click","--window-id","123","--element-index","5",
                                      "--mouse-button","right","--restore-window","--full-tree")
        with mock.patch.object(native,"_show_wechat"), mock.patch.object(native,"_action",
                return_value={"snapshot":snapshot}) as action:
            self.assertTrue(native.open_delete_menu("不在列表",["不在列表"]))
            action.assert_called_once()
