---
name: bigdaddy
description: Codex で bigdaddy の代理判断、規模判定、実装とレビューの手順を使いたいときに呼ぶ。bigdaddy 自体への質問や通常のコード相談は対象外。
---

# bigdaddy を Codex で使う

利用者の依頼と作業先の AGENTS.md を優先する。以下は Claude Code 用の手順を Codex で実行する際の読み替え。プロジェクトに実装・レビュー手順がある場合は、その手順を使い、レビューを重ねない。

着手前に、完了に必要な待ち時間の長い処理と、その結果を使わずにできる仕事を見分ける。入力が確定し、許可済みで、編集中のファイルと干渉しない検証やデータ準備は、短い yield で先に開始する。終了までに独立した実装・テストを進める。結果が必要になったら終了コードと出力を回収し、失敗を解消してから後続に進む。共有資源や副作用が不明な処理は直列のままにする。

1. この skill に同梱の `scripts/resolve.sh bigdaddy` が返す場所をプラグインルートとし、`skills/briefing/SKILL.md` の冒頭から「規模の判定」の末尾までを先に読む。残りは通常手順に進む場合だけ読む。Small は同じセッションで検証まで進める。指示書だけの依頼なら作成で止める。
2. 通常手順では briefing の参照先を相対パスで開く。個人の代理回答は Claude と同じ `~/.claude/bigdaddy/proxy-answers.md` を使う。Jev は任意。プレイブック一覧は `scripts/resolve.sh criteria` で取得する。pstack の場所は `scripts/resolve.sh pstack`、日本語の推敲が必要な場合の yomiyasu は `scripts/resolve.sh yomiyasu` 直下の SKILL.md を使う。
3. Read / Skill はファイルの読解、AskUserQuestion は利用可能な質問ツールか会話に読み替える。Claude のモデル名や effort は指定せず、Codex のセッション設定を使う。
4. 実装を依頼され、委譲できる場合は、別セッションの代わりに履歴を継承しない子エージェントに指示書、作業先、制約を渡す。複数なら依存順と worktree を守る。親への相談はエージェント間のメッセージを使う。委譲できない場合は次のチャットで使える指示書を返す。
5. Claude の hook の発火を前提にしない。隔離レビューが必要なら、実装の経緯を渡さず独立したレビュアーに差分と受入条件を渡す。レビュー未実施を合格扱いしない。topic への統合はレビュー済みの head と CI を確認し、default branch のマージは本人の明示許可を要する。
