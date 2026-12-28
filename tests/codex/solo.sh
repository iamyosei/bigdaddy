#!/bin/sh
set -eu
scripts=$(cd "$(dirname "$0")/../../codex/bigdaddy/scripts" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export TMPDIR="$tmp"
git init -q
printf '仕様\n' > doc
ln -s doc link
printf 'abc\0def' > binary
dd if=/dev/zero bs=16385 count=1 2>/dev/null | tr '\000' a > huge
git add doc link binary huge
touch ignored
echo '実装' | node "$scripts/context.mjs" doc doc > result
tail -1 result | jq -e '. == [{"path":"doc","text":"仕様\n"}]' >/dev/null
for f in ../doc link binary huge ignored; do
  if echo task | node "$scripts/context.mjs" doc "$f" > result 2>/dev/null; then exit 1; fi
  test ! -s result
done
if node "$scripts/checks.mjs" '["node","-e","console.log(123)"]' '["node","-e","console.error(456);process.exit(3)"]' '["no-such-check-bigdaddy"]' > result; then exit 1; fi
jq -se 'sort_by(.index) | length==3 and .[0].ok and (.[0].tail==null) and .[1].code==3 and .[1].tail=="456\n" and (.[2].ok|not)' result >/dev/null
test "$(cat "$(jq -r 'select(.index==0).path' result)")" = 123
node "$scripts/checks.mjs" '["node","-v"]' > result
jq -e '.ok' result >/dev/null
echo "PASS context and independent checks"
echo task | node "$scripts/context.mjs" doc --targets doc absent > result
sed -n '4p' result | jq -e '.node and [.targets[].exists]==[true,false]' >/dev/null
if echo task | node "$scripts/context.mjs" doc --targets link/f > result 2>/dev/null; then exit 1; fi
test ! -s result
if node "$scripts/checks.mjs" '["node","-e","console.log(\"a\".repeat(9000));process.exit(2)"]' > result; then exit 1; fi
jq -e '(.tail | length)==2048' result >/dev/null
test "$(wc -c < "$(jq -r .path result)")" -gt 9000
echo "PASS target metadata and failure log bounds"
# 不正な後続引数があれば最初のコマンドも実行しない。
if node "$scripts/checks.mjs" '["touch","should-not-run"]' '[]' >/dev/null 2>&1; then exit 1; fi
test ! -e should-not-run
node "$scripts/checks.mjs" '["node","-e","console.log(process.argv[1])","$(touch injected)"]' > result
test ! -e injected
test "$(cat "$(jq -r .path result)")" = '$(touch injected)'
echo "PASS validate the batch before starting and preserve literal arguments"
