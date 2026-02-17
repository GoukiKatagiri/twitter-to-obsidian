---
description: ツイートを要約してObsidianノートに追加
allowed-tools: Bash, Read, Write, Glob, Grep, WebFetch, AskUserQuestion
argument-hint: <Twitter URL>
---

ツイートのURLから内容を取得・要約し、Obsidian Vaultに Source型ノートとして追加してください。

## ファーストラン検出

**最初に `~/.config/twitter-to-obsidian/config` の存在を確認してください。**

### config が存在しない場合 → セットアップガイド

以下の手順でユーザーを対話的にガイドしてください:

1. **VAULT_PATH の設定**
   - `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/` を確認し、iCloud Vault を自動検出
   - 検出結果を提案し、ユーザーに確認
   - 見つからない場合はパスの手動入力を求める

2. **SOURCE_FOLDER の決定**
   - デフォルト: `Capture/fromTwitter`
   - カスタマイズしたい場合は Vault ルートからの相対パスを入力

3. **ノートテンプレートの確認**
   - リポジトリ内のデフォルトテンプレート (`templates/twitter-summary-template.md`) を使用するか確認
   - カスタマイズしたい場合: テンプレートをコピーして編集 → config の `TEMPLATE_FILE` にパスを設定

4. **config ファイルを生成・保存**
   - `~/.config/twitter-to-obsidian/config` に書き込み
   - VAULT_PATH、SOURCE_FOLDER、TEMPLATE_FILE、EXTRA_PATH を設定

セットアップ完了後、そのまま引数の URL があれば処理を続行。

### config が存在する場合 → 通常のツイート処理フロー

## 手順

1. **設定ファイル読み込み**: `~/.config/twitter-to-obsidian/config` から `VAULT_PATH` と `SOURCE_FOLDER` を読み込む

2. **ツイート取得**: FxTwitter API を使用してツイートデータを取得
   - URL を正規化: `x.com` / `twitter.com` → `api.fxtwitter.com` に変換
   - `https://api.fxtwitter.com/{screen_name}/status/{id}` に WebFetch でアクセス
   - JSON から `tweet.text`, `tweet.author`, `tweet.media`, `tweet.created_at` 等を抽出

3. **スレッド解決**: ツイートが `replying_to` を持つ場合
   - 同一著者の返信チェーンを辿ってスレッド全体を取得（最大25件）
   - 他者のツイートは「コンテキスト」として別途記録
   - 引用ツイート（`tweet.quote`）はそのまま利用

4. **要約生成**: `~/.claude/skills/obsidian-note-management/references/twitter-summary-template.md` があればそれに従う。なければリポジトリの `templates/twitter-summary-template.md` を参照。

5. **ノート作成**: Source型テンプレートに従い、以下のパスにノートを作成:
   - 保存先: `{VAULT_PATH}/{SOURCE_FOLDER}/{タイトル}.md`
   - タイトルは内容から適切に自動生成（フォールバック: `@screen_name - 本文先頭40文字`）
   - ファイル名の不正文字（`/\:*?"<>|`）は除去

6. **報告**: 作成したノートのパスとタイプを報告

## Source型ノートフォーマット

```
- Source
---
{Twitter URL}

---

### メタデータ
- **投稿者**: {表示名} (@{screen_name})
- **投稿日**: {YYYY-MM-DD HH:MM}
- **タイプ**: {単一ツイート / スレッド(N件) / 引用付きツイート}
- **言語**: {ja/en/...}
- **エンゲージメント**: ♡{likes} ⟲{retweets} 💬{replies} 👁{views}
- **要約日**: {YYYY-MM-DD}

---

### キーワード
`keyword1` `keyword2` `keyword3` ...

---

### 要点
{核心的な主張・情報の要約。短文でも背景知識を補完して明確化}

---

### 考察
- **キーワードA** — 含意・議論ポイント（1文）
- **キーワードB** — 異なる視点からの検討（1文）
- **キーワードC** — 自分の活動との接点（1文）

---

### 原文
> [!quote]- 全文を表示
> ツイート全文（スレッドは番号付き時系列、引用はネスト callout）

{画像あれば ![](url)}
```

## テンプレートのカスタマイズ

テンプレートは5つのセクションで構成されています:

1. **メタデータ** — 投稿者情報、日時、エンゲージメント
2. **キーワード** — 主要な概念・用語のインラインコード
3. **要点** — 核心的な主張の要約
4. **考察** — 3つの観点からの短い分析
5. **原文** — 全文を折りたたみ callout で格納

カスタマイズ手順:
1. `templates/twitter-summary-template.md` をコピーして編集
2. `~/.config/twitter-to-obsidian/config` の `TEMPLATE_FILE` にカスタムテンプレートのパスを設定

## ルール
- ツイートの言語に関わらず、要約は日本語で記述
- 話者の意見と事実を区別する（「〜と主張している」vs「〜である」）
- 見出しは ### (h3) から開始
- [[wikilink]] は新設しない。重要な概念・用語は **太字** で表現する
- 原文は quote callout 折りたたみ内に格納
- 画像がある場合はノート末尾に `![](url)` で埋め込み
- エラー時はユーザーと相談

対象URL: $ARGUMENTS
