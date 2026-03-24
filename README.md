# claude-sandbox 🤖

**Claude Code を「壊れても大丈夫」な Docker 環境で、許可なし・フル自動で動かすためのツール。**

大きなタスクをローカルで直接走らせると怖い。でも毎回 `y` を押し続けるのも辛い。
claude-sandbox はその問題を解決します。

```bash
./run.sh "認証周りを全部リファクタリングして、テストも書いて" ~/my-app
```

あとは待つだけ。Claude がファイルを読み、書き、実行し、完走します。

---

## なぜ必要か

Claude Code の `--dangerously-skip-permissions` は強力ですが、ローカルで直接使うのには不安があります。

- ファイルを意図せず書き換えるかもしれない
- git push してしまうかもしれない
- 関係ないディレクトリを触るかもしれない

claude-sandbox はこれをすべて Docker で閉じ込めます。**最悪コンテナ内が壊れるだけ。ホストは無傷。**

---

## 特徴

**完全自動実行** — `--dangerously-skip-permissions` で途中の確認プロンプトがゼロ。長時間タスクも止まらずに走り続けます。

**git push 封鎖** — pre-push フック・URL書き換え・認証情報なしの3層で封鎖。コンテナ内からは絶対に push できません。変更はローカルに留まり、確認してから自分で push できます。

**ホストを汚さない** — マウントするのは指定したプロジェクトディレクトリだけ。SSH鍵・git認証情報・ホームディレクトリは一切渡しません。

**常駐モード対応** — コンテナを起動したままタスクだけ投げ込む daemon モードで、起動コストゼロの連続実行が可能。

**サブスクリプション対応** — Anthropic API キー（従量課金）だけでなく、Claude Pro / Max / Team サブスクリプションもそのまま使えます。

---

## 必要なもの

- Docker
- Claude Code がホストにインストール済み（`npm install -g @anthropic-ai/claude-code`）
- Claude サブスクリプション または Anthropic API キー

---

## クイックスタート

```bash
# 1. 実行権限を付与
chmod 755 run.sh scripts/*.sh git-hooks/pre-push

# 2. Docker イメージをビルド
./run.sh --build
```

**認証方法はどちらか一方を設定してください。**

**A) Claude サブスクリプション（Pro / Max / Team）— 推奨**

ホストで `claude login` 済みであれば、以下のコマンドで `.env` の作成からトークン設定まで自動で行います。

```bash
./run.sh --setup-subscription
```

**B) Anthropic API キー（従量課金）**

```bash
# .env を作成して API キーを設定
cp .env.example .env
# .env の ANTHROPIC_API_KEY=sk-ant-api03-... を編集
```

```bash
# 3. タスクを実行
./run.sh "TypeScript の型エラーを全部直して" ~/my-app
```

---

## 使い方

### 基本実行

```bash
# カレントディレクトリで実行
./run.sh "タスク内容"

# プロジェクトを指定して実行
./run.sh "タスク内容" ~/path/to/project

# バックグラウンドで実行（ログを tail しながら裏で動く）
./run.sh --bg "タスク内容" ~/path/to/project
```

### 常駐モード

コンテナを起動したままタスクだけ投げ込む方式。起動コストがなく、長期間・大量のタスクに向いています。

```bash
./run.sh --daemon start ~/path/to/project   # 起動
./run.sh --submit "タスク内容"               # タスク投入（何度でも）
./run.sh --daemon status                    # 状態確認
./run.sh --daemon stop                      # 停止
```

### ログとタスク管理

```bash
./run.sh --list          # タスク履歴一覧
./run.sh --logs          # 最新タスクのログを表示
./run.sh --logs task-id  # 特定タスクのログを表示
```

### デバッグ

```bash
./run.sh --shell ~/path/to/project   # コンテナ内に入る
```

---

## 実行モードの選び方

| | 使い捨て（`run` / `--bg`） | 常駐（`--daemon` + `--submit`） |
|---|---|---|
| コンテナ起動コスト | 毎回あり | なし |
| タスク間の状態 | 完全クリーン | 共有（キャッシュが効く） |
| 複数プロジェクト | 並列で自然にできる | 再起動が必要 |
| 長時間・連続実行 | △ | ✅ |

---

## git push 封鎖の仕組み

3層で完全にブロックしています。

1. **グローバル hooksPath** — コンテナ内の全リポジトリに `pre-push` フックが自動適用されます。`.git/hooks/` を手動で書き換えても無効です。
2. **URL 書き換えルール** — `https://` / `git@` / `git://` のすべての push 先を存在しないホストにリダイレクトします。
3. **認証情報ゼロ** — SSH鍵なし、credential helper 無効、`GIT_TERMINAL_PROMPT=0`。

---

## ディレクトリ構成

```
claude-sandbox/
├── run.sh                    メインコマンド
├── Dockerfile
├── docker-compose.yml
├── .env.example
├── scripts/
│   ├── entrypoint.sh         タスク実行・ログ保存
│   ├── extract-token.sh      サブスクリプショントークン取り出し
│   └── install-hooks.sh      既存リポジトリへの hook 後付け
├── config/
│   ├── gitconfig             push 封鎖設定
│   └── claude-settings.json  dangerously-skip-permissions 設定
├── git-hooks/
│   └── pre-push              push 封鎖フック
└── logs/                     タスクログ（gitignore 済み）
```

---

## 注意事項

- コンテナ内でのファイル変更はマウントしたプロジェクトディレクトリに直接反映されます。壊れた場合は `git checkout` で戻せます。
- サブスクリプション利用時は月の利用制限に達するとタスクが途中で止まります。
- API キー利用時はトークン使用量に応じて課金されます。長時間タスクはコストに注意してください。
