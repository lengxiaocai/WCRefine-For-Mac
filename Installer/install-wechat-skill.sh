#!/bin/bash
# 安装/更新 WeChat Skill 到本机技能目录：
# ~/.agents/skills、~/.claude/skills 与 ~/.codex/skills。
# 使用符号链接指向本仓库 Skills/WeChat，不复制、不修改仓库外的其他技能。
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$repo/Skills/WeChat"
if [ ! -f "$source_dir/SKILL.md" ]; then
    echo "错误：找不到 $source_dir/SKILL.md" >&2
    exit 1
fi

link_skill() {
    local root="$1"
    local link="$root/wechat"
    mkdir -p "$root"
    if [ -L "$link" ]; then
        target="$(readlink "$link" || true)"
        if [ "$target" = "$source_dir" ]; then
            echo "已安装：$link"
            return
        fi
        ln -sfn "$source_dir" "$link"
        echo "已更新：$link -> $source_dir"
    elif [ -e "$link" ]; then
        echo "跳过：$link 已存在且不是符号链接，请先自行处理" >&2
        return 1
    else
        ln -s "$source_dir" "$link"
        echo "已安装：$link -> $source_dir"
    fi
}

link_skill "$HOME/.agents/skills"
if [ -d "$HOME/.claude/skills" ]; then
    link_skill "$HOME/.claude/skills"
fi
link_skill "$HOME/.codex/skills"
if [[ -n "${CODEX_HOME:-}" && "$CODEX_HOME" != "$HOME/.codex" ]]; then
    link_skill "$CODEX_HOME/skills"
fi

echo "WeChat Skill 安装完成。"
echo "  Codex：新会话输入 \$wechat 或直接说明使用 WeChat Skill"
echo "  Orca / Claude Code：输入 /wechat 或直接说明使用 WeChat Skill"
