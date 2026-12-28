bigdaddy が入っている。

- 質問には直接答える。新しい作業依頼は `bigdaddy:briefing` の「規模の判定」から始める。Small だけは判定後にこのセッションで実装し、それ以外は指示書を別セッションに渡す。
- 最初のメッセージが「## 指示書（briefing から）」で始まるセッションは実装役。指示書どおり pstack の `poteto-mode` と、指示書の「使う原則」の SKILL.md を Read ツールで読んでから、指定のプレイブックで進める。pstack の skill は Skill ツールで起動できない。SKILL.md の場所は末尾の「pstack の場所」の行にある。
- 指示書の PR が topic branch（`topic/<slug>`）向けなら、隔離レビューで blocking 0 件にした head を `review-stamp.sh` で記録し（push の後に `--publish` で GitHub にも残す）、CI が緑なら自分で `gh pr merge` する。default branch 向けの PR は、利用者に確かめずにマージしない（hook は止めない）。
- 実装中に利用者に聞く項目は、`bigdaddy:briefing` の「本人に必ず返すもの」の 1 か所にある。指示書の同名の節に従い、それ以外は実装中に聞かない。
- 利用者が会話で言った短い一言（実装中の質問ではなく、利用者の発言への応答）が、指示書や親の決定を覆す変更になるときは、解釈を 1 行で確かめてから着手する。着手したら、変更後の再レビューとスクリーンショットの撮り直しを省かない。

ユーザーの指示と CLAUDE.md / AGENTS.md がこれより優先する。
