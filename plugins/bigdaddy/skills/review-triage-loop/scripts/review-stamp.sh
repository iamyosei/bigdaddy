#!/bin/sh
# 隔離レビューで blocking が 0 件になった head を、ブランチごとに 1 つ記録する。
# 記録は push 前の hook（hooks/review-push-guard.sh）が読み、記録より後に振る舞いを変えるコミットがあれば push を止める。
# origin のブランチの先頭がこの head と同じなら（push 済みなら）、GitHub のコミットにも status（bigdaddy/isolated-review）を付ける。
# topic へのマージの hook（hooks/topic-merge-guard.sh）は、手元の記録が head と違っても、head にこの status があれば通す。
# Why: 手元の記録はコンテナの中にしか無く、別のセッションに引き継ぐと消える。コミットに付けた status は GitHub に残る。
# Why: status は GitHub にあるコミットにしか付けられないので、push の前の実行では付けない。push の後にもう一度実行する。
#      付けられなくても手元の記録は残るので、失敗しても止めない。
# 使い方: review-stamp.sh   （作業ディレクトリのリポジトリで、いまの HEAD を記録する。push の後にもう一度実行すると status も付く）
set -eu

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
mkdir -p "$(dirname "$stamp")"
printf '%s\n' "$sha" > "$stamp"
echo "review-stamp: $branch @ $sha"

# ここから GitHub の status。どこで失敗しても、手元の記録は済んでいるので 0 で終わる。
ou=$(git remote get-url origin 2>/dev/null) || exit 0
# gh api は github.com に問い合わせるので、ほかのホスト（GitHub Enterprise など）の origin には付けない。
# ローカルのパスは、テストのために github.com と同じに扱う（topic-merge-guard.sh の origin_repo と同じ）。
case "$ou" in *github.com[:/]*|/*|file://*) ;; *) exit 0 ;; esac
repo=$(printf '%s\n' "$ou" | sed -E -e 's#/+$##' -e 's#\.git$##' -e 's#^.*[:/]([^/:]+)/([^/]+)$#\1/\2#')
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || exit 0

remote_tip=$(git ls-remote origin "refs/heads/$branch" 2>/dev/null | awk 'NR == 1 { print $1 }') || remote_tip=""
if [ "$remote_tip" != "$sha" ]; then
  echo "review-stamp: origin の $branch はまだこの head ではない。push の後にもう一度実行すると、コミットにも記録（status）が付く"
  exit 0
fi
if ! command -v gh >/dev/null 2>&1; then
  echo "review-stamp: gh が無いので、コミットに記録（status）を付けなかった" >&2
  exit 0
fi
if gh api -X POST "repos/$repo/statuses/$sha" -f state=success -f context=bigdaddy/isolated-review \
  -f description="isolated review: 0 blocking" >/dev/null 2>&1; then
  echo "review-stamp: $repo の $sha に status bigdaddy/isolated-review を付けた"
else
  echo "review-stamp: $repo の $sha に status を付けられなかった。手元の記録は残っている" >&2
fi
exit 0
