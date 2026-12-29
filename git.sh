#!/bin/bash
# git.sh - small git helpers. Run without arguments for a menu.
#
#   ./git.sh update <branch>   Refresh a local branch from the remote without switching to it
#   ./git.sh <branch>          Same as above
#   ./git.sh undo [count]      Undo the last commit(s), files keep their changes (default 1)
#   ./git.sh undo-push [count] Undo the last commit(s) and force push the branch
#
# Settings (environment variables):
#   REMOTE=origin   Remote to fetch from / push to
#   RESET=mixed     How "undo" treats the changes:
#                     soft  = keep them staged
#                     mixed = keep them unstaged
#                     hard  = DELETE them
# Example: RESET=soft ./git.sh undo 2

REMOTE="${REMOTE:-origin}"
RESET="${RESET:-mixed}"

update_branch() {
    local branch="$1"
    if [ -z "$branch" ]; then
        echo "❌ Please specify a branch name"
        return 1
    fi

    echo "🔄 Updating local '$branch' from $REMOTE/$branch"
    if [ "$branch" = "$(git branch --show-current)" ]; then
        # git refuses to fetch into the checked out branch
        git pull --ff-only "$REMOTE" "$branch" || return 1
    else
        git fetch "$REMOTE" "$branch:$branch" || return 1
    fi
    echo "✅ '$branch' is now at: $(git log -1 --oneline "$branch" --)"
}

undo_commits() {
    local push="$1" count="${2:-1}" branch answer
    branch=$(git branch --show-current)

    if [ -z "$branch" ]; then
        echo "❌ Could not determine the current branch."
        return 1
    fi
    if ! [[ "$count" =~ ^[1-9][0-9]*$ ]] || ! git rev-parse -q --verify "HEAD~$count" >/dev/null; then
        echo "❌ Cannot undo '$count' commit(s)."
        return 1
    fi
    case "$RESET" in
        soft|mixed|hard) ;;
        *) echo "❌ RESET must be soft, mixed or hard."; return 1 ;;
    esac

    echo "These commits will be removed from '$branch' (reset: $RESET):"
    git log --oneline -n "$count"
    [ "$RESET" = hard ] && echo "⚠️  hard also DELETES their changes and all uncommitted work."
    [ "$push" = yes ] && echo "⚠️  '$branch' will be FORCE PUSHED to $REMOTE."
    read -r -p "Continue? (y/n): " answer
    [ "$answer" = y ] || { echo "Cancelled."; return 0; }

    git reset "--$RESET" "HEAD~$count" || return 1
    if [ "$push" = yes ]; then
        # with-lease: refuses if somebody else pushed in the meantime
        git push --force-with-lease "$REMOTE" "$branch" || return 1
    fi
    echo "✅ Done!"
}

menu() {
    local choice value mode
    echo "Branch: $(git branch --show-current)   Remote: $REMOTE"
    echo
    echo "1. Update a branch from the remote (without switching to it)"
    echo "2. Undo last commit(s), local only"
    echo "3. Undo last commit(s) and force push"
    echo
    read -r -p "Choice (Enter = quit): " choice
    case "$choice" in
        1)
            git branch --format='  %(refname:short)'
            read -r -p "Branch: " value
            update_branch "$value"
            ;;
        2|3)
            read -r -p "How many commits? [1]: " value
            read -r -p "Changes: soft = keep staged, mixed = keep unstaged, hard = delete [$RESET]: " mode
            RESET="${mode:-$RESET}"
            undo_commits "$([ "$choice" = 3 ] && echo yes || echo no)" "${value:-1}"
            ;;
    esac
}

git rev-parse --git-dir >/dev/null || exit 1

case "${1:-}" in
    "")        menu ;;
    -h|--help) sed -n '2,16s/^# \{0,1\}//p' "$0" ;;
    update)    update_branch "$2" ;;
    undo)      undo_commits no "$2" ;;
    undo-push) undo_commits yes "$2" ;;
    *)         update_branch "$1" ;;
esac
