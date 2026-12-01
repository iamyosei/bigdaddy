#!/bin/sh
# SessionStart hook。session-start-context.md を additionalContext の JSON で出す。Cursor は JSON 以外の stdout を捨てるので、Claude Code と Cursor の両方で届く形にする。
# 末尾に、この環境での pstack と bigdaddy の場所を足す（scripts/plugin-root.sh で探す）。
# Why: claude.ai から同期した環境では installed_plugins.json に pstack@bigdaddy が無く、エージェントのシェルに CLAUDE_PLUGIN_ROOT も入らない。
#      SKILL.md やスクリプトの場所を手順の文章で固定せず、ここで実際の場所を渡す。
# jq が無いときは本文をそのまま出す（Claude Code は通常の stdout を文脈に入れる）。常に exit 0 する。
set -u

here=$(dirname "$0")
file="$here/session-start-context.md"
[ -r "$file" ] || exit 0

if [ "${BIGDADDY_JEV:-}" = 1 ]; then
  jev_line='- Jev は有効（`BIGDADDY_JEV=1`）。'
else
  jev_line='- Jev は無効。jev-gates のスクリプトは exit 3 を返すので、各 skill の Jev なしの手順で進める。'
fi

locate="$here/../scripts/plugin-root.sh"
bigdaddy=$(sh "$locate" bigdaddy 2>/dev/null || true)
pstack=$(sh "$locate" pstack 2>/dev/null || true)
if [ -n "$pstack" ]; then
  pstack_line="- pstack の場所: \`$pstack\`（SKILL.md は \`skills/<名前>/SKILL.md\`、プレイブックは \`skills/poteto-mode/playbooks/\` の下）。"
else
  pstack_line='- pstack の場所が見つからない（installed_plugins.json・plugins/synced・plugins/cache のどれにも無い）。作業前に利用者へ報告する。'
fi
bigdaddy_line="- bigdaddy の場所: \`$bigdaddy\`。手順の \`\${CLAUDE_PLUGIN_ROOT}\` がシェルで空なら、ここに置き換えて実行する。"

if command -v jq >/dev/null 2>&1; then
  { cat "$file"; printf '%s\n' "$jev_line" "$pstack_line" "$bigdaddy_line"; } | jq -Rs '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: .}}' 2>/dev/null && exit 0
fi
cat "$file" 2>/dev/null
printf '%s\n' "$jev_line" "$pstack_line" "$bigdaddy_line"
exit 0
