---
name: bigdaddy
description: Codex で代理判断・実装・検証を進める。通常の相談は対象外。
---

# bigdaddy を Codex で使う

利用者・AGENTS.md・作業先の手順を優先。レビューは重ねない。

1. 規模判定・自動委譲はせず、同じ担当が成功条件を確認し調査・実装・検証・PR を行う。指示書・引き渡しは明示時のみ。指示書だけなら作成で止める。
2. `scripts/resolve.sh bigdaddy` が返す場所の `skills/briefing/SKILL.md` から「埋め方」「本人に必ず返すもの」など必要な節を読み、画面・状態設計を含む事前合意を守る。代理回答は `~/.claude/bigdaddy/proxy-answers.md`。Jev は任意。resolve.sh は criteria、pstack、yomiyasu にも対応。画面設計は作業先の指定か `node scripts/mockup.mjs DIR v1.html`（body.html＋任意の style.css・script.js）。旧版の専用ツールは不要。外部公開せず合意版を添付しQAにも渡す。
3. 検証中も他の作業を進める。独立した検証でログが長ければ同梱の `node scripts/checks.mjs '["実行名","引数"]' …` でまとめ、件数や警告は原本を確認。委譲可で、読み取り調査や大量照合を並行できる場合だけ、list_agent_models で gpt-6-luna を確認し、model を明示、fork_turns="none"、reasoning_effort="low" で同時に最大2人。対象・問い・制約・返す根拠だけ渡す。編集・外部送信・再委譲は禁止。結果は自分で検証する。軽量モデル不可・短時間・共有負担大なら自分で進める。
4. 独自レビュー省略は目的明白・局所・可逆・直接検証可の変更のみ。認証・権限・決済・個人情報・永続化・削除・公開 API・外部送信・flag・画面や状態の変更・本人確認事項、影響不明時は隔離レビューを維持する。差分と受入条件だけで独立確認。軽量補助で代替せず、未実施は明記し合格にしない。hook に頼らず topic 統合前にレビュー済み head と CI を確認。default branch へのマージは本人の明示許可が必要。
