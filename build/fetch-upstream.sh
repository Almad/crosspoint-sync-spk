#!/bin/sh
# Export one upstream commit into <work>/src.
#
# Usage: fetch-upstream.sh <work-dir> <repo-url> <ref> [local-checkout]
#
# Writes <work>/src (the committed tree only, so no .env or local data),
# <work>/src.commit (full SHA) and <work>/src.epoch (commit time, used as
# SOURCE_DATE_EPOCH). With a local checkout its HEAD is used and <ref> is
# ignored. Runs on the host: needs git and tar.
set -eu

work=$1
repo=$2
ref=$3
checkout=${4:-}

mkdir -p "$work"

if [ -n "$checkout" ]; then
    git_dir=$(git -C "$checkout" rev-parse --absolute-git-dir)
    commit=$(git -C "$checkout" rev-parse 'HEAD^{commit}')
    if [ -n "$(git -C "$checkout" status --porcelain)" ]; then
        echo "warning: $checkout has uncommitted changes; they are NOT in the build" >&2
    fi
    echo "upstream: local checkout $checkout at $commit"
else
    git_dir=$work/upstream.git
    [ -d "$git_dir" ] || git init -q --bare "$git_dir"
    if git --git-dir="$git_dir" cat-file -e "${ref}^{commit}" 2>/dev/null; then
        commit=$(git --git-dir="$git_dir" rev-parse "${ref}^{commit}")
    else
        git --git-dir="$git_dir" fetch -q --depth 1 "$repo" "$ref"
        commit=$(git --git-dir="$git_dir" rev-parse 'FETCH_HEAD^{commit}')
    fi
    echo "upstream: $repo at $commit"
fi

if [ "$(cat "$work/src.commit" 2>/dev/null || true)" != "$commit" ] || [ ! -d "$work/src" ]; then
    rm -rf "$work/src"
    mkdir -p "$work/src"
    git --git-dir="$git_dir" archive "$commit" | tar -x -C "$work/src"
    git --git-dir="$git_dir" log -1 --format=%ct "$commit" > "$work/src.epoch"
    echo "$commit" > "$work/src.commit"
fi
