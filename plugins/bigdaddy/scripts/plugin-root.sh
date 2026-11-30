#!/bin/sh
# bigdaddy と依存の plugin（pstack・yomiyasu）が入っている場所を 1 行で出す。見つからなければ何も出さず exit 1。
# 使い方: plugin-root.sh <plugin 名>（bigdaddy・pstack・yomiyasu）
# 探す順:
#   1. このスクリプトがある bigdaddy 自身（名前が bigdaddy のとき）
#   2. 動いている bigdaddy の隣（claude.ai のアカウントから同期した plugin は ~/.claude/plugins/synced/<組織>/<名前> に並ぶ）
#   3. installed_plugins.json の <名前>@bigdaddy の installPath（claude plugin install で入れたとき）
#   4. ~/.claude/plugins/synced/*/<名前>
#   5. ~/.claude/plugins/cache/*/<名前>/<版> の最新版
# Why: 同期で入った環境では installed_plugins.json に pstack@bigdaddy が無く、cache も無い。
#      手順に installed_plugins.json の場所だけを書くと、実装役が SKILL.md を見つけられない。
set -u

name=${1:?usage: plugin-root.sh <plugin>}
config=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
self=$(cd "$(dirname "$0")/.." && pwd)

ok() { [ -n "$1" ] || return 1; [ -d "$1/skills" ] || [ -f "$1/SKILL.md" ] || [ -f "$1/.claude-plugin/plugin.json" ]; }
out() { printf '%s\n' "$1"; exit 0; }

[ "$name" = bigdaddy ] && out "$self"

case "$self" in
  */plugins/synced/*) sib="$(dirname "$self")/$name"; ok "$sib" && out "$sib" ;;
esac

install=$(jq -r --arg p "$name@bigdaddy" '.plugins[$p][0].installPath // empty' "$config/plugins/installed_plugins.json" 2>/dev/null || true)
[ -n "$install" ] && [ -d "$install" ] && out "$install"

for d in "$config"/plugins/synced/*/"$name"; do
  [ -d "$d" ] && ok "$d" && out "$d"
done

latest=$(ls -d "$config"/plugins/cache/*/"$name"/*/ 2>/dev/null | sort -V | tail -n1)
[ -n "$latest" ] && out "${latest%/}"

exit 1
