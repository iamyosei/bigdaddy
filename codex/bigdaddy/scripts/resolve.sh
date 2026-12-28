#!/bin/sh
# 同名の別 marketplace 版や古いキャッシュを拾わないよう、Codex が有効にした版を使う。
set -eu
plugins=$(codex plugin list --marketplace bigdaddy --json)
root() {
  version=$(printf '%s\n' "$plugins" | jq -er --arg id "$1@bigdaddy" '
    .installed[] | select(.pluginId == $id and .enabled and .installed) | .version | strings | select(length > 0)
  ') || { echo "$1@bigdaddy をインストールして有効にしてください" >&2; exit 1; }
  dir="${CODEX_HOME:-$HOME/.codex}/plugins/cache/bigdaddy/$1/$version"
  [ -f "$dir/$2" ] || { echo "$dir/$2 が見つかりません" >&2; exit 1; }
  printf '%s\n' "$dir"
}
case "${1:-}" in
  bigdaddy) root bigdaddy skills/briefing/SKILL.md ;;
  pstack) root pstack skills/poteto-mode/SKILL.md ;;
  yomiyasu) root yomiyasu SKILL.md ;;
  criteria)
    b=$(root bigdaddy skills/briefing/SKILL.md)
    p=$(root pstack skills/poteto-mode/SKILL.md)
    PSTACK_POTETO_SKILL="$p/skills/poteto-mode/SKILL.md" exec sh "$b/skills/jev-gates/scripts/route-playbook.sh" --criteria
    ;;
  *) echo "usage: resolve.sh bigdaddy|pstack|yomiyasu|criteria" >&2; exit 2 ;;
esac
