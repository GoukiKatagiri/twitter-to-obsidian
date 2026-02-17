#!/bin/zsh
# Twitter/X → Obsidian 自動化パイプライン
# Usage: twitter-to-obsidian.sh <Tweet URL>
#
# キーボードショートカット / PopClip / Claude Code Slash Command / シェルから呼び出される。
# 1. URLからscreen_nameとtweet_idを抽出
# 2. FxTwitter APIでツイートデータ取得
# 3. スレッド解決（replying_to チェーンを辿る）
# 4. claude -p + --json-schema で構造化要約生成
# 5. {{ORIGINAL_TWEETS}} placeholder を後処理で原文calloutに差し替え
# 6. テンプレートバリデーション + 修復パス
# 7. macOS通知で完了報告

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ==================== ログ機構 ====================
LOG_DIR="${HOME}/Library/Logs/twitter-to-obsidian"
LOG_FILE="${LOG_DIR}/twitter-to-obsidian.log"

# ログディレクトリ作成 + symlink 攻撃防止
if [[ -L "$LOG_DIR" ]]; then
  echo "Error: $LOG_DIR is a symlink (possible attack)" >&2
  exit 1
fi
mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR"

# ログローテーション（1MB超で .old にリネーム）
if [[ -f "$LOG_FILE" ]] && (( $(stat -f%z "$LOG_FILE" 2>/dev/null || echo 0) > 1048576 )); then
  mv "$LOG_FILE" "${LOG_FILE}.old"
fi

log() { print -r -- "[$(date +%H:%M:%S)] $*" >> "$LOG_FILE"; }

# ==================== 通知（osascript argv 方式） ====================
notify() {
  local title="$1" msg="$2" sound="${3:-Glass}"
  title=${title//$'\r'/ } ; title=${title//$'\n'/ }
  msg=${msg//$'\r'/ }     ; msg=${msg//$'\n'/ }
  /usr/bin/osascript -e 'on run argv
    set theTitle to item 1 of argv
    set theMsg to item 2 of argv
    set theSound to item 3 of argv
    display notification theMsg with title theTitle sound name theSound
  end run' -- "$title" "$msg" "$sound" >/dev/null 2>&1 || true
}

# ==================== 設定読み込み ====================
CONFIG_FILE="${HOME}/.config/twitter-to-obsidian/config"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Error: Config file not found: $CONFIG_FILE" >&2
  echo "Run install.sh or copy config.example to $CONFIG_FILE" >&2
  notify "Twitter→Obsidian" "設定ファイルが見つかりません。install.sh を実行してください。" "Basso"
  exit 1
fi

source "$CONFIG_FILE"

# テンプレートファイル解決（config > リポジトリ相対）
if [[ -z "${TEMPLATE_FILE:-}" ]]; then
  TEMPLATE_FILE="$SCRIPT_DIR/../templates/twitter-summary-template.md"
fi

if [[ ! -f "$TEMPLATE_FILE" ]]; then
  echo "Error: Template file not found: $TEMPLATE_FILE" >&2
  exit 1
fi

# 必須設定の検証
if [[ -z "${VAULT_PATH:-}" || "$VAULT_PATH" == "/path/to/your/vault" ]]; then
  echo "Error: VAULT_PATH is not configured in $CONFIG_FILE" >&2
  notify "Twitter→Obsidian" "VAULT_PATH が未設定です。config を編集してください。" "Basso"
  exit 1
fi

if [[ ! -d "$VAULT_PATH" ]]; then
  echo "Error: VAULT_PATH does not exist: $VAULT_PATH" >&2
  notify "Twitter→Obsidian" "Vault が見つかりません: ${VAULT_PATH}" "Basso"
  exit 1
fi

SOURCE_FOLDER="${SOURCE_FOLDER:-Capture/fromTwitter}"

# SOURCE_FOLDER のパストラバーサル防止
if [[ "$SOURCE_FOLDER" == *".."* ]]; then
  echo "Error: SOURCE_FOLDER must not contain '..': $SOURCE_FOLDER" >&2
  exit 1
fi

# PopClipなど非対話シェルからの起動時にPATHが不足するため明示的に追加
if [[ -n "${EXTRA_PATH:-}" ]]; then
  export PATH="${EXTRA_PATH}:$PATH"
fi
export USER="${USER:-$(whoami)}"
if [[ -z "${HOME:-}" ]]; then
  HOME=$(dscl . -read "/Users/$USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}') || true
  [[ -z "$HOME" ]] && { echo "Error: HOME not set and cannot be resolved" >&2; exit 1; }
  export HOME
fi

# ==================== ユーティリティ ====================

# ファイル名サニタイズ（パストラバーサル防止）
sanitize_title() {
  local raw="$1" clean
  clean=$(printf '%s' "$raw" \
    | tr -d '\000' \
    | tr '\r\n' '  ' \
    | sed -E 's/[\/\\:*?"<>|]/ /g; s/[[:cntrl:]]//g; s/^[[:space:]]+|[[:space:]]+$//g; s/[[:space:]]+/ /g; s/\.\.//g')
  clean=${clean#.}
  [[ -z "$clean" || "$clean" == "." || "$clean" == ".." ]] && clean="tweet-${TWEET_ID:-unknown}"
  printf '%s' "$clean"
}

# ノートパスが Vault 内に収まることを検証
validate_note_path() {
  local note_path="$1"
  local resolved
  resolved=$(cd "$(dirname "$note_path")" 2>/dev/null && pwd -P)/$(basename "$note_path")
  [[ "$resolved" == "${VAULT_PATH}"/* ]] || { log "ERROR: path escape detected: $resolved"; exit 1; }
}

# URL → screen_name, tweet_id を抽出
parse_tweet_url() {
  local url="$1"
  # x.com, twitter.com, fxtwitter.com, vxtwitter.com に対応
  if [[ "$url" =~ '(x\.com|twitter\.com|fxtwitter\.com|vxtwitter\.com)/([^/]+)/status/([0-9]+)' ]]; then
    SCREEN_NAME="${match[2]}"
    TWEET_ID="${match[3]}"
  else
    SCREEN_NAME=""
    TWEET_ID=""
  fi
}

validate_note() {
  local f="$1"
  local -a req=("### メタデータ" "### キーワード" "### 要点" "### 考察" "### 原文")
  for h in "${req[@]}"; do
    grep -q "$h" "$f" || return 1
  done
}

create_skeleton() {
  mkdir -p "$(dirname "$NOTE_PATH")"

  # 原文構築
  local original_text=""
  if [[ -f "$TMPDIR_WORK/thread.json" ]]; then
    original_text=$(jq -r '.[] | "> \(.text)"' "$TMPDIR_WORK/thread.json" 2>/dev/null | head -200)
  elif [[ -f "$TMPDIR_WORK/tweet.json" ]]; then
    original_text=$(jq -r '"> " + .text' "$TMPDIR_WORK/tweet.json" 2>/dev/null)
  fi
  [[ -z "$original_text" ]] && original_text="> テキスト取得失敗"

  cat > "$NOTE_PATH" << SKELETON
- Source
---
${URL}

---

### メタデータ
- **投稿者**: ${DISPLAY_NAME} (@${SCREEN_NAME})
- **投稿日**: ${TWEET_DATE}
- **タイプ**: ${TWEET_TYPE}
- **言語**: ${TWEET_LANG}
- **エンゲージメント**: ♡${LIKES} ⟲${RETWEETS} 💬${REPLIES} 👁${VIEWS}
- **要約日**: ${TODAY}

---

### キーワード
\`未生成\`

---

### 要点
> [!warning] Claude による要約が失敗しました。\`/twitter ${URL}\` で再生成してください。

---

### 考察
> [!warning] 未生成

---

### 原文
> [!quote]- 全文を表示
${original_text}

SKELETON
  notify "Twitter→Obsidian" "スケルトンノートを作成しました" "Basso"
  log "Skeleton note created at $NOTE_PATH"
}

# ==================== ステージ: fetch ====================
stage_fetch() {
  log "Stage: fetch"

  local API_URL="https://api.fxtwitter.com/${SCREEN_NAME}/status/${TWEET_ID}"
  log "Fetching: $API_URL"

  if ! curl -sf --max-time 30 --retry 2 -H "Accept: application/json" "$API_URL" > "$TMPDIR_WORK/raw_response.json" 2>/dev/null; then
    notify "Twitter→Obsidian" "ツイート取得に失敗しました" "Basso"
    log "ERROR: curl failed for: $API_URL"
    exit 1
  fi

  # API レスポンスから tweet オブジェクトを抽出
  if ! jq -e '.tweet' "$TMPDIR_WORK/raw_response.json" > "$TMPDIR_WORK/tweet.json" 2>/dev/null; then
    notify "Twitter→Obsidian" "ツイートデータの解析に失敗しました" "Basso"
    log "ERROR: jq failed to extract .tweet from response"
    log "Response: $(head -c 500 "$TMPDIR_WORK/raw_response.json")"
    exit 1
  fi

  # メタデータ抽出
  DISPLAY_NAME=$(jq -r '.author.name // "Unknown"' "$TMPDIR_WORK/tweet.json")
  SCREEN_NAME=$(jq -r '.author.screen_name // "unknown"' "$TMPDIR_WORK/tweet.json")
  TWEET_TEXT=$(jq -r '.text // ""' "$TMPDIR_WORK/tweet.json")
  TWEET_LANG=$(jq -r '.lang // "unknown"' "$TMPDIR_WORK/tweet.json")
  LIKES=$(jq -r '.likes // 0' "$TMPDIR_WORK/tweet.json")
  RETWEETS=$(jq -r '.retweets // 0' "$TMPDIR_WORK/tweet.json")
  REPLIES=$(jq -r '.replies // 0' "$TMPDIR_WORK/tweet.json")
  VIEWS=$(jq -r '.views // 0' "$TMPDIR_WORK/tweet.json")
  CREATED_AT=$(jq -r '.created_at // ""' "$TMPDIR_WORK/tweet.json")

  # 日時フォーマット（created_timestamp: UNIX timestamp を使用）
  CREATED_TS=$(jq -r '.created_timestamp // ""' "$TMPDIR_WORK/tweet.json")
  if [[ -n "$CREATED_TS" && "$CREATED_TS" != "null" ]]; then
    TWEET_DATE=$(date -r "$CREATED_TS" "+%Y-%m-%d %H:%M" 2>/dev/null || echo "$CREATED_AT")
  elif [[ -n "$CREATED_AT" && "$CREATED_AT" != "null" ]]; then
    TWEET_DATE="$CREATED_AT"
  else
    TWEET_DATE="不明"
  fi

  # replying_to 情報
  REPLYING_TO_ID=$(jq -r '.replying_to_status // empty' "$TMPDIR_WORK/tweet.json" 2>/dev/null || echo "")
  REPLYING_TO=$(jq -r '.replying_to // empty' "$TMPDIR_WORK/tweet.json" 2>/dev/null || echo "")

  # 引用ツイート
  HAS_QUOTE=$(jq -e '.quote != null' "$TMPDIR_WORK/tweet.json" 2>/dev/null && echo "true" || echo "false")
  if [[ "$HAS_QUOTE" == "true" ]]; then
    jq '.quote' "$TMPDIR_WORK/tweet.json" > "$TMPDIR_WORK/quote.json"
  fi

  # メディア URL 抽出
  jq -r '[.media.all[]? | {type: .type, url: (.url // .thumbnail_url // "")}] // []' "$TMPDIR_WORK/tweet.json" > "$TMPDIR_WORK/media_urls.json" 2>/dev/null || echo "[]" > "$TMPDIR_WORK/media_urls.json"

  TODAY=$(date +%Y-%m-%d)
  log "Tweet: @$SCREEN_NAME ($DISPLAY_NAME) | Lang: $TWEET_LANG | Date: $TWEET_DATE"
}

# ==================== ステージ: thread_resolve ====================
stage_thread_resolve() {
  log "Stage: thread_resolve"

  local -a thread_tweets=()
  local -a context_tweets=()
  local current_reply_to="$REPLYING_TO_ID"
  local depth=0
  local max_depth=25

  # 起点ツイートをスレッド配列に追加
  thread_tweets+=("$TMPDIR_WORK/tweet.json")

  # replying_to チェーンを親方向に辿る
  while [[ -n "$current_reply_to" && $depth -lt $max_depth ]]; do
    depth=$((depth + 1))
    log "Thread: fetching parent tweet (depth=$depth, id=$current_reply_to)"

    # replying_to から screen_name を取得（現在のツイートの replying_to フィールド）
    local parent_screen_name=""
    if [[ $depth -eq 1 ]]; then
      parent_screen_name="$REPLYING_TO"
    else
      parent_screen_name=$(jq -r '.replying_to // empty' "$TMPDIR_WORK/parent_${depth}.json" 2>/dev/null || echo "")
      [[ -z "$parent_screen_name" ]] && parent_screen_name="$SCREEN_NAME"
    fi
    [[ -z "$parent_screen_name" ]] && parent_screen_name="$SCREEN_NAME"

    local parent_api="https://api.fxtwitter.com/${parent_screen_name}/status/${current_reply_to}"

    sleep 0.5

    if ! curl -sf --max-time 30 --retry 2 -H "Accept: application/json" "$parent_api" > "$TMPDIR_WORK/parent_resp_${depth}.json" 2>/dev/null; then
      log "WARN: Failed to fetch parent tweet $current_reply_to"
      break
    fi

    if ! jq -e '.tweet' "$TMPDIR_WORK/parent_resp_${depth}.json" > "$TMPDIR_WORK/parent_${depth}.json" 2>/dev/null; then
      log "WARN: Failed to extract parent tweet data"
      break
    fi

    local parent_author
    parent_author=$(jq -r '.author.screen_name // ""' "$TMPDIR_WORK/parent_${depth}.json")

    if [[ "$parent_author" == "$SCREEN_NAME" ]]; then
      # 同一著者 → スレッドの一部
      thread_tweets=("$TMPDIR_WORK/parent_${depth}.json" "${thread_tweets[@]}")
    else
      # 他者のツイート → コンテキスト
      context_tweets+=("$TMPDIR_WORK/parent_${depth}.json")
    fi

    # 次の親を辿る
    current_reply_to=$(jq -r '.replying_to_status // empty' "$TMPDIR_WORK/parent_${depth}.json" 2>/dev/null || echo "")
  done

  # スレッドタイプ判定
  local thread_count=${#thread_tweets[@]}
  if [[ "$HAS_QUOTE" == "true" ]]; then
    TWEET_TYPE="引用付きツイート"
  elif (( thread_count > 1 )); then
    TWEET_TYPE="スレッド(${thread_count}件)"
  else
    TWEET_TYPE="単一ツイート"
  fi

  # thread.json 構築（時系列順配列）
  local thread_json="["
  local first=true
  for tf in "${thread_tweets[@]}"; do
    if [[ "$first" == "true" ]]; then
      first=false
    else
      thread_json+=","
    fi
    thread_json+=$(jq '{
      id: (.id // ""),
      text: (.text // ""),
      author: (.author.screen_name // ""),
      author_name: (.author.name // ""),
      created_at: (.created_at // ""),
      likes: (.likes // 0),
      retweets: (.retweets // 0),
      replies: (.replies // 0),
      views: (.views // 0)
    }' "$tf" 2>/dev/null || echo '{}')
  done
  thread_json+="]"
  echo "$thread_json" | jq '.' > "$TMPDIR_WORK/thread.json"

  # context.json 構築
  if (( ${#context_tweets[@]} > 0 )); then
    local ctx_json="["
    local ctx_first=true
    for cf in "${context_tweets[@]}"; do
      if [[ "$ctx_first" == "true" ]]; then
        ctx_first=false
      else
        ctx_json+=","
      fi
      ctx_json+=$(jq '{
        id: (.id // ""),
        text: (.text // ""),
        author: (.author.screen_name // ""),
        author_name: (.author.name // "")
      }' "$cf" 2>/dev/null || echo '{}')
    done
    ctx_json+="]"
    echo "$ctx_json" | jq '.' > "$TMPDIR_WORK/thread_context.json"
  fi

  log "Thread: ${thread_count} tweets, ${#context_tweets[@]} context, type=$TWEET_TYPE"
}

# ==================== ステージ: process ====================
stage_process() {
  log "Stage: process"

  # プロンプトファイル構築
  PROMPT_FILE="$TMPDIR_WORK/prompt.txt"
  {
    cat << 'PROMPT_HEADER'
あなたはObsidian Sourceノート作成アシスタントです。

## 指示
- ツイートデータを読み、テンプレート通りのMarkdownノートを生成してください
- 原文セクションには `{{ORIGINAL_TWEETS}}` プレースホルダーのみ出力してください（後処理で全文を挿入します）
- 出力はJSONの "title" フィールドにノートタイトル、"note" フィールドにMarkdown本文を格納してください
- ツイートの言語に関わらず、要約は日本語で記述
- 話者の意見と事実を区別する（「〜と主張している」vs「〜である」）
- 見出しは ### (h3) から開始
- [[wikilink]] は新設しない。重要な概念・用語は **太字** で表現する
- キーワードセクション: ツイートの主要なキーワード・重要概念をインラインコード形式で列挙
- 要点セクション: 核心的な主張・情報を要約。短文ツイートでも背景知識を補完して明確化
- 考察セクション: 3つの異なる観点からの短い分析（太字キーワード + 1文）
- "title" は内容を端的に表す日本語タイトル（ファイル名として使用。40文字以内推奨）

PROMPT_HEADER

    echo "## テンプレート"
    cat "$TEMPLATE_FILE"

    echo ""
    echo "## ツイートデータ"

    # スレッドまたは単一ツイート
    if [[ -f "$TMPDIR_WORK/thread.json" ]]; then
      echo "### スレッド内容（時系列順）"
      cat "$TMPDIR_WORK/thread.json"
    fi

    # コンテキスト（リプライ先の他者ツイート）
    if [[ -f "$TMPDIR_WORK/thread_context.json" ]]; then
      echo ""
      echo "### コンテキスト（リプライ先の他者ツイート）"
      cat "$TMPDIR_WORK/thread_context.json"
    fi

    # 引用ツイート
    if [[ -f "$TMPDIR_WORK/quote.json" ]]; then
      echo ""
      echo "### 引用元ツイート"
      jq '{text: .text, author: .author.screen_name, author_name: .author.name}' "$TMPDIR_WORK/quote.json" 2>/dev/null || cat "$TMPDIR_WORK/quote.json"
    fi

    # メディア情報
    local media_count
    media_count=$(jq 'length' "$TMPDIR_WORK/media_urls.json" 2>/dev/null || echo 0)
    if (( media_count > 0 )); then
      echo ""
      echo "### メディア"
      cat "$TMPDIR_WORK/media_urls.json"
    fi

    # メタデータ
    echo ""
    echo "### メタ情報"
    jq -n \
      --arg url "$URL" \
      --arg screen_name "$SCREEN_NAME" \
      --arg display_name "$DISPLAY_NAME" \
      --arg date "$TWEET_DATE" \
      --arg type "$TWEET_TYPE" \
      --arg lang "$TWEET_LANG" \
      --arg likes "$LIKES" \
      --arg retweets "$RETWEETS" \
      --arg replies "$REPLIES" \
      --arg views "$VIEWS" \
      --arg today "$TODAY" \
      '{
        url: $url,
        screen_name: $screen_name,
        display_name: $display_name,
        tweet_date: $date,
        tweet_type: $type,
        language: $lang,
        likes: $likes,
        retweets: $retweets,
        replies: $replies,
        views: $views,
        today: $today
      }'

  } > "$PROMPT_FILE"

  log "Prompt file: $(wc -c < "$PROMPT_FILE" | tr -d ' ') bytes"
}

# ==================== ステージ: generate ====================
stage_generate() {
  log "Stage: generate"

  local CLAUDE_RAW="$TMPDIR_WORK/claude_output.raw"
  local DRAFT="$TMPDIR_WORK/note.draft.md"
  local FINAL="$TMPDIR_WORK/note.final.md"
  local CLAUDE_TIMEOUT=120
  local SCHEMA='{"type":"object","properties":{"title":{"type":"string"},"note":{"type":"string"}},"required":["title","note"]}'

  # claude -p 実行（バックグラウンド + watchdog）
  set +e
  (
    CLAUDECODE= claude -p < "$PROMPT_FILE" \
      --output-format json \
      --json-schema "$SCHEMA" \
      > "$CLAUDE_RAW" 2>> "$LOG_FILE"
  ) &
  local CLAUDE_PID=$!

  (
    sleep "$CLAUDE_TIMEOUT"
    if kill -0 "$CLAUDE_PID" 2>/dev/null; then
      log "TIMEOUT: killing claude (PID $CLAUDE_PID) after ${CLAUDE_TIMEOUT}s"
      kill "$CLAUDE_PID" 2>/dev/null
      sleep 5
      kill -0 "$CLAUDE_PID" 2>/dev/null && kill -9 "$CLAUDE_PID" 2>/dev/null
    fi
  ) &
  local WATCHDOG_PID=$!

  wait "$CLAUDE_PID" 2>/dev/null
  local CLAUDE_EXIT=$?

  kill "$WATCHDOG_PID" 2>/dev/null
  wait "$WATCHDOG_PID" 2>/dev/null
  set -e

  if [[ $CLAUDE_EXIT -ne 0 ]]; then
    log "WARN: claude -p exited with code $CLAUDE_EXIT"
  fi

  # デバッグ出力（DEBUG=1 でのみ保存、7日で自動削除）
  if [[ "${DEBUG:-}" == "1" ]]; then
    local DEBUG_DIR="${HOME}/.config/twitter-to-obsidian/debug"
    mkdir -p "$DEBUG_DIR"
    cp "$CLAUDE_RAW" "$DEBUG_DIR/${RUN_ID}.raw" 2>/dev/null || true
    jq -r 'keys' "$CLAUDE_RAW" >> "$LOG_FILE" 2>/dev/null || true
    # 7日以上前のデバッグファイルを削除
    find "$DEBUG_DIR" -name "*.raw" -mtime +7 -delete 2>/dev/null || true
  fi

  # JSON からノート本文とタイトルを抽出（multi-path jq）
  local note=""
  local title=""
  local EXTRACT_OK=false

  if [[ -f "$CLAUDE_RAW" ]] && [[ -s "$CLAUDE_RAW" ]]; then
    # multi-path jq: structured_output のネスト変動に対応
    note=$(jq -r '
      [
        .note?,
        (.result | if type=="object" then .note? else empty end),
        (.structured_output | if type=="object" then .note? else empty end),
        (.result | if type=="object" then (.structured_output | if type=="object" then .note? else empty end) else empty end),
        (.structured_output | if type=="string" then . else empty end),
        (.result | if type=="object" then (.structured_output | if type=="string" then . else empty end) else empty end)
      ] | map(select(type=="string" and length>0)) | .[0] // empty
    ' "$CLAUDE_RAW" 2>/dev/null) || true

    title=$(jq -r '
      [
        .title?,
        (.result | if type=="object" then .title? else empty end),
        (.structured_output | if type=="object" then .title? else empty end),
        (.result | if type=="object" then (.structured_output | if type=="object" then .title? else empty end) else empty end)
      ] | map(select(type=="string" and length>0)) | .[0] // empty
    ' "$CLAUDE_RAW" 2>/dev/null) || true

    if [[ -n "${note:-}" ]]; then
      echo "$note" > "$DRAFT"
      EXTRACT_OK=true
      log "Extract: multi-path jq OK"
    fi

    # テキスト fallback: raw output に見出し構造が含まれるか確認
    if [[ "$EXTRACT_OK" != true ]]; then
      if grep -q "### メタデータ" "$CLAUDE_RAW" 2>/dev/null; then
        cp "$CLAUDE_RAW" "$DRAFT"
        EXTRACT_OK=true
        log "Extract: raw text heading fallback"
      fi
    fi
  fi

  if [[ "$EXTRACT_OK" != true ]]; then
    log "ERROR: Failed to extract note from claude output"
    return 1
  fi

  # Claude 自動命名タイトルの適用
  if [[ -n "${title:-}" ]]; then
    CLAUDE_TITLE="$title"
    log "Claude title: $CLAUDE_TITLE"
  fi

  # テンプレートバリデーション（placeholder 差し込み前）
  if validate_note "$DRAFT"; then
    log "Validation: PASS (5 sections)"
  else
    log "WARN: Validation failed on draft, running repair pass"

    local REPAIR_PROMPT="$TMPDIR_WORK/repair_prompt.txt"
    {
      cat << 'REPAIR_HEADER'
以下のObsidianノートにはテンプレートの必須セクションが不足しています。
不足セクションを追加して、完全なノートをJSONの "title" と "note" フィールドに出力してください。
原文セクションには {{ORIGINAL_TWEETS}} プレースホルダーを維持してください。

必須セクション: ### メタデータ, ### キーワード, ### 要点, ### 考察, ### 原文

現在のノート:
REPAIR_HEADER
      cat "$DRAFT"
    } > "$REPAIR_PROMPT"

    local REPAIR_RAW="$TMPDIR_WORK/repair_output.raw"

    set +e
    CLAUDECODE= claude -p < "$REPAIR_PROMPT" \
      --output-format json \
      --json-schema "$SCHEMA" \
      > "$REPAIR_RAW" 2>> "$LOG_FILE"
    set -e

    local repair_note=""
    repair_note=$(jq -r '
      [
        .note?,
        (.result | if type=="object" then .note? else empty end),
        (.structured_output | if type=="object" then .note? else empty end),
        (.result | if type=="object" then (.structured_output | if type=="object" then .note? else empty end) else empty end),
        (.structured_output | if type=="string" then . else empty end),
        (.result | if type=="object" then (.structured_output | if type=="string" then . else empty end) else empty end)
      ] | map(select(type=="string" and length>0)) | .[0] // empty
    ' "$REPAIR_RAW" 2>/dev/null) || true

    if [[ -n "${repair_note:-}" ]]; then
      echo "$repair_note" > "$DRAFT"
      if validate_note "$DRAFT"; then
        log "Repair: PASS"
      else
        log "WARN: Repair validation still failed, proceeding with best effort"
      fi
    else
      log "WARN: Repair claude call failed, proceeding with original draft"
    fi
  fi

  # {{ORIGINAL_TWEETS}} placeholder 差し込み
  local callout_content=""

  # スレッド時: 番号付き時系列
  local thread_count
  thread_count=$(jq 'length' "$TMPDIR_WORK/thread.json" 2>/dev/null || echo 1)

  if (( thread_count > 1 )); then
    local idx=1
    callout_content="> [!quote]- 全文を表示"
    while IFS= read -r tweet_text; do
      callout_content+=$'\n'"$(echo "$tweet_text" | sed 's/^/> /' | sed "1s/^> /> **${idx}.** /")"
      callout_content+=$'\n'">"
      idx=$((idx + 1))
    done < <(jq -r '.[].text' "$TMPDIR_WORK/thread.json" 2>/dev/null)
  else
    callout_content="> [!quote]- 全文を表示"
    local tweet_text
    tweet_text=$(jq -r '.[0].text // ""' "$TMPDIR_WORK/thread.json" 2>/dev/null || echo "$TWEET_TEXT")
    while IFS= read -r line; do
      callout_content+=$'\n'"$(echo "$line" | sed 's/^/> /')"
    done <<< "$tweet_text"
  fi

  # 引用ツイートのネスト callout
  if [[ "$HAS_QUOTE" == "true" && -f "$TMPDIR_WORK/quote.json" ]]; then
    local quote_author quote_text
    quote_author=$(jq -r '.author.screen_name // "unknown"' "$TMPDIR_WORK/quote.json" 2>/dev/null)
    quote_text=$(jq -r '.text // ""' "$TMPDIR_WORK/quote.json" 2>/dev/null)
    callout_content+=$'\n'">"
    callout_content+=$'\n'"> > [!quote] @${quote_author}"
    while IFS= read -r line; do
      callout_content+=$'\n'"$(echo "$line" | sed 's/^/> > /')"
    done <<< "$quote_text"
  fi

  # メディア埋め込み
  local media_images
  media_images=$(jq -r '.[] | select(.type == "photo") | .url' "$TMPDIR_WORK/media_urls.json" 2>/dev/null || echo "")
  local media_section=""
  if [[ -n "$media_images" ]]; then
    while IFS= read -r img_url; do
      [[ -n "$img_url" ]] && media_section+=$'\n'"![](${img_url})"
    done <<< "$media_images"
  fi

  # placeholder 置換
  if grep -q '{{ORIGINAL_TWEETS}}' "$DRAFT" 2>/dev/null; then
    # awk で置換（sed は改行を含む置換が困難）
    # 置換文字列の & と \ をエスケープ
    local safe_replacement
    safe_replacement=$(printf '%s' "$callout_content" | sed 's/[&\\]/\\&/g')
    awk -v replacement="$safe_replacement" '{
      if (index($0, "{{ORIGINAL_TWEETS}}")) {
        sub(/\{\{ORIGINAL_TWEETS\}\}/, replacement)
      }
      print
    }' "$DRAFT" > "$FINAL"
  elif grep -q '### 原文' "$DRAFT" 2>/dev/null; then
    # placeholder がないがセクションはある → セクション行の直後に挿入
    awk -v replacement="$callout_content" '
      /^### 原文/ { print; print replacement; next }
      { print }
    ' "$DRAFT" > "$FINAL"
  else
    # セクション自体がない → 末尾に追加
    cat "$DRAFT" > "$FINAL"
    echo "" >> "$FINAL"
    echo "---" >> "$FINAL"
    echo "" >> "$FINAL"
    echo "### 原文" >> "$FINAL"
    echo "$callout_content" >> "$FINAL"
  fi

  # メディア追加
  if [[ -n "$media_section" ]]; then
    echo "$media_section" >> "$FINAL"
  fi

  log "Original tweets placeholder: replaced ($(wc -c < "$FINAL" | tr -d ' ') bytes)"
}

# ==================== ステージ: save ====================
stage_save() {
  log "Stage: save"

  local FINAL="$TMPDIR_WORK/note.final.md"

  if [[ -f "$FINAL" ]] && [[ -s "$FINAL" ]]; then
    mkdir -p "$(dirname "$NOTE_PATH")"
    cp "$FINAL" "$NOTE_PATH"
    local safe_msg
    safe_msg=$(echo "$SAFE_TITLE" | head -c 60 | sed "s/[\"'\\\\]//g")
    notify "Twitter→Obsidian ✓" "$safe_msg"
    log "SUCCESS: Note saved to $NOTE_PATH"
  else
    log "WARN: No valid note generated, creating skeleton"
    create_skeleton
  fi
}

# ==================== メイン ====================
main() {
  URL="${1:-}"

  if [[ -z "$URL" ]]; then
    echo "Usage: $0 <Tweet URL>" >&2
    exit 1
  fi

  parse_tweet_url "$URL"
  if [[ -z "$TWEET_ID" ]]; then
    notify "Twitter→Obsidian" "無効なツイートURLです" "Basso"
    echo "Error: Could not extract tweet_id from URL: $URL" >&2
    exit 1
  fi

  RUN_ID="$(date +%Y%m%d-%H%M%S)-${TWEET_ID}"
  log "========== START: $URL (run: $RUN_ID) =========="

  TMPDIR_WORK=$(mktemp -d /tmp/twitter-to-obsidian.XXXXXX)
  trap 'rm -rf "$TMPDIR_WORK"' EXIT

  # 開始通知
  notify "Twitter→Obsidian" "処理開始: @${SCREEN_NAME}"

  # --- fetch ---
  stage_fetch

  # --- thread_resolve ---
  stage_thread_resolve

  # ノートパス準備（Claude 自動命名 > フォールバック）
  CLAUDE_TITLE=""  # generate で設定される可能性がある

  # まず generate を実行してタイトルを取得試行
  # --- process ---
  stage_process

  # --- generate（失敗時はスケルトンで救済）---
  if ! stage_generate; then
    # フォールバックタイトルで NOTE_PATH を設定
    local fallback_title="@${SCREEN_NAME} - ${TWEET_TEXT[0,40]}"
    SAFE_TITLE=$(sanitize_title "$fallback_title")
    NOTE_PATH="${VAULT_PATH}/${SOURCE_FOLDER}/${SAFE_TITLE}.md"
    mkdir -p "$(dirname "$NOTE_PATH")"
    validate_note_path "$NOTE_PATH"

    log "WARN: stage_generate failed, falling back to skeleton"
    create_skeleton
    log "========== END: $URL (run: $RUN_ID) [skeleton] =========="
    exit 0
  fi

  # タイトル決定: Claude 自動命名 > フォールバック
  if [[ -n "${CLAUDE_TITLE:-}" ]]; then
    SAFE_TITLE=$(sanitize_title "$CLAUDE_TITLE")
  else
    local fallback_title="@${SCREEN_NAME} - ${TWEET_TEXT[0,40]}"
    SAFE_TITLE=$(sanitize_title "$fallback_title")
  fi
  NOTE_PATH="${VAULT_PATH}/${SOURCE_FOLDER}/${SAFE_TITLE}.md"
  mkdir -p "$(dirname "$NOTE_PATH")"
  validate_note_path "$NOTE_PATH"

  # 既存ノートチェック
  if [[ -f "$NOTE_PATH" ]]; then
    notify "Twitter→Obsidian" "既にノートが存在します: ${SAFE_TITLE}" "Basso"
    log "SKIP: Note already exists at $NOTE_PATH"
    exit 0
  fi

  # --- save ---
  stage_save

  log "========== END: $URL (run: $RUN_ID) =========="
}

main "$@"
