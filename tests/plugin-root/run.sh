#!/bin/sh
# scripts/plugin-root.sh が、入れ方ごとの置き場所から pstack と bigdaddy を見つけるかと、SessionStart の文脈にその場所が出るかを確かめる。
# 使い方: sh tests/plugin-root/run.sh
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; }

# bigdaddy を $1 に置き、そこから plugin-root.sh と session-start.sh を動かせるようにする
place() {
  mkdir -p "$1"
  cp -R "$root/plugins/bigdaddy/scripts" "$root/plugins/bigdaddy/hooks" "$1/"
}
expect() {
  name=$1 want=$2; shift 2
  got=$("$@" 2>/dev/null); code=$?
  if [ "$code" = 0 ] && [ "$got" = "$want" ]; then pass "$name"; else fail "$name (exit $code, got: $got, want: $want)"; fi
}

# 1. claude.ai から同期した置き場所: 動いている bigdaddy の隣の pstack を返す。installed_plugins.json に別の場所があっても隣を先に見る
h="$tmp/synced-home"
place "$h/.claude/plugins/synced/org/bigdaddy"
mkdir -p "$h/.claude/plugins/synced/org/pstack/skills/poteto-mode" "$h/elsewhere/pstack/skills"
jq -n --arg p "$h/elsewhere/pstack" '{plugins: {"pstack@bigdaddy": [{installPath: $p}]}}' > "$h/.claude/plugins/installed_plugins.json"
expect "synced: sibling pstack" "$h/.claude/plugins/synced/org/pstack" env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/synced/org/bigdaddy/scripts/plugin-root.sh" pstack
expect "synced: bigdaddy is itself" "$h/.claude/plugins/synced/org/bigdaddy" env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/synced/org/bigdaddy/scripts/plugin-root.sh" bigdaddy

# 1b. 隣に pstack が無ければ、別の組織の synced から探す
h="$tmp/synced-other"
place "$h/.claude/plugins/synced/org1/bigdaddy"
mkdir -p "$h/.claude/plugins/synced/org2/pstack/skills"
expect "synced: pstack in another org folder" "$h/.claude/plugins/synced/org2/pstack" env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/synced/org1/bigdaddy/scripts/plugin-root.sh" pstack

# 2. claude plugin install で入れた置き場所: installed_plugins.json の installPath
h="$tmp/install-home"
place "$h/.claude/plugins/cache/bigdaddy/bigdaddy/0.15.0"
mkdir -p "$h/.claude/plugins/cache/bigdaddy/pstack/0.2.0/skills" "$h/.claude/plugins/cache/bigdaddy/pstack/0.10.0/skills"
jq -n --arg p "$h/.claude/plugins/cache/bigdaddy/pstack/0.2.0" '{plugins: {"pstack@bigdaddy": [{installPath: $p}]}}' > "$h/.claude/plugins/installed_plugins.json"
expect "installed: installPath wins over a newer cache" "$h/.claude/plugins/cache/bigdaddy/pstack/0.2.0" env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/cache/bigdaddy/bigdaddy/0.15.0/scripts/plugin-root.sh" pstack

# 3. installed_plugins.json が無ければ cache の最新版（版は数字の順で比べる）
rm "$h/.claude/plugins/installed_plugins.json"
expect "cache: newest version" "$h/.claude/plugins/cache/bigdaddy/pstack/0.10.0" env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/cache/bigdaddy/bigdaddy/0.15.0/scripts/plugin-root.sh" pstack

# 4. どこにも無ければ何も出さずに失敗し、SessionStart の文脈はそれを伝える
h="$tmp/empty-home"
place "$h/repo/plugins/bigdaddy"
out=$(env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/repo/plugins/bigdaddy/scripts/plugin-root.sh" pstack 2>/dev/null); code=$?
if [ "$code" != 0 ] && [ -z "$out" ]; then pass "none: exit non-zero with no output"; else fail "none (exit $code, got: $out)"; fi
ctx=$(env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/repo/plugins/bigdaddy/hooks/session-start.sh" </dev/null | jq -r '.hookSpecificOutput.additionalContext')
case "$ctx" in *"pstack の場所が見つからない"*) pass "session-start: says pstack was not found" ;; *) fail "session-start: missing not-found line ($ctx)" ;; esac

# 5. 見つかれば SessionStart の文脈に pstack と bigdaddy の場所が出る
h="$tmp/synced-home"
ctx=$(env -u CLAUDE_CONFIG_DIR HOME="$h" sh "$h/.claude/plugins/synced/org/bigdaddy/hooks/session-start.sh" </dev/null | jq -r '.hookSpecificOutput.additionalContext')
case "$ctx" in
  *"pstack の場所: \`$h/.claude/plugins/synced/org/pstack\`"*"bigdaddy の場所: \`$h/.claude/plugins/synced/org/bigdaddy\`"*) pass "session-start: prints pstack and bigdaddy locations" ;;
  *) fail "session-start: locations ($ctx)" ;;
esac

[ "$failed" = 0 ] && echo "all passed"
exit "$failed"
