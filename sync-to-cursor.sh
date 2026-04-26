#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# 作用
# - 将本仓库内的 settings/keybindings/tasks 同步到 Cursor 用户配置目录
# - 将本仓库内的 .code-profile 文件复制到一个“统一存放目录”，方便你在 UI 里手动导入
# - 读取 extensions.txt 后台一键安装扩展（不阻塞上面两步）
#
# 使用方式
#   ./sync-to-cursor.sh
#
# 可选环境变量
# - CURSOR_USER_DIR: 手动指定 Cursor 的 User 目录（默认自动探测）
# ============================================================

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ----------------------------
# 仓库内（源）文件路径
# ----------------------------
SRC_SETTINGS="$REPO_DIR/settings.json"
SRC_KEYBINDINGS="$REPO_DIR/keybindings.json"
SRC_TASKS="$REPO_DIR/tasks.json"
SRC_EXTENSIONS="$REPO_DIR/extensions.txt"

# ----------------------------
# 1) 探测 Cursor 用户配置目录
# ----------------------------
detect_cursor_user_dir() {
  if [[ -n "${CURSOR_USER_DIR:-}" ]]; then
    echo "$CURSOR_USER_DIR"
    return 0
  fi

  case "$(uname -s 2>/dev/null || echo unknown)" in
    Darwin)
      echo "$HOME/Library/Application Support/Cursor/User"
      ;;
    MINGW*|MSYS*|CYGWIN*)
      # Windows：优先使用漫游目录 %APPDATA%\Cursor\User
      if [[ -n "${APPDATA:-}" ]]; then
        local p="$APPDATA\\Cursor\\User"
        if command -v cygpath >/dev/null 2>&1; then
          cygpath -u "$p"
        else
          # 兜底：把反斜杠替换成斜杠
          echo "${p//\\//}"
        fi
      else
        echo "错误：APPDATA 未设置，无法定位 Windows 的 Cursor User 目录。" >&2
        exit 1
      fi
      ;;
    *)
      echo "错误：不支持的系统，无法自动定位 Cursor User 目录。" >&2
      exit 1
      ;;
  esac
}

CURSOR_USER_DIR="$(detect_cursor_user_dir)"
if [[ -z "$CURSOR_USER_DIR" || ! -d "$CURSOR_USER_DIR" ]]; then
  echo "错误：未找到 Cursor User 目录（期望：$CURSOR_USER_DIR）。" >&2
  echo "提示：请确保 Cursor 已安装且至少打开过一次，或手动设置 CURSOR_USER_DIR。" >&2
  exit 1
fi

# Cursor 用户目录（目标）文件路径
DEST_SETTINGS="$CURSOR_USER_DIR/settings.json"
DEST_KEYBINDINGS="$CURSOR_USER_DIR/keybindings.json"
DEST_TASKS="$CURSOR_USER_DIR/tasks.json"

# ----------------------------
# 2) 检查 cursor CLI 是否可用
# ----------------------------
if ! command -v cursor >/dev/null 2>&1; then
  echo "错误：未找到 cursor 命令行工具（cursor CLI 不在 PATH）。" >&2
  echo "提示：在 Cursor 中运行 'Shell Command: Install \"cursor\" command in PATH' 后重试。" >&2
  exit 1
fi

# ----------------------------
# 3) 备份目标文件（避免误覆盖）
# ----------------------------
timestamp="$(date +"%Y%m%d-%H%M%S")"
backup_if_exists() {
  local p="$1"
  if [[ -f "$p" ]]; then
    cp "$p" "$p.bak.$timestamp"
  fi
}

backup_if_exists "$DEST_SETTINGS"
backup_if_exists "$DEST_KEYBINDINGS"
backup_if_exists "$DEST_TASKS"

# ----------------------------
# 4) 同步 settings / keybindings / tasks
# ----------------------------
if [[ ! -f "$SRC_SETTINGS" ]]; then
  echo "错误：缺少 $SRC_SETTINGS" >&2
  exit 1
fi
if [[ ! -f "$SRC_KEYBINDINGS" ]]; then
  echo "错误：缺少 $SRC_KEYBINDINGS" >&2
  exit 1
fi
if [[ ! -f "$SRC_TASKS" ]]; then
  echo "错误：缺少 $SRC_TASKS" >&2
  exit 1
fi

# settings.json 通常是 JSONC（有注释/尾逗号），这里用文本过滤方式移除明显敏感字段，
# 再写入 Cursor 目标文件，避免把 cookie/token 同步到别的机器。
python3 - "$SRC_SETTINGS" "$DEST_SETTINGS" <<'PY'
import re
import sys
from pathlib import Path

src = Path(sys.argv[1])
dst = Path(sys.argv[2])
text = src.read_text(encoding="utf-8")

# 删除单行的掘金 cookie（保留 JSONC 的注释与格式，不做 JSON 解析）
text = re.sub(r'^\s*"juejin_xc\.cookie"\s*:\s*".*?",\s*\n', "", text, flags=re.M)

dst.write_text(text, encoding="utf-8")
PY

# keybindings.json / tasks.json 通常为标准 JSON，直接覆盖即可
cp "$SRC_KEYBINDINGS" "$DEST_KEYBINDINGS"
cp "$SRC_TASKS" "$DEST_TASKS"

echo "完成：已同步编辑器设置到 Cursor User 目录。"
echo "  - settings:    $DEST_SETTINGS"
echo "  - keybindings: $DEST_KEYBINDINGS"
echo "  - tasks:       $DEST_TASKS"

# ----------------------------
# 5) 后台安装扩展（不影响上面同步）
# ----------------------------
if [[ -f "$SRC_EXTENSIONS" ]]; then
  # 后台日志放到仓库目录，方便你排查某个扩展是否安装失败
  EXT_LOG="$REPO_DIR/install-extensions.log"

  (
    echo "[$(date)] 开始后台安装扩展..."
    while IFS= read -r ext || [[ -n "${ext:-}" ]]; do
      # 跳过空行与注释行
      [[ -z "${ext:-}" ]] && continue
      [[ "${ext}" == \#* ]] && continue

      echo "安装：$ext"
      # 安装扩展（安装失败也不中断整体流程）
      cursor --install-extension "$ext" --force >/dev/null 2>&1 || echo "失败：$ext"
    done < "$SRC_EXTENSIONS"
    echo "[$(date)] 扩展安装流程结束。"
  ) >"$EXT_LOG" 2>&1 &

  # 尽量与当前终端脱钩（不同 shell 表现不同，失败也不影响主流程）
  disown 2>/dev/null || true

  echo "已后台开始安装扩展（不阻塞）。日志：$EXT_LOG"
else
  echo "提示：未找到 $SRC_EXTENSIONS，跳过扩展安装。"
fi
