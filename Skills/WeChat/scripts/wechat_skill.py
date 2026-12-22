#!/usr/bin/env python3
"""从技能目录入口调用仓库内的 wechat_skill 实现。"""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
TOOLS_DIR = REPO_ROOT / "Tools"

if not (TOOLS_DIR / "wechat_skill.py").is_file():
    raise SystemExit("请在 WCRefine-For-Mac 仓库内使用本技能（找不到 Tools/wechat_skill.py）")

sys.path.insert(0, str(TOOLS_DIR))
import wechat_skill  # noqa: E402

raise SystemExit(wechat_skill.main())
