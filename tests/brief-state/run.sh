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

state='{"topic":"topic/x","design":null,"briefs":[{"id":"x-01","depends":[],"state":"未着手","session":null,"pr":null,"qa":"未","card":null,"started_at":null,"reason":null}],"qa":"未実施","reason":null}'

make_body() {
  printf '%s\n' '## 概要' '' '説明です。' '' '## 指示書の状態' '' '```json'
  printf '%s\n' "$state"
  printf '%s\n' '```' '' '## 判断の記録（親）' '' '- 親の決定 1' '' '<details>' '<summary>指示書 x-01</summary>' '' '```' '## 指示書の状態' '```' '' '</details>' '' '## 最後の節' '' '末尾です。'
}

block_lines() { awk '/^```json$/{o=NR} /^```$/ && o && !c {c=NR} END{print o, c}' "$1"; }
outside() { o=$(block_lines "$1" | cut -d' ' -f1); c=$(block_lines "$1" | cut -d' ' -f2); { head -n "$o" "$1"; tail -n +"$c" "$1"; }; }

# get
make_body | reset
out=$(run get 7); code=$?
if [ "$code" = 0 ] && [ "$(printf '%s' "$out" | jq -c .)" = "$state" ]; then pass "get prints the state JSON"; else fail "get prints the state JSON (exit $code)"; fi
[ "$(edits)" = 0 ] && pass "get does not edit" || fail "get does not edit"

expect_exit() {
  name=$1; want=$2; shift 2
  run "$@" >/dev/null 2>"$tmp/err"; code=$?
  if [ "$code" = "$want" ] && [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ]; then pass "$name"; else fail "$name (exit $code, stderr: $(cat "$tmp/err"))"; fi
  [ "$(edits)" = 0 ] || fail "$name: gh pr edit was called"
}

printf '%s\n' '## 概要' '' '節が無い' | reset
expect_exit "get: no state section exits 1" 1 get 7
printf '%s\n' '## 指示書の状態' '' '文章だけ' '' '## 次' | reset
expect_exit "get: no json block exits 1" 1 get 7
printf '%s\n' '## 指示書の状態' '' '```json' '{"topic": ' '```' | reset
expect_exit "get: broken JSON exits 1" 1 get 7
printf '%s\n' '## 指示書の状態' '' '## 次の節' '' '```json' "$state" '```' | reset
expect_exit "get: block after the next heading is not the state" 1 get 7

# set: ブロックの中だけが変わる
make_body | reset
out=$(run set 7 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id x-01); code=$?
after=$(cat "$FAKE_GH_BODY")
if [ "$code" = 0 ] && printf '%s' "$after" | grep -q 'マージ済み' && [ "$(printf '%s' "$out" | jq -r '.briefs[0].state')" = マージ済み ]; then pass "set changes the state and prints it"; else fail "set changes the state and prints it (exit $code)"; fi
if [ "$(outside "$tmp/orig")" = "$(outside "$FAKE_GH_BODY")" ] && cmp -s "$tmp/orig" "$FAKE_GH_BODY"; then fail "set changed nothing"; else pass "set changed the block"; fi
outside "$tmp/orig" > "$tmp/o1"; outside "$FAKE_GH_BODY" > "$tmp/o2"
cmp -s "$tmp/o1" "$tmp/o2" && pass "set leaves every byte outside the block unchanged" || fail "set leaves every byte outside the block unchanged"

# set: 冪等
cp "$FAKE_GH_BODY" "$tmp/once"
run set 7 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id x-01 >/dev/null
cmp -s "$tmp/once" "$FAKE_GH_BODY" && pass "same set twice gives the same body" || fail "same set twice gives the same body"

# set: 本文が末尾の改行なしでも、ブロックの外は変わらない
printf '%s' "$(make_body)" | reset
run set 7 '.qa="実施中"' >/dev/null; code=$?
outside "$tmp/orig" > "$tmp/o1"; outside "$FAKE_GH_BODY" > "$tmp/o2"
if [ "$code" = 0 ] && cmp -s "$tmp/o1" "$tmp/o2" && [ "$(tail -c 1 "$FAKE_GH_BODY" | od -An -tx1 | tr -d " \n")" != 0a ]; then pass "set on a body without a trailing newline keeps the outside bytes"; else fail "set on a body without a trailing newline (exit $code)"; fi

# set: 拒否
make_body | reset
expect_exit "set: jq syntax error exits 1" 1 set 7 '.briefs[' 
expect_exit "set: deleting a key exits 1" 1 set 7 'del(.qa)'
expect_exit "set: briefs not an array exits 1" 1 set 7 '.briefs={}'
expect_exit "set: deleting a briefs key exits 1" 1 set 7 'del(.briefs[0].card)'
expect_exit "set: briefs element not an object exits 1" 1 set 7 '.briefs=[1]'
expect_exit "set: filter yielding two values exits 1" 1 set 7 '., .'
cmp -s "$tmp/orig" "$FAKE_GH_BODY" && pass "rejected set leaves the body untouched" || fail "rejected set leaves the body untouched"

# set: 読み直しが一致しない
make_body | reset
run_corrupt set 7 '.qa="実施中"' >/dev/null 2>"$tmp/err"; code=$?
if [ "$code" = 1 ] && [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ]; then pass "set: mismatch after write exits 1"; else fail "set: mismatch after write exits 1 (exit $code)"; fi

# append
sec_mid() { make_body; }
make_body | reset
printf '%s\n' '- 追記 1' '- 追記 2' > "$tmp/add"
run append 7 '判断の記録（親）' "$tmp/add" >/dev/null; code=$?
expected=$(printf '%s\n' '## 概要' '' '説明です。' '' '## 指示書の状態' '' '```json' "$state" '```' '' '## 判断の記録（親）' '' '- 親の決定 1' '' '<details>' '<summary>指示書 x-01</summary>' '' '```' '## 指示書の状態' '```' '' '</details>' '' '- 追記 1' '- 追記 2' '' '## 最後の節' '' '末尾です。')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append into a middle section" || fail "append into a middle section (exit $code)"

make_body | reset
run append 7 '最後の節' "$tmp/add" >/dev/null; code=$?
expected=$(cat "$tmp/orig"; printf '\n%s\n%s\n' '- 追記 1' '- 追記 2')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append into the last section" || fail "append into the last section (exit $code)"

make_body | reset
run append 7 '新しい節' "$tmp/add" >/dev/null; code=$?
expected=$(cat "$tmp/orig"; printf '\n## 新しい節\n\n%s\n%s\n' '- 追記 1' '- 追記 2')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append creates a missing section at the end" || fail "append creates a missing section (exit $code)"

make_body | reset
run append 7 '最後の節' "$tmp/add" >/dev/null
run append 7 '最後の節' "$tmp/add" >/dev/null
[ "$(grep -c '追記 1' "$FAKE_GH_BODY")" = 2 ] && pass "append keeps the original text and adds in order" || fail "append twice"

printf '%s' "$(make_body)" | reset
run append 7 '最後の節' "$tmp/add" >/dev/null; code=$?
[ "$code" = 0 ] && head -c "$(wc -c < "$tmp/orig" | tr -d ' ')" "$FAKE_GH_BODY" | cmp -s - "$tmp/orig" && pass "append to a body without a trailing newline keeps the original prefix" || fail "append to a body without a trailing newline (exit $code)"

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

# CRLF の本文で、append は既存の節に足し、節を増やさない
printf '## 概要\r\n\r\n説明\r\n\r\n## 人間が確かめること\r\n\r\n- [ ] 既存\r\n\r\n## 最後\r\n\r\n末尾\r\n' | reset
printf '%s\n' '- [ ] 追加' > "$tmp/add1"
run append 7 '人間が確かめること' "$tmp/add1" >/dev/null; code=$?
if [ "$code" = 0 ] && [ "$(grep -c '人間が確かめること' "$FAKE_GH_BODY")" = 1 ] && [ "$(grep -n '追加' "$FAKE_GH_BODY" | cut -d: -f1)" = 9 ]; then pass "append on a CRLF body adds to the existing section"; else fail "append on a CRLF body (exit $code)"; fi

# <details> の中の囲みの無い見出しは、節の境目ではない
details_body() {
  printf '%s\n' '## 指示書の状態' '' '```json'
  printf '%s\n' "$state"
  printf '%s\n' '```' '' '## 人間が確かめること' '' '- [ ] 既存' '' '## 指示書' '' '<details>' '<summary>指示書 x-01</summary>' '' '## 指示書（briefing から）' '### なぜ' '理由' '</details>' '' '## 最後' '' '末尾'
}
details_body | reset
run append 7 '人間が確かめること' "$tmp/add1" >/dev/null; code=$?
expected=$(printf '%s\n' '## 指示書の状態' '' '```json' "$state" '```' '' '## 人間が確かめること' '' '- [ ] 既存' '' '- [ ] 追加' '' '## 指示書' '' '<details>' '<summary>指示書 x-01</summary>' '' '## 指示書（briefing から）' '### なぜ' '理由' '</details>' '' '## 最後' '' '末尾')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append stays out of a following <details> block" || fail "append before a <details> block (exit $code)"
details_body | reset
printf '%s\n' '<details>' '<summary>指示書 x-02</summary>' '' '## 指示書（briefing から）' '理由 2' '</details>' > "$tmp/add2"
run append 7 '指示書' "$tmp/add2" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '指示書 x-0' "$FAKE_GH_BODY")" = 2 ] && [ "$(awk '/x-02/{f=1} f&&/## 最後/{print "late"; exit}' "$FAKE_GH_BODY")" = late ] && pass "append of a <details> block with a heading inside lands after the existing ones" || fail "append of a <details> block (exit $code)"
details_body | reset
printf '%s\n' '## 新しい見出し付きの中身' '本文' > "$tmp/add3"
run append 7 '最後' "$tmp/add3" >/dev/null; code=$?
[ "$code" = 0 ] && pass "append of content with its own heading succeeds" || fail "append of content with its own heading (exit $code)"

# 1 行に収まった <details>…</details>（再現 1・2、1 行に 2 組、閉じて開く行）と、別の行に開閉がある既存の形
printf '%s\n' '## 人間が確かめること' '' '- [ ] 既存' '<details><summary>ログ</summary>詳細</details>' '' '## 最後' '' '末尾' | reset
run append 7 '人間が確かめること' "$tmp/add1" >/dev/null; code=$?
expected=$(printf '%s\n' '## 人間が確かめること' '' '- [ ] 既存' '<details><summary>ログ</summary>詳細</details>' '' '- [ ] 追加' '' '## 最後' '' '末尾')
[ "$code" = 0 ] && [ "$(cat "$FAKE_GH_BODY")" = "$expected" ] && pass "append: one-line <details> in the target section" || fail "append: one-line <details> in the target section (exit $code)"
printf '%s\n' '## 概要' '<details><summary>a</summary>b</details>' '' '## 人間が確かめること' '' '- [ ] 既存' '' '## 最後' '' '末尾' | reset
run append 7 '人間が確かめること' "$tmp/add1" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '## 人間が確かめること' "$FAKE_GH_BODY")" = 1 ] && [ "$(grep -n '追加' "$FAKE_GH_BODY" | cut -d: -f1)" = 8 ] && pass "append: one-line <details> before the target section" || fail "append: one-line <details> before the target section (exit $code)"
printf '%s\n' '## 概要' '<details>a</details> <DETAILS>b</Details>' '</details><details>' '## 内側' '</details>' '' '## 人間が確かめること' '' '- [ ] 既存' '' '## 最後' | reset
run append 7 '人間が確かめること' "$tmp/add1" >/dev/null; code=$?
[ "$code" = 0 ] && [ "$(grep -c '## 人間が確かめること' "$FAKE_GH_BODY")" = 1 ] && [ "$(grep -n '追加' "$FAKE_GH_BODY" | cut -d: -f1)" = 11 ] && pass "append: two pairs on one line and a close-then-open line keep the depth right" || fail "append: two pairs on one line (exit $code)"
{ printf '%s\n' '<details><summary>a</summary>b</details>' ''; make_body; } | reset
run set 7 '.qa="実施中"' >/dev/null; code=$?
[ "$code" = 0 ] && grep -q '実施中' "$FAKE_GH_BODY" && pass "set: one-line <details> before the state section" || fail "set: one-line <details> before the state section (exit $code)"

# 書き込みのあとに標準出力へ書けなくても、exit 0
make_body | reset
sh -c 'PATH="$1:$PATH" sh "$2" set 7 ".qa=\"済2\"" >&-' sh "$fakebin" "$script" 2>/dev/null; code=$?
[ "$code" = 0 ] && grep -q '済2' "$FAKE_GH_BODY" && pass "set exits 0 when stdout is closed after the write" || fail "set with closed stdout (exit $code)"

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
