#!/bin/sh
# brief-state.sh を、本文をファイルに持つ偽の gh で確かめる。本物の gh も鍵も要らない。
# 使い方: sh tests/brief-state/run.sh
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
script="$root/plugins/bigdaddy/skills/briefing/scripts/brief-state.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; failed=1; }

fakebin="$tmp/bin"
mkdir -p "$fakebin"
cat > "$fakebin/gh" <<'EOF'
#!/bin/sh
# 偽の gh。FAKE_GH_BODY のファイルが PR の本文。pr view は本物の gh の -q .body と同じく本文の後ろに改行を 1 つ足す。
# pr edit は --body-file の中身を本文にする。FAKE_GH_EDIT_CORRUPT=1 のときは、本文を書き換えず（変更が反映されない PR）成功を返す。
echo "gh $*" >> "$FAKE_GH_LOG"
[ "$1 $2" = "pr view" ] && { cat "$FAKE_GH_BODY"; echo; exit 0; }
if [ "$1 $2" = "pr edit" ]; then
  [ "${FAKE_GH_EDIT_CORRUPT:-}" = 1 ] && exit 0
  while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && { cp "$2" "$FAKE_GH_BODY"; exit 0; }; shift; done
fi
exit 1
EOF
chmod +x "$fakebin/gh"
export FAKE_GH_BODY="$tmp/body" FAKE_GH_LOG="$tmp/log"

run_corrupt() { ( FAKE_GH_EDIT_CORRUPT=1; export FAKE_GH_EDIT_CORRUPT; run "$@" ); }
run() { PATH="$fakebin:$PATH" sh "$script" "$@"; }
edits() { grep -c '^gh pr edit' "$FAKE_GH_LOG" || true; }
reset() { : > "$FAKE_GH_LOG"; cat > "$FAKE_GH_BODY"; cp "$FAKE_GH_BODY" "$tmp/orig"; }

SB='<!-- brief-state:begin -->'
SE='<!-- brief-state:end -->'
state='{"topic":"topic/x","design":null,"briefs":[{"id":"x-01","depends":[],"state":"未着手","session":null,"pr":null,"qa":"未","card":null,"started_at":null,"reason":null}],"qa":"未実施","reason":null}'

state_block() { printf '%s\n' "$SB" '```json'; printf '%s\n' "$state"; printf '%s\n' '```' "$SE"; }

# 本文の形: 状態の節、マーカー付きの節 2 つ、マーカーの無い古い節、<details> の中の指示書の写し（見出し・状態の節の写し・JSON の写しを含む）
make_body() {
  printf '%s\n' '## 概要' '' '説明です。`<details>` で折りたたむ。閉じは `</details>` と書く。' '' '## 指示書の状態' ''
  state_block
  printf '%s\n' '' '## 判断の記録（親）' '<!-- brief-section:begin 判断の記録（親） -->' '' '- 親の決定 1' '' '<!-- brief-section:end 判断の記録（親） -->' ''
  printf '%s\n' '<details><summary>1 行</summary>詳細</details>' '' '<details>' '<summary>指示書 x-01</summary>' '' '## 指示書（briefing から）' '### なぜ' '閉じは `</details>` で書く' '' '```' '## 指示書の状態' '```' '' '```json'
  printf '%s\n' "$state"
  printf '%s\n' '```' '' '</details>' '' '## 古い節' '' '- マーカーが無い' '' '## 最後の節' '<!-- brief-section:begin 最後の節 -->' '' '末尾です。' '<!-- brief-section:end 最後の節 -->'
}

block_lines() { awk '/^```json$/ && !o {o=NR} /^```$/ && o && !c {c=NR} END{print o, c}' "$1"; }
outside() { o=$(block_lines "$1" | cut -d' ' -f1); c=$(block_lines "$1" | cut -d' ' -f2); { head -n "$o" "$1"; tail -n +"$c" "$1"; }; }

expect_exit() {
  name=$1; want=$2; shift 2
  run "$@" >/dev/null 2>"$tmp/err"; code=$?
  if [ "$code" = "$want" ] && [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ]; then pass "$name"; else fail "$name (exit $code, stderr: $(cat "$tmp/err"))"; fi
  [ "$(edits)" = 0 ] || fail "$name: gh pr edit was called"
}

# get
make_body | reset
out=$(run get 7); code=$?
if [ "$code" = 0 ] && [ "$(printf '%s' "$out" | jq -c .)" = "$state" ]; then pass "get prints the state JSON"; else fail "get prints the state JSON (exit $code)"; fi
[ "$(edits)" = 0 ] && pass "get does not edit" || fail "get does not edit"

printf '%s\n' '## 指示書の状態' '' '```json' "$state" '```' | reset
expect_exit "get: no markers exits 1" 1 get 7
{ printf '%s\n' "$SB" '```json'; printf '%s\n' "$state" '```'; } | reset
expect_exit "get: only the begin marker exits 1" 1 get 7
{ state_block; state_block; } | reset
expect_exit "get: two pairs of markers exits 1" 1 get 7
{ printf '%s\n' "$SE" '```json'; printf '%s\n' "$state" '```' "$SB"; } | reset
expect_exit "get: markers in reverse order exits 1" 1 get 7
printf '%s\n' "$SB" '' "$state" '' "$SE" | reset
expect_exit "get: no fence between the markers exits 1" 1 get 7
{ printf '%s\n' "$SB" '```json'; printf '%s\n' "$state" '```' '```json' "$state" '```' "$SE"; } | reset
expect_exit "get: two fences between the markers exits 1" 1 get 7
printf '%s\n' "$SB" '```json' '{"topic": ' '```' "$SE" | reset
expect_exit "get: broken JSON exits 1" 1 get 7
{ printf '%s\n' "$SB" '```json'; printf '%s\n' "$state" '```' "$SE" "$SB" "$SE"; } | reset
expect_exit "get: a second begin and end pair elsewhere exits 1" 1 get 7
{ printf '%s\n' "ここに \`$SB\` と書く"; state_block; } | reset
out=$(run get 7); code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | jq -c .)" = "$state" ] && pass "get: a marker text inside inline code is not a marker" || fail "get: marker text in inline code (exit $code)"
{ printf '%s\n' "  $SB  "; printf '%s\r\n' '```json'; printf '%s\r\n' "$state"; printf '%s\r\n' '```'; printf '%s\r\n' "$SE"; } | reset
out=$(run get 7); code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | jq -c .)" = "$state" ] && pass "get: surrounding spaces and CR are ignored" || fail "get: spaces and CR (exit $code)"

# set: ブロックの中だけが変わる。写し（<details> の中）の JSON と、本文の地の文のタグ名には影響されない
make_body | reset
out=$(run set 7 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id x-01); code=$?
if [ "$code" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.briefs[0].state')" = マージ済み ] && [ "$(run get 7 | jq -r '.briefs[0].state')" = マージ済み ]; then pass "set changes the state and prints it"; else fail "set changes the state and prints it (exit $code)"; fi
outside "$tmp/orig" > "$tmp/o1"; outside "$FAKE_GH_BODY" > "$tmp/o2"
if ! cmp -s "$tmp/orig" "$FAKE_GH_BODY"; then pass "set changed the block"; else fail "set changed nothing"; fi
cmp -s "$tmp/o1" "$tmp/o2" && pass "set leaves every byte outside the block unchanged (details copy and inline tags included)" || fail "set leaves every byte outside the block unchanged"
[ "$(grep -c '未着手' "$FAKE_GH_BODY")" = 1 ] && pass "set did not touch the JSON copy inside <details>" || fail "set touched the JSON copy inside <details>"

cp "$FAKE_GH_BODY" "$tmp/once"
run set 7 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id x-01 >/dev/null
cmp -s "$tmp/once" "$FAKE_GH_BODY" && pass "same set twice gives the same body" || fail "same set twice gives the same body"

printf '%s' "$(make_body)" | reset
run set 7 '.qa="実施中"' >/dev/null; code=$?
outside "$tmp/orig" > "$tmp/o1"; outside "$FAKE_GH_BODY" > "$tmp/o2"
if [ "$code" = 0 ] && cmp -s "$tmp/o1" "$tmp/o2" && [ "$(last_hex=$(tail -c 1 "$FAKE_GH_BODY" | od -An -tx1 | tr -d ' \n'); echo "$last_hex")" != 0a ]; then pass "set on a body without a trailing newline keeps the outside bytes"; else fail "set on a body without a trailing newline (exit $code)"; fi

make_body | reset
expect_exit "set: jq syntax error exits 1" 1 set 7 '.briefs['
expect_exit "set: deleting a key exits 1" 1 set 7 'del(.qa)'
expect_exit "set: briefs not an array exits 1" 1 set 7 '.briefs={}'
expect_exit "set: deleting a briefs key exits 1" 1 set 7 'del(.briefs[0].card)'
expect_exit "set: briefs element not an object exits 1" 1 set 7 '.briefs=[1]'
expect_exit "set: filter yielding two values exits 1" 1 set 7 '., .'
cmp -s "$tmp/orig" "$FAKE_GH_BODY" && pass "rejected set leaves the body untouched" || fail "rejected set leaves the body untouched"
{ make_body; state_block; } | reset
expect_exit "set: a second pair of markers exits 1" 1 set 7 '.qa="済"'

make_body | reset
run_corrupt set 7 '.qa="実施中"' >/dev/null 2>"$tmp/err"; code=$?
if [ "$code" = 1 ] && [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ]; then pass "set: mismatch after write exits 1"; else fail "set: mismatch after write exits 1 (exit $code)"; fi

make_body | reset
sh -c 'PATH="$1:$PATH" sh "$2" set 7 ".qa=\"済2\"" >&-' sh "$fakebin" "$script" 2>/dev/null; code=$?
[ "$code" = 0 ] && grep -q '済2' "$FAKE_GH_BODY" && pass "set exits 0 when stdout is closed after the write" || fail "set with closed stdout (exit $code)"

# append: マーカーの間の末尾に足す
printf '%s\n' '- 追記 1' '- 追記 2' > "$tmp/add"
make_body | reset
run append 7 '判断の記録（親）' "$tmp/add" >/dev/null; code=$?
expected=$(make_body | awk -v a1='- 追記 1' -v a2='- 追記 2' '/^<!-- brief-section:end 判断の記録（親） -->$/ { print a1; print a2 } { print }')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append into a middle section lands just before its end marker" || fail "append into a middle section (exit $code)"

make_body | reset
run append 7 '最後の節' "$tmp/add" >/dev/null; code=$?
expected=$(make_body | awk '/^<!-- brief-section:end 最後の節 -->$/ { print ""; print "- 追記 1"; print "- 追記 2" } { print }')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append into the last section" || fail "append into the last section (exit $code)"

make_body | reset
run append 7 '新しい節' "$tmp/add" >/dev/null; code=$?
expected=$(cat "$tmp/orig"; printf '\n## 新しい節\n<!-- brief-section:begin 新しい節 -->\n\n%s\n%s\n<!-- brief-section:end 新しい節 -->\n' '- 追記 1' '- 追記 2')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append creates a missing section with markers at the end" || fail "append creates a missing section (exit $code)"

make_body | reset
run append 7 '新しい節' "$tmp/add" >/dev/null
run append 7 '新しい節' "$tmp/add" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '^## 新しい節$' "$FAKE_GH_BODY")" = 1 ] && [ "$(grep -c '追記 1' "$FAKE_GH_BODY")" = 2 ] && pass "append twice adds to the section it created (one heading)" || fail "append twice (exit $code)"

printf '%s' "$(make_body)" | reset
run append 7 '最後の節' "$tmp/add" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '追記 2' "$FAKE_GH_BODY")" = 1 ] && pass "append to a body without a trailing newline" || fail "append to a body without a trailing newline (exit $code)"

# append: 見出しと <details> を含む中身、CRLF の本文
printf '%s\n' '<details>' '<summary>指示書 x-02</summary>' '' '## 指示書（briefing から）' '理由 2 `</details>`' '</details>' > "$tmp/add2"
make_body | reset
run append 7 '判断の記録（親）' "$tmp/add2" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '指示書 x-02' "$FAKE_GH_BODY")" = 1 ] && pass "append of content with headings and <details>" || fail "append of content with headings (exit $code)"
make_body | sed 's/$/\r/' | reset
run append 7 '判断の記録（親）' "$tmp/add" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '判断の記録（親）' "$FAKE_GH_BODY")" = 3 ] && [ "$(grep -c '^## 判断の記録' "$FAKE_GH_BODY")" = 1 ] && pass "append on a CRLF body adds to the existing section" || fail "append on a CRLF body (exit $code)"

# append: 中身にマーカー行がある、見出しに改行がある
make_body | reset
printf '%s\n' 'quote:' '<!-- brief-section:end 最後の節 -->' > "$tmp/bad1"
expect_exit "append: content with this section's end marker exits 1 before writing" 1 append 7 '最後の節' "$tmp/bad1"
printf '%s\n' '  <!-- brief-section:begin 別の節 -->  ' > "$tmp/bad2"
expect_exit "append: content with another section's marker exits 1" 1 append 7 '最後の節' "$tmp/bad2"
printf '%s\n' '```' "$SB" '```' > "$tmp/bad3"
expect_exit "append: content with a state marker exits 1" 1 append 7 '新しい節' "$tmp/bad3"
printf '%s\n' "インラインなら \`$SB\` は足せる" > "$tmp/ok1"
run append 7 '最後の節' "$tmp/ok1" >/dev/null; code=$?
[ "$code" = 0 ] && run get 7 >/dev/null && pass "append: a marker text inside inline code is allowed and the state stays readable" || fail "append: inline marker text (exit $code)"
make_body | reset
expect_exit "append: heading with a newline exits 2" 2 append 7 "$(printf 'a\nb')" "$tmp/add"
expect_exit "append: heading containing --> exits 2" 2 append 7 'a --> b' "$tmp/add"

# append: 拒否
make_body | reset
expect_exit "append: legacy section without markers exits 1" 1 append 7 '古い節' "$tmp/add"
cmp -s "$tmp/orig" "$FAKE_GH_BODY" && pass "append to a legacy section leaves the body untouched" || fail "append to a legacy section leaves the body untouched"
{ make_body; printf '%s\n' '<!-- brief-section:begin 片方 -->'; } | reset
expect_exit "append: only a begin marker exits 1" 1 append 7 '片方' "$tmp/add"
{ make_body; printf '%s\n' '<!-- brief-section:end 逆 -->' '<!-- brief-section:begin 逆 -->'; } | reset
expect_exit "append: markers in reverse order exits 1" 1 append 7 '逆' "$tmp/add"
{ make_body; printf '%s\n' '<!-- brief-section:begin 最後の節 -->' '<!-- brief-section:end 最後の節 -->'; } | reset
expect_exit "append: two pairs of markers exits 1" 1 append 7 '最後の節' "$tmp/add"

make_body | reset
run_corrupt append 7 '最後の節' "$tmp/add" >/dev/null 2>&1; code=$?
[ "$code" = 1 ] && pass "append: content missing after write exits 1" || fail "append: content missing after write (exit $code)"

# -R が view と edit の両方に渡る
make_body | reset
run -R owner/repo set 7 '.qa="実施中"' >/dev/null
if grep '^gh pr view' "$FAKE_GH_LOG" | grep -q -- '-R owner/repo' && grep '^gh pr edit' "$FAKE_GH_LOG" | grep -q -- '-R owner/repo' && ! grep '^gh pr' "$FAKE_GH_LOG" | grep -vq -- '-R owner/repo'; then pass "-R reaches pr view and pr edit (set)"; else fail "-R reaches pr view and pr edit (set)"; fi
make_body | reset
run -R owner/repo append 7 '最後の節' "$tmp/add" >/dev/null
if grep '^gh pr edit' "$FAKE_GH_LOG" | grep -q -- '-R owner/repo' && ! grep '^gh pr' "$FAKE_GH_LOG" | grep -vq -- '-R owner/repo'; then pass "-R reaches pr view and pr edit (append)"; else fail "-R reaches pr view and pr edit (append)"; fi

# 使い方の誤り
make_body | reset
expect_exit "no arguments exits 2" 2
expect_exit "missing PR exits 2" 2 get
expect_exit "unknown command exits 2" 2 frob 7
expect_exit "set without a filter exits 2" 2 set 7
expect_exit "append without a file exits 2" 2 append 7 '見出し'
expect_exit "append with a missing file exits 2" 2 append 7 '見出し' "$tmp/none"
expect_exit "-R without a value exits 2" 2 -R
: > "$tmp/empty"
expect_exit "append with an empty file exits 2" 2 append 7 '見出し' "$tmp/empty"

[ "$failed" = 0 ] && echo "all passed" || { echo "some failed"; exit 1; }
