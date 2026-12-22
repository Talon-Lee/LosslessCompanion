#!/bin/bash
# Automatic checkpoint of the working tree and backup of the installed app.
#
#   Tools/checkpoint.sh                 make a checkpoint and an app backup, if something changed
#   Tools/checkpoint.sh hook            the same for a Claude Code hook: always exits 0
#   Tools/checkpoint.sh list            list the checkpoints and the automatic app backups
#   Tools/checkpoint.sh restore-help    print the commands that bring files back (changes nothing)
#
# A checkpoint is a commit under refs/checkpoints/ that holds every file git does not ignore,
# untracked files included. It is built in a temporary index, so the working tree, the real
# index, HEAD and the branches stay as they are. A normal push, also with --tags or --all,
# does not send refs/checkpoints/. Do not use `git push --mirror`: it would.
#
# Nothing here deletes a checkpoint or a backup.

set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=en_US.UTF-8
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_NAMESPACE

mode=${1:-run}
self="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"

# Only a run by hand reports a failure in the exit status. A hook must never stop work.
finish() {
    [ "$mode" = hook ] && exit 0
    exit "$1"
}
stop() {
    echo "checkpoint FAILED: $1"
    finish 1
}

root=$(cd "$(dirname "$self")/.." && git rev-parse --show-toplevel 2>/dev/null) || stop "not inside a git repository"
cd "$root" || stop "cannot open $root"
common=$(cd "$(git rev-parse --git-common-dir)" && pwd -P) || stop "cannot find the .git folder"

app="dist/LosslessCompanion.app"
backups="Backups"
state="$common/checkpoint-app-backup"      # the app in the last automatic backup
lock="$common/checkpoint.lock"

newest() { git for-each-ref --sort=-refname --count=1 --format='%(refname)' refs/checkpoints/; }

# Identifies the installed app: its signature's CDHash, or a hash of its files if it is unsigned.
app_id() {
    local id
    id=$(codesign -d -vvv "$app" 2>&1 | sed -n 's/^CDHash=//p')
    if [ -n "$id" ]; then
        echo "cdhash:$id"
    else
        echo "files:$(find "$app" -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1)"
    fi
}

# Both functions below set `said` (a few words for the output line) and return 1 on failure.

save_tree() {
    local tmp tree last base stamp commit count err
    tmp=$(mktemp -d "$common/checkpoint-tmp.XXXXXX") || { said="no temporary folder"; return 1; }
    # shellcheck disable=SC2064
    trap "rm -f '$tmp/index' '$tmp/index.lock' '$tmp/err'; rmdir '$tmp' 2>/dev/null" EXIT
    err="$tmp/err"

    # Starting from a copy of the real index saves hashing the unchanged files again.
    # -p keeps its time: with a newer one, git misses a same-size edit made in the second it was written.
    local index
    index=$(git rev-parse --git-path index)
    if [ -f "$index" ]; then cp -p "$index" "$tmp/index"; else GIT_INDEX_FILE="$tmp/index" git read-tree HEAD; fi

    # Backups/ and Archive/ stay out even where .git/info/exclude does not list them (a new clone).
    # Where it does, git refuses a pathspec that names them, so leave it out.
    local paths dir
    paths=(.)
    for dir in Backups Archive; do
        git check-ignore -q "$dir" || paths+=(":(exclude)$dir")
    done
    if ! GIT_INDEX_FILE="$tmp/index" git -c core.fsmonitor=false add -A -- "${paths[@]}" 2>"$err" ||
       ! tree=$(GIT_INDEX_FILE="$tmp/index" git write-tree 2>"$err"); then
        said="git: $(grep -v '^warning:' "$err" | head -1 | cut -c1-160)"
        return 1
    fi

    last=$(newest)
    if [ -n "$last" ] && [ "$(git rev-parse "$last^{tree}")" = "$tree" ]; then
        said="no changes since ${last##*/}"
        return 0
    fi

    base=${last##*/}
    base=${base:-HEAD}
    count=$(git diff-tree -r --name-only "${last:-HEAD}" "$tree" | wc -l | tr -d ' ')
    stamp=$(date +%Y%m%d-%H%M%S)
    while git rev-parse -q --verify "refs/checkpoints/$stamp" >/dev/null; do
        sleep 1
        stamp=$(date +%Y%m%d-%H%M%S)
    done
    commit=$(GIT_AUTHOR_NAME=checkpoint GIT_AUTHOR_EMAIL=checkpoint@localhost \
             GIT_COMMITTER_NAME=checkpoint GIT_COMMITTER_EMAIL=checkpoint@localhost \
             git commit-tree "$tree" -p HEAD -m "$count file(s) changed since $base" 2>"$err") &&
        git update-ref "refs/checkpoints/$stamp" "$commit" "" 2>"$err" ||
        { said="git: $(head -1 "$err" | cut -c1-160)"; return 1; }
    said="saved $stamp ($count file(s) changed)"
}

save_app() {
    local id name part
    [ -d "$app" ] || { said="no installed app here"; return 0; }
    id=$(app_id)
    [ -f "$state" ] && [ "$(head -1 "$state")" = "$id" ] && { said="app unchanged"; return 0; }

    # A signed app that does not verify is probably being replaced right now. The next run tries again.
    case "$id" in cdhash:*)
        codesign --verify --strict "$app" 2>/dev/null || { said="app backup skipped: its signature does not verify"; return 1; } ;;
    esac

    mkdir -p "$backups" || { said="cannot create $backups"; return 1; }
    name="dist-LosslessCompanion-$(date +%Y%m%d-%H%M%S)-auto.tar.gz"
    part="$backups/.$name.partial"
    if ! tar -czf "$part" -C "$(dirname "$app")" "$(basename "$app")" 2>/dev/null ||
       ! tar -tzf "$part" >/dev/null 2>&1; then
        rm -f "$part"
        said="app backup: could not write the archive"
        return 1
    fi
    if [ "$(app_id)" != "$id" ]; then
        rm -f "$part"
        said="app backup skipped: the app changed meanwhile"
        return 1
    fi
    mv -n "$part" "$backups/$name" && [ ! -e "$part" ] || { said="app backup: could not name the archive"; return 1; }
    printf '%s\n%s\n' "$id" "$name" > "$state"
    said="app backed up to $backups/$name"
}

case "$mode" in
run|hook)
    # lockf holds the lock for as long as the inner run lives, so a crash cannot leave it behind.
    lockf -k -s -t 20 "$lock" "$self" "locked-$mode"
    status=$?
    [ "$status" -eq 75 ] && stop "another checkpoint is still running"
    [ "$status" -gt 1 ] && stop "stopped with status $status"
    finish "$status"
    ;;
locked-run|locked-hook)
    result=0
    if save_tree; then line="checkpoint: $said"; else line="checkpoint FAILED: $said"; result=1; fi
    if save_app; then line="$line; $said"; else line="$line; FAILED: $said"; result=1; fi
    echo "$line"
    exit "$result"
    ;;
list)
    echo "Checkpoints (newest first):"
    git for-each-ref --sort=-refname --format='  %(refname:lstrip=2)  %(contents:subject)' refs/checkpoints/
    echo "Automatic app backups (newest first):"
    find "$backups" -maxdepth 1 -name 'dist-LosslessCompanion-*-auto.tar.gz' 2>/dev/null | sort -r | sed 's/^/  /'
    ;;
restore-help)
    last=$(newest)
    [ -n "$last" ] || stop "there is no checkpoint yet"
    name=${2:-${last##*/}}
    git rev-parse -q --verify "refs/checkpoints/$name" >/dev/null || stop "no checkpoint named $name (see: Tools/checkpoint.sh list)"
    cat <<EOF
Nothing has been changed. These are the commands for checkpoint $name.
Run Tools/checkpoint.sh first, so that the present state can be brought back too.

See what differs from the newest checkpoint (which is now, after that run):
  git diff --stat refs/checkpoints/$name \$(git for-each-ref --sort=-refname --count=1 --format='%(refname)' refs/checkpoints/)

Bring back one file (replaces the present one):
  git restore --source=refs/checkpoints/$name --worktree -- "path/to/file"

Look at everything in a separate folder:
  mkdir /tmp/lc-$name && git archive refs/checkpoints/$name | tar -x -C /tmp/lc-$name

Bring back the whole tree (replaces every present file; files that are new since then and
that git does not track yet stay where they are):
  git restore --source=refs/checkpoints/$name --worktree -- .

Bring back the installed app: unpack a backup outside dist/, then follow
"Installing a new build into dist/" in CLAUDE.md (ask the user first):
  mkdir /tmp/lc-app && tar -xzf "$backups/<name>-auto.tar.gz" -C /tmp/lc-app
EOF
    ;;
*)
    echo "usage: Tools/checkpoint.sh [hook | list | restore-help [name]]"
    exit 64
    ;;
esac
