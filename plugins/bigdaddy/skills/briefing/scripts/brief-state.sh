#!/bin/sh
# 最終 PR の本文にある状態の JSON を読み書きし、節を足す。目印は、スクリプトが書く HTML コメントのマーカー行だけ。
# 見出しや <details>、コードフェンスの入れ子は解釈しない。
#   状態の JSON: 行全体が <!-- brief-state:begin --> と <!-- brief-state:end --> の 2 行の間に、```json のフェンスが 1 組
#   足す節: 行全体が <!-- brief-section:begin <見出し> --> と <!-- brief-section:end <見出し> --> の 2 行の間
# マーカーは、本文の中で行全体の完全一致（前後の空白と CR は除く）で探す。ちょうど 1 組で、begin が先でなければ exit 1。
# 使い方:
#   brief-state.sh [-R <owner/repo>] get <PR>
#   brief-state.sh [-R <owner/repo>] set <PR> <jq のフィルタ> [jq に渡す引数 ...]
#   brief-state.sh [-R <owner/repo>] append <PR> <見出し> <ファイル>
# get は JSON を整形して出す。set は JSON に jq を当て、形（最上位 5 キーと briefs の各要素 9 キー）を確かめてから、
# フェンスの間の行だけを置き換えて渡し、読み直して一致を確かめる。append は節の end マーカーの直前に、ファイルの中身を足す。
# その節のマーカーが 1 組も無ければ、本文の末尾に `## <見出し>`、begin、空行、中身、end の順で足す。マーカーが無いのに
# `## <見出し>` の行がある古い節には足さない（exit 1）。足したあとは本文を読み直し、マーカーの間に入ったことを確かめる。例:
#   brief-state.sh set 8935 '(.briefs[]|select(.id==$id)).state="マージ済み"' --arg id corporate-home-grants-05
# 終了コード: 0 成功、1 本文の問題（理由を標準エラーに 1 行）、2 使い方の誤り。1 と 2 では、読み直し以外で `gh pr edit` を呼ばない。
set -eu

STATE_BEGIN='<!-- brief-state:begin -->'
STATE_END='<!-- brief-state:end -->'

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

last_byte_hex() { tail -c 1 "$1" | od -An -tx1 | tr -d ' \n'; }

# gh の -q は文字列の後ろに改行を 1 つ足すので、1 つだけ外して本文そのものにする
read_body() {
  gh_pr view "$pr" --json body -q .body > "$tmp/raw" || fail1 "PR $pr の本文を読めない"
  size=$(wc -c < "$tmp/raw" | tr -d ' ')
  if [ "$size" -gt 0 ] && [ "$(last_byte_hex "$tmp/raw")" = 0a ]; then
    if [ "$size" -eq 1 ]; then : > "$1"; else dd if="$tmp/raw" of="$1" bs=$((size - 1)) count=1 2>/dev/null; fi
  else
    cp "$tmp/raw" "$1"
  fi
}

# マーカーの範囲を awk で探す共通部分。BEGIN と END の文字列（環境変数）が行全体で一致する行を数え、ちょうど 1 組で begin が先なら「ok 開き 閉じ」、
# 1 つも無ければ「none」、それ以外は「bad」を出す
AWK_MARK='
  { l = $0; sub(/\r$/, "", l); gsub(/^[ \t]+|[ \t]+$/, "", l) }
  l == ENVIRON["MB"] { nb++; bl = NR }
  l == ENVIRON["ME"] { ne++; el = NR }
'

# 状態のマーカーの間に、```json と ``` のフェンスがちょうど 1 組あるとき、フェンスの行番号を「開き 閉じ」で出す。それ以外は何も出さず exit 1
locate_state() {
  MB=$STATE_BEGIN ME=$STATE_END awk "$AWK_MARK"'
    nb == 1 && !ne && NR > bl {
      if (l == "```json") { nj++; oj = NR }
      else if (l == "```") { nc++; cj = NR }
      else if (l ~ /^```/) other++
    }
    END { if (nb == 1 && ne == 1 && bl < el && nj == 1 && nc == 1 && !other && oj < cj) { print oj, cj; exit 0 } exit 1 }
  ' "$1"
}

# 節のマーカー: 「ok 開き 閉じ」「none」「bad」を出す
locate_section() {
  MB="<!-- brief-section:begin $2 -->" ME="<!-- brief-section:end $2 -->" awk "$AWK_MARK"'
    END {
      if (nb == 1 && ne == 1 && bl < el) print "ok", bl, el
      else if (!nb && !ne) print "none"
      else print "bad"
    }
  ' "$1"
}

# `## <見出し>` と完全に一致する行があるか（マーカーの無い古い節の検出だけに使う。範囲の判定には使わない）
has_plain_heading() {
  H="## $2" awk '{ l = $0; sub(/\r$/, "", l) } l == ENVIRON["H"] { f = 1 } END { exit f ? 0 : 1 }' "$1"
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

# 本文ファイルから状態の JSON を取り出し、形を確かめずに整形して $2 に書く
extract_state() {
  range=$(locate_state "$1") || fail1 "本文に $STATE_BEGIN と $STATE_END の間の \`\`\`json ブロックが、ちょうど 1 組という形で無い"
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
    normalize "$tmp/new.body" > "$tmp/want.norm"
    normalize "$tmp/after" > "$tmp/got.norm"
    cmp -s "$tmp/want.norm" "$tmp/got.norm" || fail1 "書いたあとの読み直しで、本文が書いたものと一致しない（PR $pr の本文を確かめる）"
    cat "$tmp/new.json" || true
    ;;
  append)
    [ $# -eq 2 ] || fail2 "append には見出しとファイルが要る"
    heading=$1
    file=$2
    [ -n "$heading" ] || fail2 "見出しが空"
    case "$heading" in *"-->"*) fail2 "見出しに --> は使えない" ;; esac
    [ "$(printf '%s' "$heading" | wc -l | tr -d ' ')" = 0 ] && [ "$(printf '%s' "$heading" | tr -d '\r')" = "$heading" ] || fail2 "見出しに改行や CR は使えない"
    [ -f "$file" ] && [ -r "$file" ] || fail2 "ファイル $file を読めない"
    [ -s "$file" ] || fail2 "ファイル $file が空"
    awk '{ l = $0; sub(/\r$/, "", l); gsub(/^[ \t]+|[ \t]+$/, "", l) }
      l == "<!-- brief-state:begin -->" || l == "<!-- brief-state:end -->" || l ~ /^<!-- brief-section:(begin|end) .* -->$/ { f = 1 }
      END { exit f ? 1 : 0 }' "$file" || fail1 "ファイル $file に、状態か節のマーカーと一致する行がある（本文のマーカーが壊れるので足さない）"
    cp "$file" "$tmp/content"
    if [ "$(last_byte_hex "$tmp/content")" != 0a ]; then printf '\n' >> "$tmp/content"; fi
    read_body "$tmp/body"
    sec_begin="<!-- brief-section:begin $heading -->"
    sec_end="<!-- brief-section:end $heading -->"
    set -- $(locate_section "$tmp/body" "$heading")
    case "$1" in
      ok)
        end=$3
        {
          head -n "$((end - 1))" "$tmp/body"
          if [ -n "$(sed -n "$((end - 1))p" "$tmp/body" | tr -d '[:space:]')" ]; then printf '\n'; fi
          cat "$tmp/content"
          tail -n +"$end" "$tmp/body"
        } > "$tmp/new.body"
        ;;
      none)
        if has_plain_heading "$tmp/body" "$heading"; then
          fail1 "「## ${heading}」の行はあるが、マーカーが無い（古い節）。重複を作らないので足さない。マーカーを手で足してから使う"
        fi
        {
          cat "$tmp/body"
          if [ -s "$tmp/body" ]; then
            if [ "$(last_byte_hex "$tmp/body")" != 0a ]; then printf '\n'; fi
            if [ -n "$(tail -n 1 "$tmp/body" | tr -d '[:space:]')" ]; then printf '\n'; fi
          fi
          printf '## %s\n%s\n\n' "$heading" "$sec_begin"
          cat "$tmp/content"
          printf '%s\n' "$sec_end"
        } > "$tmp/new.body"
        ;;
      *)
        fail1 "「${heading}」の節のマーカーが、ちょうど 1 組という形で無い（片方だけ、2 組以上、順序が逆）"
        ;;
    esac
    gh_pr edit "$pr" --body-file "$tmp/new.body" >/dev/null || fail1 "gh pr edit が失敗した"
    read_body "$tmp/after"
    normalize "$tmp/new.body" > "$tmp/want.norm"
    normalize "$tmp/after" > "$tmp/got.norm"
    cmp -s "$tmp/want.norm" "$tmp/got.norm" || fail1 "書いたあとの読み直しが一致しない（PR $pr の「${heading}」の節を確かめる。再実行すると二重に足される）"
    set -- $(locate_section "$tmp/after" "$heading")
    [ "$1" = ok ] || fail1 "書いたあとの本文で、「${heading}」の節のマーカーが 1 組という形で無い"
    sed -n "$(($2 + 1)),$(($3 - 1))p" "$tmp/after" | tr -d '\r' > "$tmp/section"
    tr -d '\r' < "$tmp/content" > "$tmp/content.lf"
    awk 'NR == FNR { c[++n] = $0; next } { s[++m] = $0 }
      END { for (i = 1; i + n - 1 <= m; i++) { ok = 1; for (j = 1; j <= n; j++) if (s[i + j - 1] != c[j]) { ok = 0; break } if (ok) exit 0 } exit 1 }' \
      "$tmp/content.lf" "$tmp/section" || fail1 "書いたあとの読み直しで、中身が「${heading}」のマーカーの間に入っていない"
    ;;
  *)
    fail2 "知らないコマンド: $cmd"
    ;;
esac
