#!/bin/sh
# PreToolUse hook（Bash と、マージする MCP ツール）。agent が default branch に変更を入れる経路と、topic branch に未レビューの head を入れる経路を止める。
# - default branch に向く git push を止める。refspec の先が default branch のもの、または default branch にいる状態からの push。
#   review-push-guard.sh と違い、default branch へは review-stamp の記録があっても止める。
# - gh pr merge は、base が default branch なら止める（--auto 付きも含む）。base がそれ以外（topic branch）なら、PR の head SHA が review-stamp.sh の記録（手元のファイルか、head のコミットの status bigdaddy/isolated-review）と一致するときだけ通す。
# - gh api -X PUT repos/<owner>/<repo>/pulls/<番号>/merge -f sha=<SHA> は、gh pr merge と同じ条件で通す（GraphQL が使えない環境の経路）。
#   ほかの gh api の /merge・mergePullRequest・自動マージと、マージする MCP ツールの呼び出しを止める。
# default branch は名前で決め打ちせず、リポジトリから求める（git push は origin/HEAD、git ls-remote、gh の順。gh は gh repo view、だめなら gh api repos/<owner>/<repo>）。
# default branch へのマージは利用者が GitHub の画面か自分のシェルで行う。それは本来の経路で、この hook の対象外。
# Why: agent と利用者は同じ GitHub 認証で動き、GitHub 側の保護だけでは区別できないので、agent の側の hook で止める。GitHub 側のブランチ保護や ruleset も使えるので、hook はそれと重ねて使う。
#      守る相手は agent の勘違いと先走りで、意図的に回避する agent は想定しない。スクリプトファイル経由などの間接実行は見えない。
# Why: 「default branch へは人間がマージ」「topic へはレビュー済み head だけ」を、文章ではなくここで守る。
# Why: gh を使えない・PR を特定できない・記録を読めないときは止める側に倒す。通してよいと言える根拠が無いため。
#      jq が無い環境だけは入力を読めないので止めない。bigdaddy の hook はすべて jq を前提にしている。
# Why: シェルの文法は正確には読まない。引用符の中の区切りを空白にしてから、引用符と置換の記号を空白にして区切りで行に分け、
#      行ごとに見る。曖昧なもの（PR の指定が 2 つ以上に見える、--auto、gh の前に別のコマンドがある）は止める。
set -u

input=$(cat) || exit 0
if ! command -v jq >/dev/null 2>&1; then
  # jq が無くても、merge か push を含む入力は止める（JSON は手で組む）。それ以外は通す。
  case "$input" in
    *merge*|*Merge*|*push*|*"gh api"*)
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"bigdaddy topic-merge-guard: jq が無いので入力を確かめられない。jq を入れるか、利用者が実行する。"}}'
      ;;
  esac
  exit 0
fi
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null) || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null) || exit 0
[ -n "$cwd" ] || cwd=$(pwd)
# 端末ツールは、タブの開始ディレクトリ（tool_input.cwd）と、前の cd を引き継ぐタブ（tab_id）を持つ
tcwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // ""' 2>/dev/null) || tcwd=""
[ -n "$tcwd" ] && cwd=$tcwd
tabid=$(printf '%s' "$input" | jq -r '.tool_input.tab_id // ""' 2>/dev/null) || tabid=""

tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || tool=""
# Monitor や端末のツールのように command を持つものは、Bash と同じに扱う
case "$tool" in mcp__*) [ -n "$cmd" ] && tool="" ;; esac
case "$tool" in
  mcp__*)
    case "$tool" in
      *merge*|*Merge*)
        # 自動マージを切る呼び出しは止めない
        case "$tool" in *set_auto_merge) printf '%s' "$input" | jq -e '.tool_input.enabled == false' >/dev/null 2>&1 && exit 0 ;; esac
        mcp_reason="マージする MCP ツール（$tool）は使わない。base と head を確かめられない。topic branch へのマージは gh pr merge（GraphQL が使えない環境では gh api -X PUT repos/<owner>/<repo>/pulls/<番号>/merge -f sha=<SHA>）を使う。default branch へのマージは利用者がする。" ;;
      *push_files*|*create_or_update_file*|*delete_file*|*update_ref*|*create_ref*|*createCommitOnBranch*)
        # ブランチに直接書く MCP ツール。branch が default branch か、読めないときは止める
        mbranch=$(printf '%s' "$input" | jq -r '.tool_input.branch // .tool_input.ref // ""' 2>/dev/null)
        mbranch=${mbranch#refs/heads/}
        mdefault=$(git -C "$cwd" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
        [ -n "$mdefault" ] || mdefault=$(cd "$cwd" 2>/dev/null && gh repo view --json defaultBranchRef 2>/dev/null | jq -r '.defaultBranchRef.name // ""' 2>/dev/null)
        if [ -n "$mbranch" ] && [ -n "$mdefault" ] && [ "$mbranch" != "$mdefault" ]; then exit 0; fi
        mcp_reason="ブランチに直接書く MCP ツール（$tool）で、書き込み先（${mbranch:-指定なし}）が default branch（${mdefault:-読めない}）か、確かめられない。default branch への変更は利用者が PR をマージして入れる。作業ブランチを指定して PR を出す。" ;;
      *) exit 0 ;;
    esac
    jq -n --arg r "bigdaddy topic-merge-guard:
$mcp_reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
    exit 0 ;;
esac

case "$cmd" in *merge*|*Merge*|*push*|*api*) ;; *) exit 0 ;; esac

# Why: 引用符の中の区切り（| ; & 改行）は空白にしてから行に分ける。grep "a\|gh pr merge" のように、
#      引用符の中の文字列が別のコマンドに見えて止める誤検知を減らす。bash -c '...' の中身は 1 行にまとまり、
#      gh より前に bash -c が残るので止まる。引用符が閉じていなければ、残りを全部中身とみなす。
#      語の頭の # から行末はコメントとして消す（コメントの中の ' で引用符が開いたことにしない）。$'...' の中の \' は引用符を閉じない。
joined=$(printf '%s\n' "$cmd" | sed -e ':a' -e '/\\$/{N;s/\\\n//;ba' -e '}')
neutral=$(printf '%s\n' "$joined" | awk -v sq="'" '
BEGIN { q = "" }
{
  n = length($0); prev = " "
  for (i = 1; i <= n; i++) {
    c = substr($0, i, 1)
    if (q == "") {
      if (c == "\\") { printf "%s%s", c, substr($0, i + 1, 1); i++; prev = "x"; continue }
      if (c == "#" && prev ~ /[ \t;&|(]/) break
      if (c == sq) q = (prev == "$" ? "ansi" : sq)
      else if (c == "\"") q = c
    } else if ((q == "\"" || q == "ansi") && c == "\\") { printf "%s%s", c, substr($0, i + 1, 1); i++; continue }
    else if (c == q || (q == "ansi" && c == sq)) q = ""
    else if (c == "|" || c == ";" || c == "&") c = " "
    printf "%s", c
    prev = c
  }
  # 引用符の中の改行は空白にして、次の行とつなぐ
  printf "%s", (q == "" ? "\n" : " ")
}')
# 引用符が行をまたいだ（閉じていない引用符を含む）ときは、grep・echo の行を見ない扱いをやめる
[ "$(printf '%s\n' "$neutral" | wc -l)" -lt "$(printf '%s\n' "$joined" | wc -l)" ] && multiline_quote=1 || multiline_quote=""
# shellcheck disable=SC2016
text=$(printf '%s\n' "$neutral" | tr -d "\"'" | tr '$()`\\{}' '       ' | sed -E 's/[0-9]*>&[0-9]*//g' | sed -E 's/(&&|\|\||;|\||&)/\
/g')

repo_flag='([[:space:]]+(-R|--repo)[[:space:]=]+[^[:space:]]+|[[:space:]]+--repo=[^[:space:]]+|[[:space:]]+-R[^[:space:]=]+)*'
gh_pr_merge="(^|[[:space:]])([^[:space:]]*/)?gh${repo_flag}[[:space:]]+pr${repo_flag}[[:space:]]+merge([[:space:]]|\$)"
gh_api='(^|[[:space:]])([^[:space:]]*/)?gh[[:space:]]+api([[:space:]]|$)'
git_push='(^|[[:space:]])([^[:space:]]*/)?git([[:space:]]+(-C|-c|--git-dir|--work-tree|--namespace)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)'
git_subtree_push='(^|[[:space:]])([^[:space:]]*/)?git([[:space:]]+(-C|-c|--git-dir|--work-tree|--namespace)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+subtree[[:space:]]+push([[:space:]]|$)'
printf '%s\n' "$text" | grep -Eq "$gh_pr_merge|$gh_api|$git_push|$git_subtree_push" || exit 0

abs() {
  # shellcheck disable=SC2088
  case "$1" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    /*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$2" "$1" ;;
  esac
}

reasons=""
add() {
  reasons="${reasons}$1
"
}

# 行の最初のコマンド名（先頭の NAME=値 を飛ばし、パスは最後の名前だけ）
first_word() {
  set -f
  # shellcheck disable=SC2086
  for w in $1; do
    case "$w" in [A-Za-z_]*=*) continue ;; esac
    set +f
    printf '%s' "${w##*/}"
    return 0
  done
  set +f
}

# gh より前に NAME=値 以外の語があれば、最初の 1 つを出す（bash -c・xargs・git commit -m などの中に見える形）
non_assign_before() {
  set -f
  # shellcheck disable=SC2086
  for w in $1; do
    case "$w" in
      [A-Za-z_]*=*) ;;
      *) set +f; printf '%s' "$w"; return 0 ;;
    esac
  done
  set +f
}

# Why: grep や echo の引数に gh pr merge・git push の文字列があるだけの行は、実行しないので見ない。
#      コマンド置換・プロセス置換があるときと、どれかの行が文字列をコマンドとして実行しうるもの（sh・eval・xargs など）で
#      始まるときは、grep や echo の出力が実行されうるので見る。rg --pre は外部コマンドを動かすので見る。
#      出力をファイルに書く行（> や tee）も、そのファイルを同じコマンドで実行しうるので見る。
readers_ok=1
[ -n "$multiline_quote" ] && readers_ok=""
case "$cmd" in *'$('*|*'`'*|*'<('*|*'>('*) readers_ok="" ;; esac
while IFS= read -r l; do
  case "$(first_word "$l")" in
    sh|bash|zsh|dash|ksh|fish|eval|source|.|xargs|parallel|exec|env|command|sudo|su|doas|ssh|nohup|time|timeout|nice|watch|tee|python*|perl|ruby|node|osascript) readers_ok="" ;;
  esac
done <<EOF
$text
EOF
is_reader_line() {
  [ -n "$readers_ok" ] || return 1
  case " $1 " in *" --pre "*|*" --pre="*|*\>*) return 1 ;; esac
  case "$(first_word "$1")" in grep|egrep|fgrep|rg|ag|ack|echo|printf) return 0 ;; esac
  return 1
}

# Why: クラウドの環境では gh の GraphQL（gh pr view・gh repo view・gh pr merge）が 403 で使えず、REST の gh api だけが使える。
#      GraphQL で読めないときは REST で読む。owner/repo は -R・URL・GH_REPO か、origin の URL の最後の 2 つから求める。
origin_repo() {
  ou=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  # gh api は github.com に問い合わせるので、ほかのホスト（GitHub Enterprise など）の origin からは求めない
  case "$ou" in *github.com[:/]*|/*|file://*) ;; *) return 1 ;; esac
  orr=$(printf '%s\n' "$ou" | sed -E -e 's#/+$##' -e 's#\.git$##' -e 's#^.*[:/]([^/:]+)/([^/]+)$#\1/\2#')
  printf '%s\n' "$orr" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || return 1
  printf '%s' "$orr"
}

# PR の base・head を {baseRefName, headRefName, headRefOid} で出す。$1 は PR（番号か URL。空ならいまのブランチ）、$2 は owner/repo、$3 は場所
pr_info() {
  pt=$1 prp=$2 pd=$3
  set -- pr view
  [ -n "$pt" ] && set -- "$@" "$pt"
  [ -n "$prp" ] && set -- "$@" -R "$prp"
  if pout=$(cd "$pd" 2>/dev/null && gh "$@" --json baseRefName,headRefName,headRefOid 2>/dev/null) && [ -n "$pout" ]; then
    printf '%s' "$pout"
    return 0
  fi
  [ -n "$prp" ] || prp=$(origin_repo "$pd") || return 1
  if [ -z "$pt" ]; then
    pbr=$(git -C "$pd" symbolic-ref --quiet --short HEAD 2>/dev/null) || return 1
    pout=$(gh api "repos/$prp/pulls?state=open&head=${prp%%/*}:$pbr" 2>/dev/null) || return 1
    printf '%s' "$pout" | jq -e 'length == 1' >/dev/null 2>&1 || return 1
    printf '%s' "$pout" | jq -c '.[0] | {baseRefName: .base.ref, headRefName: .head.ref, headRefOid: .head.sha}' 2>/dev/null
    return
  fi
  pn=${pt%/}; pn=${pn##*/}; pn=${pn#\#}
  case "$pn" in ''|*[!0-9]*) return 1 ;; esac
  pout=$(gh api "repos/$prp/pulls/$pn" 2>/dev/null) || return 1
  printf '%s' "$pout" | jq -c '{baseRefName: .base.ref, headRefName: .head.ref, headRefOid: .head.sha}' 2>/dev/null
}

# default branch の名前を出す。$1 は owner/repo（空なら origin から）、$2 は場所
default_of() {
  drp=$1 dd=$2
  set -- repo view
  [ -n "$drp" ] && set -- "$@" "$drp"
  dv=$(cd "$dd" 2>/dev/null && gh "$@" --json defaultBranchRef 2>/dev/null | jq -r '.defaultBranchRef.name // ""' 2>/dev/null)
  if [ -z "$dv" ]; then
    [ -n "$drp" ] || drp=$(origin_repo "$dd") || drp=""
    [ -n "$drp" ] && dv=$(gh api "repos/$drp" 2>/dev/null | jq -r '.default_branch // ""' 2>/dev/null)
  fi
  [ -n "$dv" ] || return 1
  printf '%s' "$dv"
}

# head のコミットに、review-stamp.sh が付ける status（context が bigdaddy/isolated-review）の最新が success で付いているかを見る。
# $1 は owner/repo（空なら origin から）、$2 は場所、$3 は head の SHA（40 文字）
# Why: 手元の記録はコンテナの中にしか無く、別のセッションに引き継ぐと消える。status は GitHub に残るので、引き継いだ先でも読める。
#      status を付けられるのは書き込み権限を持つ者で、agent と同じ。守る相手は agent の勘違いなので、それで足りる。
status_reviewed() {
  srp=$1 sd=$2 ssha=$3
  printf '%s\n' "$ssha" | grep -Eq '^[0-9a-f]{40}$' || return 1
  [ -n "$srp" ] || srp=$(origin_repo "$sd") || return 1
  printf '%s\n' "$srp" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || return 1
  # 結合した status は context ごとの最新だけを持つので、順番やページを気にしなくてよい（後から failure を付ければ取り消せる）
  sst=$(gh api "repos/$srp/commits/$ssha/status" 2>/dev/null \
    | jq -r '[.statuses[]? | select(.context == "bigdaddy/isolated-review")][0].state // ""' 2>/dev/null) || return 1
  [ "$sst" = success ]
}

# base が default branch でなく、head がレビュー済みの記録と一致し、マージする head が固定されているかを見る。
# $1 は pr_info の出力、$2 は owner/repo、$3 は場所、$4 は固定した SHA、$5 は cli（gh pr merge）か api（gh api の merge）
check_reviewed() {
  info=$1 crepo=$2 cdir=$3 pin=$4 how=$5
  base=$(printf '%s' "$info" | jq -r '.baseRefName // ""' 2>/dev/null)
  head_ref=$(printf '%s' "$info" | jq -r '.headRefName // ""' 2>/dev/null)
  head_sha=$(printf '%s' "$info" | jq -r '.headRefOid // ""' 2>/dev/null)
  if [ -z "$base" ] || [ -z "$head_ref" ] || [ -z "$head_sha" ]; then
    add "PR の base・head を読めない。"
    return 0
  fi
  if ! default=$(default_of "$crepo" "$cdir"); then
    add "リポジトリの default branch を読めない（gh repo view も gh api repos/<owner>/<repo> も失敗した）。base=$base がそれかどうか決められない。"
    return 0
  fi
  if [ "$base" = "$default" ]; then
    add "base が default branch（$base）の PR（head $head_ref）は、agent がマージしない。利用者が PR の QA の結果と判断の記録を確かめてマージする。PR の URL を利用者に渡して止まる。"
    return 0
  fi
  common=$(cd "$cdir" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
  stamp="$common/bigdaddy/review-stamps/$head_ref"
  reviewed=""
  [ -n "$common" ] && [ -f "$stamp" ] && reviewed=$(head -n1 "$stamp")
  if [ "$reviewed" != "$head_sha" ] && ! status_reviewed "$crepo" "$cdir" "$head_sha"; then
    add "PR の head $head_ref @ $head_sha は、隔離レビューの記録（手元の記録は ${reviewed:-なし}。head のコミットに status bigdaddy/isolated-review も無い）と一致しない。差分全体を fresh な隔離レビュアーで再レビューし、blocking が 0 件になったら review-stamp.sh で記録し、push してから review-stamp.sh --publish を実行し、merge する。"
    return 0
  fi
  # 確かめてからマージするまでの間に head が動いても、GitHub 側で止まるようにする
  if [ "$how" = api ]; then
    [ "$pin" = "$head_sha" ] || add "gh api の merge に -f sha=$head_sha を付ける（いまは「${pin:-なし}」）。確かめてからマージするまでの間に head が動いても、レビュー済みの head だけが入るようにする。"
  elif [ -z "$pin" ] || [ "${#pin}" -lt 7 ] || [ "${head_sha#"$pin"}" = "$head_sha" ]; then
    add "gh pr merge に --match-head-commit $head_sha を付ける（いまは「${pin:-なし}」）。確かめてからマージするまでの間に head が動いても、レビュー済みの head だけが入るようにする。"
  fi
  return 0
}

api_merge_form="gh api -X PUT repos/<owner>/<repo>/pulls/<番号>/merge -f sha=<レビュー済みの head の SHA>（-f merge_method=merge|squash|rebase は付けてよい）"

# gh api の PR マージを確かめる。GraphQL が使えない環境で topic branch へマージする経路。$1 は 1 行、$2 は gh を実行する場所
check_api_merge() {
  aline=$1 adir=$2
  arest=$(printf '%s\n' "$aline" | sed -E "s#^.*${gh_api}##")
  abefore=$(printf '%s\n' "$aline" | sed -E "s#${gh_api}.*\$##")
  if [ "$(printf '%s\n' "$aline" | grep -Eo "(^|[[:space:]])([^[:space:]]*/)?gh[[:space:]]+api" | wc -l)" -gt 1 ]; then
    add "1 つのコマンドの中に gh api が 2 つ以上あり、どれがマージするか決められない。$api_merge_form を単独のコマンドで実行する。"
    return 0
  fi
  aw=$(non_assign_before "$abefore")
  # GH_HOST で別のホストを指すと、確かめた PR とマージする PR が別のホストのものになりうる
  case " $abefore" in *[[:space:]]GH_HOST=*|*[[:space:]]GH_ENTERPRISE_TOKEN=*) aw=GH_HOST ;; esac
  if [ -n "$aw" ]; then
    add "gh api の merge を「$aw」の中から呼ぶ形は使わない。$api_merge_form を単独のコマンドで実行する。"
    return 0
  fi
  method="" apath="" asha="" bad="" skip="" npath=0
  set -f
  # shellcheck disable=SC2086
  for tok in $arest; do
    fv=""
    case "$skip" in
      method) method=$tok; skip=""; continue ;;
      out) skip=""; continue ;;
      field) skip=""; fv=$tok ;;
    esac
    if [ -z "$fv" ]; then
      case "$tok" in
        -X|--method) skip=method; continue ;;
        -X*) method=${tok#-X}; continue ;;
        --method=*) method=${tok#--method=}; continue ;;
        -f|-F|--field|--raw-field) skip=field; continue ;;
        -f*|-F*) fv=${tok#-?} ;;
        --field=*|--raw-field=*) fv=${tok#*=} ;;
        --silent) continue ;;
        \>|\>\>|[0-9]\>|[0-9]\>\>) skip=out; continue ;;
        [0-9]\>*|\>*) continue ;;
        -*) bad="$bad $tok"; continue ;;
        *) npath=$((npath + 1)); apath=${tok#/}; continue ;;
      esac
    fi
    case "$fv" in
      sha=*) [ -z "$asha" ] || bad="$bad sha（2 つ目）"; asha=${fv#sha=} ;;
      merge_method=merge|merge_method=squash|merge_method=rebase) ;;
      *) bad="$bad ${fv%%=*}" ;;
    esac
  done
  set +f
  method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
  if [ -n "$bad" ] || [ "$npath" -ne 1 ] || [ "$method" != PUT ]; then
    add "gh api の merge は、$api_merge_form の形だけ通す。owner と repo はそのまま書き、ほかのオプションやフィールド（${bad# }）は付けない。"
    return 0
  fi
  if ! printf '%s\n' "$apath" | grep -Eq '^repos/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pulls/[0-9]+/merge$'; then
    add "gh api の merge のパス（$apath）を読めない。repos/<owner>/<repo>/pulls/<番号>/merge と、owner と repo をそのまま書く。"
    return 0
  fi
  arepo=$(printf '%s' "$apath" | cut -d/ -f2-3)
  anum=$(printf '%s' "$apath" | cut -d/ -f5)
  if ! ainfo=$(pr_info "$anum" "$arepo" "$adir") || [ -z "$ainfo" ]; then
    add "PR を特定できない（$arepo の #$anum を gh pr view でも gh api でも読めなかった）。"
    return 0
  fi
  check_reviewed "$ainfo" "$arepo" "$adir" "$asha" api
}

# $1 は gh pr merge の引数（merge より後ろ）、$2 は gh を実行する場所、$3 は行の中で gh より前の部分
check_merge() {
  rest=$1 dir=$2 before=$3
  target="" repo=$4 auto="" disable_auto="" positionals=0 skip="" match=""
  case "$before" in
    *GH_REPO=*) [ -n "$repo" ] || { repo=${before#*GH_REPO=}; repo=${repo%%[[:space:]]*}; } ;;
  esac
  bw=$(non_assign_before "$before")
  if [ -n "$bw" ]; then
    add "gh pr merge を「$bw」の中から呼ぶ形（bash -c・xargs など）は、どの PR が対象か、前に何を実行するかを確かめられないので使わない。gh pr merge を単独のコマンドで実行する。"
    return 0
  fi
  set -f
  # shellcheck disable=SC2086
  for tok in $rest; do
    case "$skip" in
      repo) repo=$tok; skip=""; continue ;;
      match) match=$tok; skip=""; continue ;;
      value) skip=""; continue ;;
    esac
    case "$tok" in
      -R|--repo) skip=repo ;;
      --repo=*) repo=${tok#--repo=} ;;
      -R=*) repo=${tok#-R=} ;;
      -R?*) repo=${tok#-R} ;;
      --match-head-commit) skip=match ;;
      --match-head-commit=*) match=${tok#--match-head-commit=} ;;
      -b|--body|-t|--subject|-F|--body-file|-A|--author-email) skip=value ;;
      \>|\>\>|[0-9]\>|[0-9]\>\>|\<) skip=value ;;
      [0-9]\>*|\>*|\<*) ;;
      --auto|--auto=*) auto=1 ;;
      --disable-auto) disable_auto=1 ;;
      -*) ;;
      *) positionals=$((positionals + 1)); [ -n "$target" ] || target=$tok ;;
    esac
  done
  set +f

  # 自動マージを切るだけの呼び出しは、マージしないので通す
  [ -n "$disable_auto" ] && [ -z "$auto" ] && return 0
  if [ -n "$auto" ]; then
    add "gh pr merge --auto は使わない。あとから入る head がレビュー済みと一致する保証が無い。"
    return 0
  fi
  if [ "$positionals" -gt 1 ]; then
    add "gh pr merge の PR の指定が 2 つ以上に見える（$rest）。どの PR を見ればよいか決められない。PR は 1 つだけ、--body や --subject の値は使わず（本文は --body-file）、--match-head-commit にはコマンド置換を使わず SHA をそのまま書く。"
    return 0
  fi

  case "$target" in
    http*://*/pull/*)
      urlrepo=$(printf '%s' "$target" | sed -E 's|^https?://[^/]+/([^/]+/[^/]+)/pull/.*$|\1|')
      [ -n "$repo" ] || repo=$urlrepo ;;
  esac

  if ! info=$(pr_info "$target" "$repo" "$dir") || [ -z "$info" ]; then
    add "PR を特定できない（${target:-<いまのブランチ>} を gh pr view でも gh api でも読めなかった）。gh を使えて、PR が 1 つに決まるときだけ通す。"
    return 0
  fi
  check_reviewed "$info" "$repo" "$dir" "$match" cli
}

# --git-dir・GIT_DIR= で別のリポジトリを指す形に対応して、check_push_inner を呼ぶ
check_push() {
  gline=$1 gbase=$2
  gdir=""
  prev=""
  set -f
  # shellcheck disable=SC2086
  for tok in $gline; do
    case "$prev" in --git-dir) gdir=$(abs "$tok" "$gbase") ;; esac
    case "$tok" in
      --git-dir=*) gdir=$(abs "${tok#--git-dir=}" "$gbase") ;;
      GIT_DIR=*) gdir=$(abs "${tok#GIT_DIR=}" "$gbase") ;;
    esac
    prev=$tok
  done
  set +f
  if [ -n "$gdir" ]; then GIT_DIR=$gdir; export GIT_DIR; fi
  check_push_inner "$gline" "$gbase"
  unset GIT_DIR
  return 0
}

# git push の先が default branch なら理由を足す。$1 は 1 行、$2 は git の場所
check_push_inner() {
  pline=$1 pdir=$2
  set -f
  prev=""
  # shellcheck disable=SC2086
  for tok in $pline; do
    case "$prev" in -C) pdir=$(abs "$tok" "$pdir") ;; esac
    prev=$tok
  done
  set +f
  rest=$(printf '%s\n' "$pline" | sed -E 's/^.*(^|[[:space:]])git([[:space:]]+(-C|-c|--git-dir|--work-tree|--namespace)[[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)//')
  every="" npos=0 refs="" skip=""
  set -f
  # shellcheck disable=SC2086
  for tok in $rest; do
    case "$skip" in value) skip=""; continue ;; esac
    case "$tok" in
      --al*|--m*|--b*) every=1 ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=value ;;
      -*) ;;
      *) npos=$((npos + 1)); [ "$npos" -ge 2 ] && refs="$refs $tok" ;;
    esac
  done
  set +f

  default=$(git -C "$pdir" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
  # timeout が無い環境（macOS など）では、ネットワークで止まりうる ls-remote を飛ばして gh に進む
  [ -n "$default" ] || ! command -v timeout >/dev/null 2>&1 || default=$(cd "$pdir" 2>/dev/null && GIT_TERMINAL_PROMPT=0 timeout 10 git ls-remote --symref origin HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$|\1|p' | head -n1)
  [ -n "$default" ] || default=$(default_of "" "$pdir") || default=""
  if [ -z "$default" ]; then
    add "git push の先が default branch かどうか決められない（origin/HEAD も git ls-remote も gh repo view も gh api も読めない）。default branch を読めるときだけ通す。"
    return 0
  fi
  current=$(git -C "$pdir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  hit=""
  [ -n "$every" ] && hit="--all・--mirror は default branch も送る"
  set -f
  # shellcheck disable=SC2086
  for ref in $refs; do
    ref=${ref#+}
    case "$ref" in *:*) dst=${ref#*:} ;; *) dst=$ref ;; esac
    dst=${dst#refs/heads/}
    dst=${dst#heads/}
    [ "$dst" = HEAD ] && dst=$current
    [ "$dst" = @ ] && dst=$current
    [ -z "$dst" ] && hit="$ref は一致するブランチを全部送る形で、default branch を含みうる"
    case "$dst" in *\**) hit="$ref はワイルドカードで default branch を含みうる" ;; esac
    [ "$dst" = "$default" ] && hit="$ref の送り先が default branch（$default）"
  done
  set +f
  # 同じコマンドの中でブランチを切り替えると、HEAD や現在のブランチが hook の見ている状態と変わる
  if printf '%s\n' "$text" | grep -Fqw -- "$default" && printf '%s\n' "$text" | grep -Eq '(^|[[:space:]])(checkout|switch|reset|merge|rebase|branch)([[:space:]]|$)'; then
    hit="同じコマンドの中に default branch（$default）の名前とブランチの切り替えがあり、送り先が切り替わりうる"
  fi
  if printf '%s\n' "$text" | grep -Eq '(^|[[:space:]])(checkout|switch)[[:space:]]+(-|@[[:space:]]+-[0-9]*)([[:space:]]|$)'; then
    hit="同じコマンドの中で直前のブランチへ切り替えていて、送り先が切り替わりうる"
  fi
  case " $pline " in
    *" push.default=matching "*|*" push.default=current "*) hit="push.default の指定で送り先が変わりうる" ;;
  esac
  for tok in $pline; do
    case "$tok" in
      remote.*.push=*)
        rv=${tok#*.push=}; rv=${rv#+}; rv=${rv##*:}; rv=${rv#refs/heads/}
        [ "$rv" = "$default" ] && hit="-c の remote.*.push が default branch を指している" ;;
    esac
  done
  # A6: 設定ファイルの送り先
  if [ -z "$refs" ]; then
    pdef=$(git -C "$pdir" config push.default 2>/dev/null || true)
    rpush=$(git -C "$pdir" config --get-regexp '^remote\..*\.push$' 2>/dev/null | sed 's|refs/heads/||g')
    if [ "$pdef" = matching ]; then hit="設定の push.default=matching は default branch も送る"; fi
    if [ -n "$rpush" ] && printf '%s\n' "$rpush" | grep -Eq "(^|[[:space:]:])$default([[:space:]]|\$)"; then
      hit="設定の remote.*.push が default branch を含む"
    fi
  fi
  if [ -z "$refs" ] && [ -n "$current" ]; then
    upstream=$(git -C "$pdir" config "branch.$current.merge" 2>/dev/null | sed 's|^refs/heads/||')
    if [ "$current" = "$default" ] || [ "$upstream" = "$default" ]; then
      hit="いまのブランチ（$current）の送り先が default branch（$default）"
    fi
  fi
  if [ -n "$hit" ]; then
    add "default branch（$default）への git push は、agent がしない（$hit）。変更は topic branch か作業ブランチの PR で出し、default branch へのマージは利用者がする。"
  fi
  return 0
}

base_dir=$cwd
merge_lines=0
other_lines=0
api_seen=""
flat=""
tab_reason_added=""
api_merge_path='/?repos/[^[:space:]]*/pulls/[0-9]+/merge([[:space:]]|$)'
while IFS= read -r line; do
  [ -n "$line" ] || continue
  set -f
  prev=""
  # shellcheck disable=SC2086
  for tok in $line; do
    case "$prev" in cd|pushd) base_dir=$(abs "$tok" "$base_dir") ;; esac
    prev=$tok
  done
  set +f
  if printf '%s\n' "$line" | grep -Eq "$gh_pr_merge"; then
    is_merge=1
  elif printf '%s\n' "$line" | grep -Eq "$gh_api" && printf '%s\n' "$line" | grep -Eq "$api_merge_path"; then
    is_merge=api
  else
    is_merge=""
    printf '%s\n' "$line" | grep -Eq '^[[:space:]]*((cd|pushd)[[:space:]]+[^[:space:]]+)?[[:space:]]*$' || other_lines=$((other_lines + 1))
  fi
  if is_reader_line "$line"; then
    flat="$flat $line"
    continue
  fi
  if [ "$is_merge" = api ]; then
    merge_lines=$((merge_lines + 1))
    if [ -n "$tabid" ] && [ -z "$tab_reason_added" ]; then
      add "既存のタブ（tab_id）で実行する push・merge は、前の cd の結果が見えず、送り先を確かめられない。tab_id を付けず、cwd を指定して実行する。"
      tab_reason_added=1
    fi
    check_api_merge "$line" "$base_dir"
    continue
  fi
  flat="$flat $line"
  printf '%s\n' "$line" | grep -Eq "$gh_api" && api_seen=1
  if printf '%s\n' "$line" | grep -Eq "$git_subtree_push"; then
    add "git subtree push は、送り先が default branch かどうか確かめられないので使わない。"
  fi
  if [ -n "$tabid" ] && [ -z "$tab_reason_added" ] && printf '%s\n' "$line" | grep -Eq "$git_push|$git_subtree_push|$gh_pr_merge"; then
    add "既存のタブ（tab_id）で実行する push・merge は、前の cd の結果が見えず、送り先を確かめられない。tab_id を付けず、cwd を指定して実行する。"
    tab_reason_added=1
  fi
  if printf '%s\n' "$line" | grep -Eq "$git_push"; then
    check_push "$line" "$base_dir"
  fi
  if printf '%s\n' "$line" | grep -Eq "$gh_pr_merge"; then
    rest=$(printf '%s\n' "$line" | sed -E "s#^.*${gh_pr_merge}##")
    before=$(printf '%s\n' "$line" | sed -E "s#${gh_pr_merge}.*\$##")
    matched=$(printf '%s\n' "$line" | grep -Eo "$gh_pr_merge" | tail -n1)
    pre_repo=""
    prev=""
    set -f
    # shellcheck disable=SC2086
    for tok in $matched; do
      case "$prev" in -R|--repo) pre_repo=$tok ;; esac
      case "$tok" in --repo=*) pre_repo=${tok#--repo=} ;; -R=*) pre_repo=${tok#-R=} ;; -R?*) pre_repo=${tok#-R} ;; esac
      prev=$tok
    done
    set +f
    merge_lines=$((merge_lines + 1))
    check_merge "$rest" "$base_dir" "$before" "$pre_repo"
  fi
done <<EOF
$text
EOF

# gh api は、ヒアドキュメントやパイプで本文を渡せるので、コマンド全体を 1 行にして見る。
# 上で確かめた PR マージの行（repos/<owner>/<repo>/pulls/<番号>/merge）は除く。gh api を grep・echo の引数として書いただけなら見ない。
if [ -n "$api_seen" ]; then
  if printf '%s\n' "$flat" | grep -Eq '/merge|mergePullRequest|enablePullRequestAutoMerge|auto_merge|AutoMerge'; then
    add "gh api で PR をマージする形は、$api_merge_form のほかは使わない。GraphQL が使えるなら gh pr merge を使う。"
  fi
  if printf '%s\n' "$flat" | grep -Eq '(-X|--method)[[:space:]=]*[A-Za-z]*(POST|PUT|PATCH|DELETE|post|put|patch|delete)|[[:space:]]-[fF][^[:space:]]*|[[:space:]](--field|--raw-field|--input)([[:space:]=]|$)' \
    && printf '%s\n' "$flat" | grep -Eq '/git/refs|/contents/|/branches/|/merges|updateRef|createRef|createCommitOnBranch|mergeBranch'; then
    add "gh api でブランチに直接書く形は、書き込み先が default branch かどうか確かめられないので使わない。git の push と PR を使う。"
  fi
fi

# マージは、cd 以外のコマンドとつないで実行しない（確かめたあとに PR や head を変えられるため）
if [ "$merge_lines" -gt 0 ] && [ "$other_lines" -gt 0 ]; then
  add "gh pr merge・gh api の merge は、cd 以外のコマンドとつなげない（確かめたあとに PR の base や head を変えられるため）。単独のコマンドで実行する。"
fi

[ -n "$reasons" ] || exit 0

reason="bigdaddy topic-merge-guard:
${reasons}"

jq -n --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
