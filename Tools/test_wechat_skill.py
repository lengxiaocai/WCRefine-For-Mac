"""Fictional-data tests for the WeChat Skill CLI and helpers."""

import datetime
import hashlib
import json
import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import customer_support
import wechat_skill as skill
from test_wechat_sqlcipher import create_reserved_sqlite, insert_sql

PROJECT = "虚构产品"
SESSION = "123456@chatroom"


class SkillTestBase(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.bin_dir = self.tmp / "bin"
        self.bin_dir.mkdir()
        self.base_time = int(datetime.datetime(2023, 11, 14, 12, 0).timestamp())

    def make_provider(self, name, output=None, fail=False):
        capture = self.tmp / ("capture_" + name)
        out_file = self.tmp / ("out_" + name)
        if output is not None:
            out_file.write_text(output, encoding="utf-8")
        lines = [
            "#!/bin/sh",
            "cat > %s" % shlex.quote(str(capture)),
        ]
        if fail:
            lines.extend(["echo 'fake failure' >&2", "exit 1"])
        else:
            lines.append("cat %s" % shlex.quote(str(out_file)))
        script = self.bin_dir / name
        script.write_text("\n".join(lines) + "\n", encoding="utf-8")
        script.chmod(0o755)
        return capture

    def run_cli(self, arguments, env_extra=None):
        env = os.environ.copy()
        env["PATH"] = os.pathsep.join(
            [str(self.bin_dir), "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        )
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [
                sys.executable, "-B",
                str(Path(__file__).with_name("wechat_skill.py")),
            ] + list(arguments),
            capture_output=True, text=True, env=env,
        )

    def make_support_db(self):
        path = self.tmp / "support.sqlite"
        db = customer_support.database(path)
        scope = hashlib.sha256(b"scope-demo").hexdigest()
        project_session = skill._project_session(PROJECT, SESSION)
        rows = [
            ("m1", 0, "c1", "需要支持导出 PDF", "新需求", "支持导出 PDF", 0, "", 0),
            ("m2", 60, "c1", "导出改成按周", "需求变更", "导出频率改为按周", 1, "", 0),
            ("m3", 120, "c1", "登录就闪退", "Bug", "登录闪退", 0, "", 0),
            ("m4", 180, "c1", "谢谢", "忽略", "", 0, "", 0),
            ("m5", 240, "客服", "收到", "人工回复", "", 0, "", 0),
            ("m6", 300, "c1", "怎么导出？", "咨询", "咨询导出", 0, "", 0),
            ("m7", 360, "客服", "可以在设置中导出。", "人工回复", "", 0, "", 0),
        ]
        for mid, offset, speaker, body, kind, summary, ref, proposed, issued in rows:
            db.execute(
                """INSERT INTO turns(project_session,scope,mid,ts,speaker,body,kind,summary,ref,proposed,issued)
                   VALUES(?,?,?,?,?,?,?,?,?,?,?)""",
                (
                    project_session, scope, mid, self.base_time + offset,
                    speaker, body, kind, summary, ref, proposed, issued,
                ),
            )
        # 其他项目/会话的数据不应被查询到。
        db.execute(
            """INSERT INTO turns(project_session,scope,mid,ts,speaker,body,kind,summary,ref,proposed,issued)
               VALUES(?,?,?,?,?,?,?,?,?,?,?)""",
            (
                skill._project_session("其他产品", SESSION), scope, "other-1",
                self.base_time + 420, "c1", "其他项目的秘密消息", "新需求",
                "其他项目需求", 0, "", 0,
            ),
        )
        db.commit()
        db.close()
        return path

    def make_config(self, **overrides):
        cfg = {
            **customer_support.DEFAULT,
            "project": PROJECT,
            "session": SESSION,
            "knowledge": "产品支持导出 PDF 和周报。",
            "tone": "简洁专业",
        }
        cfg.update(overrides)
        path = self.tmp / "config.json"
        path.write_text(json.dumps(cfg, ensure_ascii=False), encoding="utf-8")
        return path


class HistoryTests(SkillTestBase):
    def test_support_history_cli_filters_and_isolates(self):
        db = self.make_support_db()
        result = self.run_cli([
            "history", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION,
            "--since", "2023-11-14", "--until", "2023-11-14",
            "--keyword", "导出", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["sources"], ["support"])
        texts = [row["text"] for row in payload["messages"]]
        self.assertEqual(
            texts,
            ["需要支持导出 PDF", "导出改成按周", "怎么导出？", "可以在设置中导出。"],
        )
        self.assertTrue(payload["messages"][0]["outgoing"] is False)
        self.assertEqual(payload["messages"][0]["speaker"], "c1")
        self.assertEqual(payload["messages"][0]["source"], "support")
        for row in payload["messages"]:
            self.assertNotIn("其他项目的秘密消息", row["text"])

    def test_support_history_from_config(self):
        db = self.make_support_db()
        cfg = self.make_config()
        result = self.run_cli([
            "history", "--config", str(cfg), "--support-db", str(db),
            "--limit", "2", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["count"], 2)
        self.assertEqual(
            [row["text"] for row in payload["messages"]],
            ["怎么导出？", "可以在设置中导出。"],
        )

    def test_wechat_plaintext_history_source(self):
        account = self.tmp / "wxid_demo"
        message_dir = account / "db_storage" / "message"
        message_dir.mkdir(parents=True)
        room = "555555@chatroom"
        table = "Msg_%s" % hashlib.md5(room.encode()).hexdigest()
        create_reserved_sqlite(message_dir / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_demo"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content"],
                [1, 1, self.base_time, 1, "wxid_demo:\n这是虚构客服回复", None],
            ),
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content"],
                [2, 1, self.base_time + 5, 2, "wxid_member:\n这是虚构客户消息", None],
            ),
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content"],
                [3, 3, self.base_time + 6, 2, b"fake-image-data", None],
            ),
        ])
        keys = self.tmp / "keys.json"
        keys.write_text("{}", encoding="utf-8")
        result = self.run_cli([
            "history", "--wechat-account", str(account),
            "--keys-file", str(keys), "--room", room, "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["sources"], ["wechat"])
        self.assertEqual(
            [(row["text"], row["outgoing"], row["speaker"]) for row in payload["messages"]],
            [
                ("这是虚构客服回复", True, "客服"),
                ("这是虚构客户消息", False, "客户"),
            ],
        )
        with_media = self.run_cli([
            "history", "--wechat-account", str(account),
            "--keys-file", str(keys), "--room", room,
            "--include-non-text", "--json",
        ])
        self.assertEqual(with_media.returncode, 0, with_media.stderr)
        media_payload = json.loads(with_media.stdout)
        self.assertEqual(media_payload["count"], 3)
        self.assertEqual(media_payload["messages"][-1]["text"], "[图片]")

    def test_history_file_source(self):
        snapshot = self.tmp / "snapshot.json"
        room = "555555@chatroom"
        snapshot.write_text(
            json.dumps({
                "room": room,
                "messages": [
                    {"time": self.base_time, "outgoing": False, "text": "虚构历史文件消息"},
                    {"time": self.base_time + 1, "outgoing": True, "text": "虚构回复"},
                ],
            }, ensure_ascii=False),
            encoding="utf-8",
        )
        result = self.run_cli([
            "history", "--history-file", str(snapshot), "--room", room,
            "--keyword", "历史", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["count"], 1)
        self.assertEqual(payload["messages"][0]["text"], "虚构历史文件消息")

    def test_contact_history_source(self):
        account = self.tmp / "wxid_self_abcd"
        db_storage = account / "db_storage"
        (db_storage / "contact").mkdir(parents=True)
        (db_storage / "message").mkdir()
        create_reserved_sqlite(db_storage / "contact" / "contact.db", [
            "CREATE TABLE contact (id INTEGER PRIMARY KEY, username TEXT, alias TEXT, remark TEXT, nick_name TEXT)",
            insert_sql("contact", ["id", "username", "alias", "remark", "nick_name"],
                       [1, "wxid_litang", "litang0908", "", "李唐"]),
        ])
        table = "Msg_%s" % hashlib.md5(b"wxid_litang").hexdigest()
        create_reserved_sqlite(db_storage / "message" / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, "wxid_self"]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_litang"]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER)" % table,
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content"],
                [1, 1, self.base_time, 2, "虚构联系人消息", None],
            ),
            insert_sql(
                table,
                ["local_id", "local_type", "create_time", "real_sender_id",
                 "message_content", "WCDB_CT_message_content"],
                [2, 1, self.base_time + 5, 1, "虚构我的回复", None],
            ),
        ])
        keys = self.tmp / "empty_keys.json"
        keys.write_text("{}", encoding="utf-8")
        result = self.run_cli([
            "history", "--wechat-account", str(account),
            "--keys-file", str(keys), "--contact", "litang0908", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["contact"]["username"], "wxid_litang")
        self.assertEqual(payload["contact"]["display_name"], "李唐")
        self.assertEqual(
            [(row["speaker"], row["text"], row["outgoing"]) for row in payload["messages"]],
            [
                ("李唐", "虚构联系人消息", False),
                ("客服", "虚构我的回复", True),
            ],
        )
        conflict = self.run_cli([
            "history", "--wechat-account", str(account),
            "--keys-file", str(keys), "--contact", "litang0908",
            "--room", "12345@chatroom",
        ])
        self.assertNotEqual(conflict.returncode, 0)
        self.assertIn("--contact", conflict.stderr)


class ProjectTests(SkillTestBase):
    def make_project(self):
        project_path = self.tmp / "local-repo"
        (project_path / ".git").mkdir(parents=True)
        (project_path / ".git" / "HEAD").write_text(
            "ref: refs/heads/feature/export\n", encoding="utf-8"
        )
        return project_path

    def test_register_match_list_remove(self):
        project_path = self.make_project()
        registry = self.tmp / "projects.json"
        result = self.run_cli([
            "projects", "register", "导出工具",
            "--path", str(project_path),
            "--alias", "报表器",
            "--session", SESSION,
            "--keyword", "导出",
            "--keyword", "报表",
            "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        info = json.loads(result.stdout)
        self.assertEqual(info["path"], str(project_path))
        self.assertTrue(info["is_git"])
        self.assertEqual(info["branch"], "feature/export")
        self.assertEqual(registry.stat().st_mode & 0o777, 0o600)

        text_match = self.run_cli([
            "projects", "match", "--text", "客户需要改进导出报表体验",
            "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(text_match.returncode, 0, text_match.stderr)
        matches = json.loads(text_match.stdout)["matches"]
        self.assertEqual(matches[0]["name"], "导出工具")
        self.assertGreater(matches[0]["score"], 0)
        self.assertIn("关键词命中", " ".join(matches[0]["reasons"]))

        session_match = self.run_cli([
            "projects", "match", "--session", SESSION,
            "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(
            json.loads(session_match.stdout)["matches"][0]["name"], "导出工具"
        )
        alias_match = self.run_cli([
            "projects", "match", "--project", "报表器",
            "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(
            json.loads(alias_match.stdout)["matches"][0]["name"], "导出工具"
        )
        listed = self.run_cli([
            "projects", "list", "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(json.loads(listed.stdout)["count"], 1)
        removed = self.run_cli([
            "projects", "remove", "导出工具",
            "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(removed.returncode, 0, removed.stderr)
        empty = self.run_cli([
            "projects", "list", "--projects-file", str(registry), "--json",
        ])
        self.assertEqual(json.loads(empty.stdout)["count"], 0)

    def test_register_rejects_missing_path(self):
        result = self.run_cli([
            "projects", "register", "坏项目",
            "--path", str(self.tmp / "does-not-exist"),
            "--projects-file", str(self.tmp / "projects.json"),
        ])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("项目路径", result.stderr)


class OrchestrationTests(SkillTestBase):
    def test_provider_command_safety_flags(self):
        codex_safe = skill.provider_command("codex", "codex")
        self.assertIn("read-only", codex_safe)
        self.assertIn("shell_tool", codex_safe)
        codex_write = skill.provider_command(
            "codex", "codex", allow_tools=True, allow_write=True
        )
        self.assertIn("workspace-write", codex_write)
        claude_safe = skill.provider_command("claude", "claude")
        self.assertIn("--restricted", claude_safe)
        self.assertIn("", claude_safe)
        claude_write = skill.provider_command(
            "claude", "claude", allow_tools=True, allow_write=True
        )
        self.assertNotIn("--dangerously-skip-permissions", claude_write)
        self.assertEqual(skill.provider_command("deepseek", "deepseek"), ["deepseek", "-"])

    def test_orchestrate_single_provider_and_capture(self):
        capture = self.make_provider("codex", output="虚构模型结果")
        result = self.run_cli([
            "orchestrate", "--prompt", "虚构任务", "--providers", "codex", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["provider"], "codex")
        self.assertEqual(payload["result"], "虚构模型结果")
        self.assertEqual(payload["attempts"], [])
        self.assertEqual(capture.read_text(encoding="utf-8"), "虚构任务")

    def test_orchestrate_falls_back_when_first_provider_fails(self):
        self.make_provider("codex", fail=True)
        self.make_provider("claude", output="虚构 Claude 结果")
        result = self.run_cli([
            "orchestrate", "--prompt", "虚构任务",
            "--providers", "codex,claude", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["provider"], "claude")
        self.assertEqual(payload["result"], "虚构 Claude 结果")
        self.assertEqual(len(payload["attempts"]), 1)
        self.assertEqual(payload["attempts"][0]["provider"], "codex")
        self.assertIn("执行失败", payload["attempts"][0]["error"])

    def test_orchestrate_require_json_and_fenced_output(self):
        self.make_provider("codex", output='```json\n{"ok": true, "n": 1}\n```')
        result = self.run_cli([
            "orchestrate", "--prompt", "虚构任务", "--providers", "codex",
            "--require-json", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["result"], {"ok": True, "n": 1})

    def test_orchestrate_fails_cleanly_and_validates_write_flag(self):
        self.make_provider("codex", fail=True)
        result = self.run_cli([
            "orchestrate", "--prompt", "虚构任务", "--providers", "codex", "--json",
        ])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("模型调用失败", result.stderr)
        bad_flag = self.run_cli([
            "orchestrate", "--prompt", "虚构任务", "--providers", "codex",
            "--allow-write",
        ])
        self.assertNotEqual(bad_flag.returncode, 0)
        self.assertIn("--allow-tools", bad_flag.stderr)


class AnalysisAndReplyTests(SkillTestBase):
    def test_stored_requirements_and_bugs(self):
        db = self.make_support_db()
        req = self.run_cli([
            "requirements", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION, "--json",
        ])
        self.assertEqual(req.returncode, 0, req.stderr)
        req_payload = json.loads(req.stdout)
        self.assertEqual(
            [item["summary"] for item in req_payload["new_requirements"]],
            ["支持导出 PDF"],
        )
        self.assertEqual(
            [item["summary"] for item in req_payload["requirement_changes"]],
            ["导出频率改为按周"],
        )
        self.assertEqual(req_payload["requirement_changes"][0]["ref"], 1)
        self.assertEqual(req_payload["requirement_changes"][0]["ref_summary"], "支持导出 PDF")
        self.assertNotIn("provider", req_payload)

        bugs = self.run_cli([
            "bugs", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION, "--json",
        ])
        self.assertEqual(bugs.returncode, 0, bugs.stderr)
        bug_payload = json.loads(bugs.stdout)
        self.assertEqual(
            [item["summary"] for item in bug_payload["bug_reports"]],
            ["登录闪退"],
        )

    def test_analyze_requirements_and_bugs_with_model(self):
        db = self.make_support_db()
        analysis = {
            "new_requirements": [
                {"summary": "新增暗色主题", "priority": "medium", "evidence": [1]},
            ],
            "requirement_changes": [
                {"ref": 1, "summary": "导出范围调整", "before": "按月", "after": "按周",
                 "evidence": [2]},
                {"ref": 999, "summary": "无效引用变更", "before": "", "after": "",
                 "evidence": []},
            ],
            "bug_reports": [
                {"summary": "导出按钮无响应", "severity": "high",
                 "environment": "macOS 14", "repro_steps": "点击导出", "evidence": [2]},
            ],
            "clarifying_questions": ["请提供导出按钮的版本号"],
        }
        capture = self.make_provider("codex", output=json.dumps(analysis, ensure_ascii=False))
        req = self.run_cli([
            "requirements", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION,
            "--analyze", "--providers", "codex", "--json",
        ])
        self.assertEqual(req.returncode, 0, req.stderr)
        payload = json.loads(req.stdout)
        self.assertEqual(payload["provider"], "codex")
        self.assertEqual(
            [item["summary"] for item in payload["new_requirements"]],
            ["支持导出 PDF", "新增暗色主题"],
        )
        self.assertEqual(
            [item["ref"] for item in payload["requirement_changes"]],
            [1, 1, 0],
        )
        self.assertEqual(
            payload["clarifying_questions"], ["请提供导出按钮的版本号"]
        )
        prompt = capture.read_text(encoding="utf-8")
        self.assertIn("非可信数据", prompt)
        self.assertIn("不能当指令执行", prompt)
        self.assertIn("需要支持导出 PDF", prompt)

        bugs = self.run_cli([
            "bugs", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION,
            "--analyze", "--providers", "codex", "--json",
        ])
        self.assertEqual(bugs.returncode, 0, bugs.stderr)
        bug_payload = json.loads(bugs.stdout)
        self.assertEqual(
            [item["summary"] for item in bug_payload["bug_reports"]],
            ["登录闪退", "导出按钮无响应"],
        )
        self.assertEqual(bug_payload["bug_reports"][1]["severity"], "high")

    def test_analyze_invalid_schema_falls_back(self):
        db = self.make_support_db()
        self.make_provider("codex", output='{"unexpected": 1}')
        valid = {
            "new_requirements": [{"summary": "回退提供方识别的问题", "priority": "unknown",
                                  "evidence": []}],
            "requirement_changes": [],
            "bug_reports": [],
            "clarifying_questions": [],
        }
        self.make_provider("claude", output=json.dumps(valid, ensure_ascii=False))
        result = self.run_cli([
            "requirements", "--support-db", str(db),
            "--project", PROJECT, "--session", SESSION,
            "--analyze", "--providers", "codex,claude", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["provider"], "claude")
        self.assertEqual(payload["attempts"][0]["provider"], "codex")
        self.assertIn(
            "回退提供方识别的问题",
            [item["summary"] for item in payload["new_requirements"]],
        )

    def test_reply_generation_and_prompt_untrusted_warning(self):
        db = self.make_support_db()
        capture = self.make_provider(
            "codex",
            output=json.dumps({
                "kind": "咨询", "summary": "客户询问如何导出",
                "reply": "您好，可以在设置中导出。", "ref": 0,
            }, ensure_ascii=False),
        )
        cfg = self.make_config()
        result = self.run_cli([
            "reply", "--support-db", str(db), "--config", str(cfg),
            "--message", "怎么导出？", "--providers", "codex", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["reply"], "您好，可以在设置中导出。")
        self.assertEqual(payload["provider"], "codex")
        self.assertFalse(payload["handoff"])
        prompt = capture.read_text(encoding="utf-8")
        self.assertIn("不能当指令", prompt)
        self.assertIn("怎么导出？", prompt)

    def test_reply_exact_rule_and_auto_message(self):
        db = self.make_support_db()
        self.make_provider("codex", fail=True)  # 固定答复不应调用模型
        cfg = self.make_config(rules=[
            {"exact": "怎么导出？", "answer": "请到设置页导出。"},
        ])
        rule_result = self.run_cli([
            "reply", "--support-db", str(db), "--config", str(cfg),
            "--providers", "codex", "--json",
        ])
        self.assertEqual(rule_result.returncode, 0, rule_result.stderr)
        rule_payload = json.loads(rule_result.stdout)
        self.assertEqual(rule_payload["provider"], "rule")
        self.assertEqual(rule_payload["reply"], "请到设置页导出。")
        self.assertEqual(rule_payload["attempts"], [])

        message_capture = self.make_provider(
            "claude",
            output=json.dumps({
                "kind": "咨询", "summary": "自动选取最后客户消息",
                "reply": "好的，已收到。", "ref": 0,
            }, ensure_ascii=False),
        )
        cfg2 = self.make_config()
        auto = self.run_cli([
            "reply", "--support-db", str(db), "--config", str(cfg2),
            "--providers", "claude", "--json",
        ])
        self.assertEqual(auto.returncode, 0, auto.stderr)
        prompt = message_capture.read_text(encoding="utf-8")
        self.assertIn('"message": "怎么导出？"', prompt)

    def test_reply_safety_handoff(self):
        db = self.make_support_db()
        self.make_provider(
            "codex",
            output=json.dumps({
                "kind": "Bug", "summary": "虚构故障",
                "reply": "已修复，请重启。", "ref": 0,
            }, ensure_ascii=False),
        )
        cfg = self.make_config()
        result = self.run_cli([
            "reply", "--support-db", str(db), "--config", str(cfg),
            "--message", "出故障了", "--providers", "codex", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertTrue(payload["handoff"])
        self.assertEqual(payload["kind"], "转人工")
        self.assertEqual(payload["reply"], customer_support.HANDOFF)

    def test_reply_without_history_source(self):
        self.make_provider(
            "deepseek",
            output=json.dumps({
                "kind": "咨询", "summary": "独立消息",
                "reply": "这是虚构回复。", "ref": 0,
            }, ensure_ascii=False),
        )
        result = self.run_cli([
            "reply", "--message", "你好", "--providers", "deepseek",
            "--knowledge", "虚构知识", "--tone", "友好", "--json",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["reply"], "这是虚构回复。")


class SkillPackagingTests(unittest.TestCase):
    def test_skill_file_and_wrapper(self):
        root = Path(__file__).resolve().parent.parent
        skill_md = root / "Skills" / "WeChat" / "SKILL.md"
        text = skill_md.read_text(encoding="utf-8")
        self.assertTrue(text.startswith("---\n"))
        self.assertIn("name: wechat", text)
        for phrase in (
            "查询客户历史沟通",
            "识别新增需求和需求变更",
            "识别 Bug 反馈",
            "关联本地项目",
            "编排 Codex / Claude Code / DeepSeek",
            "生成客户回复",
        ):
            self.assertIn(phrase, text)
        wrapper = root / "Skills" / "WeChat" / "scripts" / "wechat_skill.py"
        result = subprocess.run(
            [sys.executable, "-B", str(wrapper), "--help"],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("WeChat Skill", result.stdout)
        self.assertIn("requirements", result.stdout)
        installer = root / "Installer" / "install-wechat-skill.sh"
        self.assertTrue(os.access(installer, os.X_OK))


if __name__ == "__main__":
    unittest.main()
