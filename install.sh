#!/bin/bash
# Twitter to Obsidian インストールスクリプト
set -euo pipefail

# macOS チェック
if [[ "$(uname)" != "Darwin" ]]; then
  echo "Error: This tool requires macOS (osascript, Shortcuts.app, etc.)" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# 色付き出力
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

info()  { echo -e "${GREEN}[✓]${NC} $1"; }
warn()  { echo -e "${YELLOW}[!]${NC} $1"; }
error() { echo -e "${RED}[✗]${NC} $1"; }

echo "=== Twitter to Obsidian Installer ==="
echo ""

# --- 1. 依存ツールの確認 ---
echo "Checking dependencies..."
MISSING=()

for cmd in curl jq claude; do
  if command -v "$cmd" &>/dev/null; then
    info "$cmd found: $(command -v "$cmd")"
  else
    error "$cmd not found"
    MISSING+=("$cmd")
  fi
done

if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo ""
  warn "Missing dependencies: ${MISSING[*]}"
  echo ""
  echo "Install them with:"
  for dep in "${MISSING[@]}"; do
    case "$dep" in
      curl)
        echo "  brew install curl"
        ;;
      jq)
        echo "  brew install jq"
        ;;
      claude)
        echo "  npm install -g @anthropic-ai/claude-code"
        ;;
    esac
  done
  echo ""
  read -p "Continue anyway? [y/N] " -n 1 -r
  echo ""
  if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    exit 1
  fi
fi

echo ""

# --- 2. 設定ファイルの作成 ---
CONFIG_DIR="${HOME}/.config/twitter-to-obsidian"
CONFIG_FILE="${CONFIG_DIR}/config"

if [[ -f "$CONFIG_FILE" ]]; then
  info "Config already exists: $CONFIG_FILE"
else
  mkdir -p "$CONFIG_DIR"

  # obsidian-vault/config が存在するかチェック
  if [[ -f "${HOME}/.config/obsidian-vault/config" ]]; then
    info "Found shared Obsidian config: ~/.config/obsidian-vault/config"
    # 共通 config から VAULT_PATH を読み込む設定を生成
    cat > "$CONFIG_FILE" << 'CONF'
# Twitter to Obsidian 設定ファイル

# Obsidian Vault 設定を共通 config から読み込み
if [[ -f "$HOME/.config/obsidian-vault/config" ]]; then
  source "$HOME/.config/obsidian-vault/config"
fi

CONF
    info "Config created: $CONFIG_FILE (using shared obsidian-vault config)"
  else
    echo ""
    echo "Please enter your Obsidian Vault path."

    # iCloud Vault を自動検出して提案
    ICLOUD_BASE="$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents"
    if [[ -d "$ICLOUD_BASE" ]]; then
      echo "Detected iCloud vaults:"
      ls -1 "$ICLOUD_BASE" 2>/dev/null | while read -r v; do
        echo "  $ICLOUD_BASE/$v"
      done
      echo ""
    fi

    read -p "VAULT_PATH: " VAULT_INPUT
    if [[ -n "$VAULT_INPUT" ]]; then
      VAULT_INPUT="${VAULT_INPUT/#\~/$HOME}"
      cat > "$CONFIG_FILE" << CONF
# Twitter to Obsidian 設定ファイル

VAULT_PATH="${VAULT_INPUT}"

CONF
      info "VAULT_PATH set to: $VAULT_INPUT"
    else
      cp "$SCRIPT_DIR/config.example" "$CONFIG_FILE"
      warn "VAULT_PATH not set. Edit $CONFIG_FILE manually."
    fi
  fi

  # SOURCE_FOLDER を対話的に設定
  echo ""
  echo "Where should tweet notes be saved? (relative to Vault root)"
  read -p "SOURCE_FOLDER [Capture/fromTwitter]: " SOURCE_INPUT
  SOURCE_FOLDER="${SOURCE_INPUT:-Capture/fromTwitter}"
  echo "SOURCE_FOLDER=\"${SOURCE_FOLDER}\"" >> "$CONFIG_FILE"

  # その他のデフォルト設定を追記
  cat >> "$CONFIG_FILE" << 'CONF'

# テンプレートファイル（空ならリポジトリ内のデフォルトを使用）
TEMPLATE_FILE=""

# 非対話シェル用の追加 PATH（Homebrew 等）
EXTRA_PATH="/opt/homebrew/bin"
CONF

  info "SOURCE_FOLDER set to: $SOURCE_FOLDER"
fi

echo ""

# --- 3. 保存先ディレクトリ作成 ---
# config を一時的に source して VAULT_PATH, SOURCE_FOLDER を取得
(
  source "$CONFIG_FILE" 2>/dev/null || true
  if [[ -n "${VAULT_PATH:-}" && -d "${VAULT_PATH:-}" ]]; then
    DEST="${VAULT_PATH}/${SOURCE_FOLDER:-Capture/fromTwitter}"
    if [[ ! -d "$DEST" ]]; then
      mkdir -p "$DEST"
      echo -e "${GREEN}[✓]${NC} Created destination: $DEST"
    else
      echo -e "${GREEN}[✓]${NC} Destination exists: $DEST"
    fi
  fi
)

echo ""

# --- 4. scripts/ を ~/.claude/scripts/ にコピー ---
CLAUDE_SCRIPTS_DIR="${HOME}/.claude/scripts"
mkdir -p "$CLAUDE_SCRIPTS_DIR"

cp "$SCRIPT_DIR/scripts/twitter-to-obsidian.sh" "$CLAUDE_SCRIPTS_DIR/"
chmod +x "$CLAUDE_SCRIPTS_DIR/twitter-to-obsidian.sh"
info "Script installed: $CLAUDE_SCRIPTS_DIR/twitter-to-obsidian.sh"

cp "$SCRIPT_DIR/scripts/twitter-to-obsidian-trigger.sh" "$CLAUDE_SCRIPTS_DIR/"
chmod +x "$CLAUDE_SCRIPTS_DIR/twitter-to-obsidian-trigger.sh"
info "Trigger script installed: $CLAUDE_SCRIPTS_DIR/twitter-to-obsidian-trigger.sh"

# PopClip拡張をコピー
POPCLIP_SRC="$SCRIPT_DIR/scripts/twitter-to-obsidian.popcliptxt"
POPCLIP_DST="$CLAUDE_SCRIPTS_DIR/twitter-to-obsidian.popcliptxt"
cp "$POPCLIP_SRC" "$POPCLIP_DST"
info "PopClip extension installed: $POPCLIP_DST"

echo ""

# --- 5. commands/ を ~/.claude/commands/ にコピー ---
CLAUDE_COMMANDS_DIR="${HOME}/.claude/commands"
mkdir -p "$CLAUDE_COMMANDS_DIR"

cp "$SCRIPT_DIR/commands/twitter.md" "$CLAUDE_COMMANDS_DIR/"
info "Slash command installed: $CLAUDE_COMMANDS_DIR/twitter.md"

echo ""

# --- 6. templates/ をコピー ---
# skills ディレクトリが存在すればそこにも配置
SKILLS_REF_DIR="${HOME}/.claude/skills/obsidian-note-management/references"
if [[ -d "$SKILLS_REF_DIR" ]]; then
  cp "$SCRIPT_DIR/templates/twitter-summary-template.md" "$SKILLS_REF_DIR/"
  info "Template installed: $SKILLS_REF_DIR/twitter-summary-template.md"
else
  info "Template available at: $SCRIPT_DIR/templates/twitter-summary-template.md"
fi

# ログディレクトリ作成
LOG_DIR="${HOME}/Library/Logs/twitter-to-obsidian"
mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR"
info "Log directory: $LOG_DIR"

echo ""

# --- 7. セットアップ完了 + キーボードショートカット案内 ---
echo "=== Setup Complete ==="
echo ""
echo "=== キーボードショートカットの設定（推奨） ==="
echo ""
echo "ブラウザでツイートを開いた状態でホットキー1つで実行できます。"
echo ""
echo "A. macOS ショートカット.app（推奨）:"
echo "   1. ショートカット.app を開く"
echo "   2. 新規ショートカットを作成"
echo "   3. 「シェルスクリプトを実行」アクションを追加"
echo "   4. スクリプト: $CLAUDE_SCRIPTS_DIR/twitter-to-obsidian-trigger.sh"
echo "   5. 詳細 (i) > キーボードショートカットを追加 > 任意のキー設定"
echo ""
echo "B. Automator Quick Action:"
echo "   1. Automator.app で「クイックアクション」を新規作成"
echo "   2. 「入力なし」「すべてのアプリケーション」に設定"
echo "   3. 「シェルスクリプトを実行」を追加"
echo "   4. スクリプト: $CLAUDE_SCRIPTS_DIR/twitter-to-obsidian-trigger.sh"
echo "   5. 保存後、System Settings > Keyboard > Keyboard Shortcuts > Services でショートカット割り当て"
echo ""
echo "=== その他の起動方法 ==="
echo ""
echo "PopClip extension:"
echo "  open \"$POPCLIP_DST\""
echo ""
echo "Slash Command in Claude Code:"
echo "  /twitter <Tweet URL>"
echo ""
echo "Command line:"
echo "  ~/.claude/scripts/twitter-to-obsidian.sh <Tweet URL>"
echo ""
