#!/bin/sh
# 最終 PR の本文にある状態の JSON（`## 指示書の状態` 節の最初の ```json ブロック）を読み書きし、節を足す。
# 使い方:
#   brief-state.sh [-R <owner/repo>] get <PR>
#   brief-state.sh [-R <owner/repo>] set <PR> <jq のフィルタ> [jq に渡す引数 ...]
#   brief-state.sh [-R <owner/repo>] append <PR> <見出し> <ファイル>
# get は JSON を整形して出す。set は JSON に jq を当て、形（最上位 5 キーと briefs の各要素 9 キー）を確かめてから、
# ブロックの中だけを置き換えて渡し、読み直して一致を確かめる。append は `## <見出し>` の節の末尾にファイルの中身を足す
# （節が無ければ本文の末尾に節ごと足す）。例:
#   brief-state.sh set 8935 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id corporate-home-grants-05
# 終了コード: 0 成功、1 本文の問題（理由を標準エラーに 1 行）、2 使い方の誤り。1 と 2 では、読み直し以外で `gh pr edit` を呼ばない。
set -eu

STATE_HEADING='## 指示書の状態'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' INT TERM HUP

fail1() { echo "brief-state: $1" >&2; exit 1; }
fail2() { echo "brief-state: $1（使い方は $0 の冒頭）" >&2; exit 2; }

repo=
if [ "${1:-}" = "-R" ]; then
  [ $# -ge 2 ] && [ -n "$2" ] || fail2 "-R に owner/repo が要る"
  repo=$2
  shift 2
fi
[ $# -ge 2 ] || fail2 "コマンドと PR 番号が要る"
cmd=$1
pr=$2
shift 2
[ -n "$pr" ] || fail2 "PR 番号が空"

gh_pr() {
  sub=$1
  shift
  if [ -n "$repo" ]; then gh pr "$sub" "$@" -R "$repo"; else gh pr "$sub" "$@"; fi
}

# gh の -q は文字列の後ろに改行を 1 つ足すので、1 つだけ外して本文そのものにする
read_body() {
  gh_pr view "$pr" --json body -q .body > "$tmp/raw" || fail1 "PR $pr の本文を読めない"
  size=$(wc -c < "$tmp/raw" | tr -d ' ')
  if [ "$size" -gt 0 ] && [ "$(tail -c 1 "$tmp/raw" | od -An -tx1 | tr -d ' \n')" = 0a ]; then
    if [ "$size" -eq 1 ]; then : > "$1"; else dd if="$tmp/raw" of="$1" bs=$((size - 1)) count=1 2>/dev/null; fi
  else
    cp "$tmp/raw" "$1"
  fi
}

# 見出しの数え方の共通部分（awk）。行ごとに <details の数から </details> の数を引いて depth に足す（行頭に限らない、大文字小文字は区別しない）。
# コードブロックの中と <details> の中の `## ` は見出しとして数えない（指示書の全文が <details> に入るため）。行末の CR は無視する
AWK_COMMON='
  function cnt(s, pat,   n) { n = 0; while (match(s, pat)) { n++; s = substr(s, RSTART + RLENGTH) } return n }
  function delta(s) { s = tolower(s); return cnt(s, "<details") - cnt(s, "</details>") }
  function step(s) { before = depth; depth += delta(s); if (depth < 0) depth = 0; return before }
'

# 状態の節にある最初の ```json ブロックの、開きと閉じのフェンスの行番号を「開き 閉じ」で出す
locate_state() {
  H=$STATE_HEADING awk "$AWK_COMMON"'
    { sub(/\r$/, "") }
    open { if ($0 == "```") { print open, NR; found = 1; exit } next }
    /^```/ {
      if (!infence && insec && $0 == "```json") { open = NR; next }
      infence = !infence; next
    }
    infence { next }
    step($0) > 0 { next }
    /^## / { if (insec) exit; if ($0 == ENVIRON["H"]) insec = 1 }
    END { exit found ? 0 : 1 }
  ' "$1"
}

# 見出しの行番号、節の最後の空でない行の番号を「見出し 最後 次の見出し」で出す（次の見出しが無ければ 0）
locate_section() {
  H="## $2" awk "$AWK_COMMON"'
    { sub(/\r$/, "") }
    /^```/ { infence = !infence; if (insec) { last = NR }; next }
    infence { if (insec && $0 !~ /^[[:space:]]*$/) last = NR; next }
    step($0) > 0 { if (insec && $0 !~ /^[[:space:]]*$/) last = NR; next }
    /^## / {
      if (insec) { nxt = NR; exit }
      if ($0 == ENVIRON["H"]) { insec = 1; head = NR; last = NR }
      next
    }
    insec && $0 !~ /^[[:space:]]*$/ { last = NR }
    END { if (!head) exit 1; print head, last, nxt + 0 }
  ' "$1"
}

# 読み直しの比較用。CR と、末尾の空行を落とす
normalize() {
  tr -d '\r' < "$1" | awk '{ l[NR] = $0 } END { n = NR; while (n > 0 && l[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print l[i] }'
}

shape_filter='
  def keys5: ["topic","design","qa","reason","briefs"];
  def keys9: ["id","depends","state","session","pr","qa","card","started_at","reason"];
  length == 1 and (.[0]
    | type == "object"
    and ((keys5 - keys) == [])
    and (.briefs | type == "array")
    and (.briefs | all(type == "object" and ((keys9 - keys) == []))))
'

# 本文ファイルから状態の JSON を取り出し、形を確かめて $2 に書く
extract_state() {
  range=$(locate_state "$1") || fail1 "本文に「$STATE_HEADING」節の \`\`\`json ブロックが無い"
  open=${range% *}
  close=${range#* }
  sed -n "$((open + 1)),$((close - 1))p" "$1" > "$tmp/state.raw"
  jq . "$tmp/state.raw" > "$2" 2>/dev/null || fail1 "状態の JSON を読めない"
}

check_shape() {
  jq -es "$shape_filter" "$1" >/dev/null 2>&1 || fail1 "$2"
}

case "$cmd" in
  get)
    [ $# -eq 0 ] || fail2 "get に余分な引数がある"
    read_body "$tmp/body"
    extract_state "$tmp/body" "$tmp/state.json"
    cat "$tmp/state.json"
    ;;
  set)
    [ $# -ge 1 ] && [ -n "$1" ] || fail2 "set に jq のフィルタが要る"
    filter=$1
    shift
    read_body "$tmp/body"
    extract_state "$tmp/body" "$tmp/state.json"
    jq "$@" "$filter" "$tmp/state.json" > "$tmp/new.raw" 2>"$tmp/jq.err" || fail1 "jq が失敗した: $(head -n 1 "$tmp/jq.err")"
    check_shape "$tmp/new.raw" "jq の結果が状態の形（最上位 5 キーと briefs の各要素 9 キー、briefs は配列）を満たさない"
    jq . "$tmp/new.raw" > "$tmp/new.json"
    range=$(locate_state "$tmp/body")
    open=${range% *}
    close=${range#* }
    {
      head -n "$open" "$tmp/body"
      cat "$tmp/new.json"
      tail -n +"$close" "$tmp/body"
    } > "$tmp/new.body"
    gh_pr edit "$pr" --body-file "$tmp/new.body" >/dev/null || fail1 "gh pr edit が失敗した"
    read_body "$tmp/after"
    extract_state "$tmp/after" "$tmp/after.json"
    jq -S . "$tmp/new.json" > "$tmp/want.sorted"
    jq -S . "$tmp/after.json" > "$tmp/got.sorted"
    cmp -s "$tmp/want.sorted" "$tmp/got.sorted" || fail1 "書いたあとの読み直しが一致しない（PR $pr の状態の JSON を確かめる）"
    cat "$tmp/new.json" || true
    ;;
  append)
    [ $# -eq 2 ] || fail2 "append には見出しとファイルが要る"
    heading=$1
    file=$2
    [ -n "$heading" ] || fail2 "見出しが空"
    [ -f "$file" ] && [ -r "$file" ] || fail2 "ファイル $file を読めない"
    [ -s "$file" ] || fail2 "ファイル $file が空"
    cp "$file" "$tmp/content"
    if [ "$(tail -c 1 "$tmp/content" | od -An -tx1 | tr -d ' \n')" != 0a ]; then printf '\n' >> "$tmp/content"; fi
    read_body "$tmp/body"
    total=$(wc -l < "$tmp/body" | tr -d ' ')
    if [ -s "$tmp/body" ] && [ "$(tail -c 1 "$tmp/body" | od -An -tx1 | tr -d ' \n')" != 0a ]; then total=$((total + 1)); fi
    if range=$(locate_section "$tmp/body" "$heading"); then
      last=$(echo "$range" | cut -d' ' -f2)
      {
        head -n "$last" "$tmp/body"
        if [ "$last" -eq "$total" ] && [ "$(tail -c 1 "$tmp/body" | od -An -tx1 | tr -d ' \n')" != 0a ]; then printf '\n'; fi
        printf '\n'
        cat "$tmp/content"
        tail -n +"$((last + 1))" "$tmp/body"
      } > "$tmp/new.body"
    else
      {
        cat "$tmp/body"
        if [ -s "$tmp/body" ]; then
          if [ "$(tail -c 1 "$tmp/body" | od -An -tx1 | tr -d ' \n')" != 0a ]; then printf '\n'; fi
          if [ -n "$(tail -n 1 "$tmp/body" | tr -d '[:space:]')" ]; then printf '\n'; fi
        fi
        printf '## %s\n\n' "$heading"
        cat "$tmp/content"
      } > "$tmp/new.body"
    fi
    gh_pr edit "$pr" --body-file "$tmp/new.body" >/dev/null || fail1 "gh pr edit が失敗した"
    read_body "$tmp/after"
    normalize "$tmp/new.body" > "$tmp/want.norm"
    normalize "$tmp/after" > "$tmp/got.norm"
    cmp -s "$tmp/want.norm" "$tmp/got.norm" || fail1 "書いたあとの読み直しが一致しない（PR $pr の「## $heading」節を確かめる。再実行すると二重に足される）"
    ;;
  *)
    fail2 "知らないコマンド: $cmd"
    ;;
esac
