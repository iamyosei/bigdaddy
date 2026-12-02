#!/bin/sh
# 隔離レビューで blocking が 0 件になった head を、ブランチごとに 1 つ記録する。
# 記録は push 前の hook（hooks/review-push-guard.sh）が読み、記録より後に振る舞いを変えるコミットがあれば push を止める。
# origin のブランチの先頭が記録した head と同じなら（push 済みなら）、GitHub のコミットにも status（bigdaddy/isolated-review）を付ける。
# topic へのマージの hook（hooks/topic-merge-guard.sh）は、手元の記録が head と違っても、head にこの status があれば通す。
# Why: 手元の記録はコンテナの中にしか無く、別のセッションに引き継ぐと消える。コミットに付けた status は GitHub に残る。
# Why: status は GitHub にあるコミットにしか付けられない。push の後は --publish で付ける。
#      --publish は記録し直さず、記録した head と HEAD と origin の先頭が同じときだけ付ける。
#      記録し直すと、記録の後に足したテストやドキュメントだけのコミット（push の hook は止めない）までレビュー済みになるため。
#      記録のときは、付けられなくても手元の記録は残るので 0 で終わる。--publish は付けられなければ 1 で終わる。
# 使い方: review-stamp.sh            （いまの HEAD を記録する。push 済みなら status も付ける）
#         review-stamp.sh --publish  （push の後に、記録した head に status を付ける）
set -eu

mode=stamp
case "${1:-}" in
  '') ;;
  --publish) mode=publish ;;
  *) echo "review-stamp.sh: 引数は無しか --publish" >&2; exit 2 ;;
esac

git rev-parse --git-dir >/dev/null 2>&1 || { echo "review-stamp.sh: git リポジトリの中で実行する" >&2; exit 1; }
branch=$(git symbolic-ref --quiet --short HEAD) || { echo "review-stamp.sh: ブランチに居ない（detached HEAD）" >&2; exit 1; }

# レビューしたのはコミット済みの内容なので、未コミットの変更が残っていると HEAD とずれる
if ! git diff --quiet HEAD --; then
  echo "review-stamp.sh: 未コミットの変更がある。コミットしてからレビューし直し、記録する" >&2
  exit 1
fi

sha=$(git rev-parse HEAD)
# ブランチ名はリポジトリ全体で一意なので、worktree ごとではなく共通の git ディレクトリに置く
stamp="$(git rev-parse --path-format=absolute --git-common-dir)/bigdaddy/review-stamps/$branch"
if [ "$mode" = stamp ]; then
  mkdir -p "$(dirname "$stamp")"
  printf '%s\n' "$sha" > "$stamp"
  echo "review-stamp: $branch @ $sha"
else
  reviewed=""
  [ -f "$stamp" ] && reviewed=$(head -n1 "$stamp")
  if [ "$reviewed" != "$sha" ]; then
    echo "review-stamp.sh --publish: HEAD $sha は記録した head（${reviewed:-なし}）と違う。記録の後の差分を再レビューし、blocking が 0 件なら引数無しで記録し直す" >&2
    exit 1
  fi
fi

# ここから GitHub の status。付けられなくても手元の記録はあるので、記録のときは 0 で終わる。--publish は付けられなければ 1 で終わる。
skip() { [ "$mode" = publish ] && exit 1; exit 0; }
ou=$(git remote get-url origin 2>/dev/null) || skip
# gh api は github.com に問い合わせるので、ほかのホスト（GitHub Enterprise など）の origin には付けない。
# ローカルのパスは、テストのために github.com と同じに扱う（topic-merge-guard.sh の origin_repo と同じ）。
case "$ou" in *github.com[:/]*|/*|file://*) ;; *) skip ;; esac
repo=$(printf '%s\n' "$ou" | sed -E -e 's#/+$##' -e 's#\.git$##' -e 's#^.*[:/]([^/:]+)/([^/]+)$#\1/\2#')
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || skip

if ! command -v gh >/dev/null 2>&1; then
  echo "review-stamp: gh が無いので、コミットに記録（status）を付けなかった。手元の記録は残っている" >&2
  skip
fi

# origin のブランチの先頭を読む。認証の入力待ちや止まったネットワークで待ち続けないよう、git は入力を求めず 10 秒で切る。
# timeout が無い環境（macOS など）では、入力を求めない gh api で読む。
if command -v timeout >/dev/null 2>&1; then
  remote_tip=$(GIT_TERMINAL_PROMPT=0 timeout 10 git ls-remote origin "refs/heads/$branch" 2>/dev/null | awk 'NR == 1 { print $1 }') || remote_tip=""
else
  remote_tip=$(gh api "repos/$repo/branches/$branch" --jq .commit.sha 2>/dev/null) || remote_tip=""
fi
if [ -z "$remote_tip" ]; then
  echo "review-stamp: origin の $branch の先頭を読めなかった（まだ push していない、または通信できない）。push の後に review-stamp.sh --publish を実行すると、コミットにも記録（status）が付く。手元の記録は残っている"
  skip
fi
if [ "$remote_tip" != "$sha" ]; then
  echo "review-stamp: origin の $branch の先頭（$remote_tip）がこの head ではない。push の後に review-stamp.sh --publish を実行すると、コミットにも記録（status）が付く"
  skip
fi
if gh api -X POST "repos/$repo/statuses/$sha" -f state=success -f context=bigdaddy/isolated-review \
  -f description="isolated review: 0 blocking" >/dev/null 2>&1; then
  echo "review-stamp: $repo の $sha に status bigdaddy/isolated-review を付けた"
else
  echo "review-stamp: $repo の $sha に status を付けられなかった。手元の記録は残っている" >&2
  skip
fi
exit 0
