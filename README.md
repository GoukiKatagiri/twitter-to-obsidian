# Twitter to Obsidian

Twitter/Xのツイートをスレッド・引用を含めてAIで要約し、Obsidian Vaultに**知識ノート**として自動保存するツール。単なるブックマークではなく、キーワード抽出・要点要約・考察を含む、PKMに統合可能なSource型ノートを生成する。

キーボードショートカット / PopClip / Claude Code Slash Command / シェルから起動できる。

## なぜこのツール？

ツイートの「あとで読む」はいつも行方不明になる。このツールは**知識管理（PKM）への統合**を前提に設計されている:

| 観点 | ブックマーク / スクショ | Twitter to Obsidian |
|---|---|---|
| 出力先 | ブラウザ / カメラロール | Obsidian Vault に直接保存 |
| 構造 | URL or 画像 | メタデータ・キーワード・要点・考察・原文を含むSource型ノート |
| スレッド | 1ツイートだけ見える | 自動でスレッド全体を取得・統合 |
| 引用 | 引用元を辿る手間 | 引用元も自動取得しネスト表示 |
| 要約 | なし | AIが日本語で要約・キーワード抽出・考察を生成 |
| 実行環境 | クラウド（データ送信） | ローカル実行（Claude Code） |
| 起動方法 | コピペ | ホットキー1つで全自動 |

## アーキテクチャ

```
Tweet URL
    │
    ├── キーボードショートカット ──┐
    ├── PopClip                  │
    ├── /twitter URL             │
    └── シェル直接実行            │
                                 ▼
┌──────────────────────────────────────────┐
│  twitter-to-obsidian-trigger.sh          │
│  (ブラウザからURL自動取得)                │
└──────────────┬───────────────────────────┘
               ▼
┌──────────────────────────────────────────┐
│  twitter-to-obsidian.sh                  │
│                                          │
│  1. FxTwitter API → ツイートデータ        │
│  2. スレッド解決  → 親チェーンを辿る      │
│  3. claude -p     → 構造化要約生成        │
│  4. テンプレート  → ノート作成            │
└──────────────────────────────────────────┘
               ▼
Obsidian Vault
└── {SOURCE_FOLDER}/
    └── {AIが生成したタイトル}.md
```

## デモ

生成されるノートのサンプル:

```markdown
- Source
---
https://x.com/example/status/123456789

---

### メタデータ
- **投稿者**: Example User (@example)
- **投稿日**: 2026-01-15 14:30
- **タイプ**: スレッド(3件)
- **言語**: ja
- **エンゲージメント**: ♡1234 ⟲567 💬89 👁12345
- **要約日**: 2026-01-20

---

### キーワード
`Claude Code` `自動化` `Obsidian` `PKM`

---

### 要点
Claude Codeを使ったObsidian Vault自動化の実践報告。
ツイートの要約・分類をAIに委任し、手動ブックマークを廃止した結果、
情報のキャプチャ率が向上したと報告している。

---

### 考察
- **ナレッジキャプチャ** — 手動→自動化で「あとで読む」の損失率が激減
- **AIアシスタント** — 要約品質はプロンプト設計に大きく依存
- **PKMワークフロー** — Source型ノートが他ノートへの発展の起点になる

---

### 原文
> [!quote]- 全文を表示
> **1.** 最近のObsidian運用で一番効いた変更は...
>
> **2.** 具体的にはClaude Codeに...
>
> **3.** 結果として情報のキャプチャ率が...
```

## クイックスタート（3ステップ）

```bash
# 1. クローンしてインストール
git clone https://github.com/GoukiKatagiri/twitter-to-obsidian.git
cd twitter-to-obsidian
bash install.sh

# 2. install.sh が Vault パスを対話的にガイド

# 3. 実行
~/.claude/scripts/twitter-to-obsidian.sh "https://x.com/example/status/123456789"
```

## 導入方法

### A. install.sh で導入（推奨）

```bash
git clone https://github.com/GoukiKatagiri/twitter-to-obsidian.git /tmp/twitter-to-obsidian
bash /tmp/twitter-to-obsidian/install.sh
rm -rf /tmp/twitter-to-obsidian
```

install.sh が以下を自動で行う:
- 依存ツール（curl, jq, claude）の確認
- iCloud Vault の自動検出
- config ファイルの対話的生成
- スクリプト・コマンド・テンプレートのインストール

### B. 手動導入

```bash
git clone https://github.com/GoukiKatagiri/twitter-to-obsidian.git /tmp/twitter-to-obsidian

# 設定ファイル
mkdir -p ~/.config/twitter-to-obsidian
cp /tmp/twitter-to-obsidian/config.example ~/.config/twitter-to-obsidian/config
# config を編集して VAULT_PATH を設定

# スクリプト
mkdir -p ~/.claude/scripts
cp /tmp/twitter-to-obsidian/scripts/twitter-to-obsidian.sh ~/.claude/scripts/
cp /tmp/twitter-to-obsidian/scripts/twitter-to-obsidian-trigger.sh ~/.claude/scripts/
chmod +x ~/.claude/scripts/twitter-to-obsidian*.sh

# PopClip（任意）
cp /tmp/twitter-to-obsidian/scripts/twitter-to-obsidian.popcliptxt ~/.claude/scripts/

# Slash Command（任意）
mkdir -p ~/.claude/commands
cp /tmp/twitter-to-obsidian/commands/twitter.md ~/.claude/commands/

rm -rf /tmp/twitter-to-obsidian
```

## 設定

設定ファイル: `~/.config/twitter-to-obsidian/config`

| 変数 | 説明 | 必須 | デフォルト |
|---|---|---|---|
| `VAULT_PATH` | Obsidian Vault のルートパス | Yes | - |
| `SOURCE_FOLDER` | ノート保存先のサブフォルダ | No | `Capture/fromTwitter` |
| `TEMPLATE_FILE` | カスタムテンプレートのパス | No | リポジトリ内デフォルト |
| `EXTRA_PATH` | 非対話シェルで必要な追加 PATH | No | `/opt/homebrew/bin` |

## 使い方

### キーボードショートカットから（推奨）

ブラウザでツイートを開いた状態で、設定したショートカットキーを押すだけ。URL取得からノート作成まで自動で実行される。

設定方法は下記「キーボードショートカットの設定」を参照。

### `/twitter` Slash Command から

Claude Code 内で:

```
/twitter https://x.com/example/status/123456789
```

初回実行時は自動でセットアップガイドが起動し、Vault パスなどを対話的に設定できる。

### PopClip から

1. ブラウザでツイート URL を選択
2. PopClip メニューから「Twitter→Obsidian」をクリック
3. macOS 通知で完了が報告される

### シェルから直接実行

```bash
~/.claude/scripts/twitter-to-obsidian.sh "https://x.com/example/status/123456789"
```

## キーボードショートカットの設定

### A. macOS ショートカット.app（推奨）

1. **ショートカット.app** を開く
2. **新規ショートカット** を作成
3. **「シェルスクリプトを実行」** アクションを追加
4. スクリプトに以下を入力:
   ```
   ~/.claude/scripts/twitter-to-obsidian-trigger.sh
   ```
5. 右上の **詳細 (i)** > **キーボードショートカットを追加** > 任意のキーを設定

### B. Automator Quick Action

1. **Automator.app** で「クイックアクション」を新規作成
2. ワークフローが受け取る現在の項目: **入力なし**、検索対象: **すべてのアプリケーション**
3. **「シェルスクリプトを実行」** アクションを追加
4. スクリプトに以下を入力:
   ```
   ~/.claude/scripts/twitter-to-obsidian-trigger.sh
   ```
5. 名前を付けて保存（例: `Twitter to Obsidian`）
6. **System Settings** > **Keyboard** > **Keyboard Shortcuts** > **Services** でショートカットを割り当て

## 対応ブラウザ

| ブラウザ | 対応状況 |
|---|---|
| Safari | OK |
| Google Chrome | OK |
| Arc | OK |
| Dia | OK |
| Brave | OK |
| Vivaldi | OK |
| Microsoft Edge | OK |

## 生成されるノートの構造

| セクション | 内容 |
|---|---|
| メタデータ | 投稿者、投稿日、ツイートタイプ、言語、エンゲージメント、要約日 |
| キーワード | 主要な概念・用語（インラインコード形式） |
| 要点 | 核心的な主張の要約（日本語） |
| 考察 | 3つの観点からの短い分析 |
| 原文 | 全文を折りたたみ callout で格納（スレッドは番号付き時系列、引用はネスト） |

## テンプレートのカスタマイズ

テンプレートは5つのセクションで構成されています。カスタマイズする場合:

1. `templates/twitter-summary-template.md` をコピーして編集
2. `~/.config/twitter-to-obsidian/config` の `TEMPLATE_FILE` にカスタムテンプレートのパスを設定

## 必要環境

| ツール | 用途 | インストール |
|---|---|---|
| macOS | osascript / Shortcuts.app | - |
| [zsh](https://www.zsh.org/) | シェルスクリプト実行 | macOS 標準 |
| [curl](https://curl.se/) | API アクセス | macOS 標準 / `brew install curl` |
| [jq](https://jqlang.github.io/jq/) | JSON 処理 | `brew install jq` |
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | AI 要約生成 | `npm install -g @anthropic-ai/claude-code` |
| [PopClip](https://www.popclip.app/) | ワンクリック起動（任意） | App Store |

## トラブルシューティング

### `command not found: claude` / `jq`

PopClip やキーボードショートカットなど非対話シェルからの起動時に PATH が不足する場合がある。`config` の `EXTRA_PATH` に必要なパスを追加する:

```bash
EXTRA_PATH="/opt/homebrew/bin:$HOME/.local/bin"
```

### ツイートが取得できない

- プライベートアカウントのツイートは取得不可
- 削除済みツイートは取得不可
- FxTwitter API に一時的な問題がある場合はリトライされる（最大2回）

### 設定ファイルが見つからない

```
Error: Config file not found: ~/.config/twitter-to-obsidian/config
```

`install.sh` を実行するか、`config.example` を手動コピーする:

```bash
mkdir -p ~/.config/twitter-to-obsidian
cp config.example ~/.config/twitter-to-obsidian/config
```

### スレッドが途中で途切れる

スレッドは最大25件まで辿る。それ以上のスレッドは途中までの取得となる。

### macOS 通知が表示されない

Automator Quick Action 経由で `nohup` を使うと通知センターとの接続が切れる。trigger.sh は `& disown` を使用しているため通常は問題ないが、表示されない場合は System Settings > Notifications で許可を確認する。

### Claude Code の認証エラー

`claude` コマンドの初回起動時に認証が必要。事前に `claude` を一度実行してログインしておく。

## セキュリティ・プライバシー

- **外部 API**: FxTwitter API（公開ツイートの取得のみ）と Claude Code（要約生成）を使用
- **ログ**: `~/Library/Logs/twitter-to-obsidian/` に保存。ログディレクトリは `chmod 700` で保護
- **デバッグモード**: `DEBUG=1` 環境変数を設定した場合のみ、Claude の生出力を `~/.config/twitter-to-obsidian/debug/` に保存（7日で自動削除）
- **データ送信**: ツイートテキストは Claude Code CLI（ローカル実行）に渡される。外部サーバーへの直接送信はない

## アンインストール

```bash
# スクリプト削除
rm ~/.claude/scripts/twitter-to-obsidian.sh
rm ~/.claude/scripts/twitter-to-obsidian-trigger.sh
rm ~/.claude/scripts/twitter-to-obsidian.popcliptxt

# コマンド削除
rm ~/.claude/commands/twitter.md

# 設定削除
rm -rf ~/.config/twitter-to-obsidian

# ログ削除
rm -rf ~/Library/Logs/twitter-to-obsidian
```

Vault 内に作成されたノートは残る。

## License

MIT
