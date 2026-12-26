set -g __g_branch_prefix shaygan-

function __g_ts;     date '+%Y-%m-%d_%H-%M-%S'; end
function __g_base --description 'default branch of origin, nothing when origin/HEAD is not set'
    set -q __g_memo_base
    or set -g __g_memo_base (git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | string replace -r '^origin/' '')
    test -n "$__g_memo_base"; and echo $__g_memo_base
end
function __g_need_base --description 'guard: fail when the base branch is not known'
    test -n "$(__g_base)"; and return 0
    __g_err "no base branch: origin/HEAD is not set (git remote set-head origin --auto)"
    return 1
end
function __g_cur;    git rev-parse --abbrev-ref HEAD 2>/dev/null; end
function __g_top;    git rev-parse --show-toplevel 2>/dev/null; end
function __g_unclean; test -n "$(git status --porcelain)"; end
function __g_in_main; test (__g_top) = (__g_main_wt) 2>/dev/null; end
function __g_err;     echo $argv >&2; end

function __g_remote --description 'pick the remote to fetch/push from (prefers upstream over origin)'
    if not set -q __g_memo_remote
        set -g __g_memo_remote
        set -l names (git remote 2>/dev/null)
        if contains upstream $names; and test "$(git remote get-url upstream)" != "$(git remote get-url origin 2>/dev/null)"
            set __g_memo_remote upstream
        else if contains origin $names
            set __g_memo_remote origin
        end
    end
    test -n "$__g_memo_remote"; and echo $__g_memo_remote
end

function __g_remote_branch --description 'resolve the base as remote or local if remote is not available'
    set -l base (__g_base); or return 1
    set -l remote (__g_remote)
    test -n "$remote"; and git show-ref --verify --quiet refs/remotes/$remote/$base
    and echo $remote/$base; or echo $base
end

function __g_gh --description 'run gh with a short network timeout'
    command -v gh >/dev/null; or return 1
    set -l t (command -v timeout; or command -v gtimeout)
    if test -n "$t"
        $t 3 gh $argv
    else
        gh $argv
    end
end

function __g_remote_ref_for --description 'find a remote ref for a branch, preferring the chosen remote'
    set -l branch $argv[1]
    set -l remote (__g_remote)
    if test -n "$remote"; and git show-ref --verify --quiet refs/remotes/$remote/$branch
        echo $remote/$branch
        return
    end
    git for-each-ref --format='%(refname:short)' refs/remotes | string match -- "*/$branch" | head -1
end

function __g_ensure_local --description 'create a local branch from its remote ref if missing'
    set -l branch $argv[1]
    git show-ref --verify --quiet refs/heads/$branch; and return 0
    set -l rref (__g_remote_ref_for $branch)
    test -n "$rref"; and git branch --track $branch $rref
end

function __g_fetch_base --description 'fetch the base branch from the chosen remote'
    set -l remote (__g_remote); or return 1
    git fetch $remote (__g_base) 2>/dev/null
    or __g_err "fetch from $remote failed; using local base"
end

function __g_wt_path --description 'build a worktree path'
    test -n "$WORKTREES_DIR"; or begin; __g_err '$WORKTREES_DIR not set'; return 1; end
    echo $WORKTREES_DIR/(basename (__g_main_wt))-$argv[1]
end

function __g_wt_for --description 'find the existing worktree path for a given branch'
    git worktree list --porcelain \
        | awk -v b="branch refs/heads/$argv[1]" '/^worktree /{p=substr($0, 10)} $0==b{print p; exit}'
end

function __g_main_wt --description 'locate the main worktree directory from anywhere in the repo'
    set -l common_dir (git rev-parse --git-common-dir 2>/dev/null); or return 1
    string match -q '/*' "$common_dir"; or set common_dir (realpath $common_dir)
    dirname $common_dir
end

function __g_inprocess_abort --description 'abort if a git op (rebase/merge/cherry-pick/bisect) is in progress'
    set -l git_dir (git rev-parse --git-dir 2>/dev/null)
    for state_file in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD BISECT_LOG
        if test -e "$git_dir/$state_file"
            __g_err "git op in progress ($state_file); resolve first"
            return 1
        end
    end
end

function __g_prefix --description 'ensure a branch name carries the shaygan- prefix'
    string match -q "$__g_branch_prefix*" -- $argv[1]; and echo $argv[1]; or echo "$__g_branch_prefix$argv[1]"
end

function __g_branch_mine --description 'branch carries the prefix or has my commits ahead of base'
    set -l branch $argv[1]
    string match -q "$__g_branch_prefix*" -- $branch; and return 0
    set -q __g_memo_email; or set -g __g_memo_email (git config user.email)
    set -l email $__g_memo_email
    test -n "$email"; or return 1
    set -l base (__g_base)
    test -n "$base"; or return 1
    set -l mine (git log "$base..$branch" --author=$email --format=%H -1 2>/dev/null)
    test -n "$mine"
end

function __g_branch_cleanable --description 'branch carries nothing that is missing from base, or what it carries is mine'
    set -l ahead (git rev-list --count $argv[2]..$argv[1] 2>/dev/null)
    test "$ahead" = 0; and return 0
    __g_branch_mine $argv[1]
end

function __g_auto_stash --description 'stash dirty and untracked changes'
    __g_unclean; or return 0
    set -l name ",g/auto/$argv[1]>$argv[2]@"(__g_ts)
    git stash push -u -m $name; or return 1
    echo "Stashed: $name (restore: ,g unstash)"
end

function __g_stash_notice --description 'mention any auto-stash saved from a branch'
    set -l matches (git stash list --format=%gs | string match -e -- ",g/auto/$argv[1]>")
    test (count $matches) -eq 0; and return 0
    echo "Auto-stash for '$argv[1]' exists (restore: ,g unstash)"
end

function __g_switch --description 'switch to a branch: cd to its worktree, or stash and check out here'
    set -l branch $argv[1]
    set -l existing_path (__g_wt_for $branch)
    test -n "$existing_path"; and cd $existing_path; and return
    __g_auto_stash (__g_cur) $branch; or return 1
    if __g_ensure_local $branch
        git checkout $branch; or return 1
    else
        __g_gh pr checkout $branch
        or begin; __g_err "no ref found for '$branch'"; return 1; end
    end
    __g_stash_notice $branch
end

function __g_stash_worktree --description 'stash dirty+untracked in another worktree before removal (no prompt)'
    set -l wt_path $argv[1]
    test -d $wt_path; or return 0
    set -l ignored (git -C $wt_path status --porcelain --ignored | string match -r -g '^!! (.*)')
    if test (count $ignored) -gt 0
        __g_err "ignored files in $wt_path are not stashed: $ignored"
        gum confirm --default=false "Delete them with the worktree?"; or return 1
    end
    set -l st (git -C $wt_path status --porcelain)
    test (count $st) -eq 0; and return 0
    set -l branch (git -C $wt_path rev-parse --abbrev-ref HEAD 2>/dev/null)
    set -l name ",g/auto/$branch>removed@"(__g_ts)
    git -C $wt_path stash push -u -m $name; or return 1
    echo "$name (restore: ,g unstash)"
end

function __g_is_merged --description 'check if branch is merged into another (handles squash-merge)'
    git merge-base --is-ancestor $argv[1] $argv[2] 2>/dev/null; and return 0
    set -l merge_base (git merge-base $argv[2] $argv[1] 2>/dev/null); or return 1
    set -l branch_tree (git rev-parse "$argv[1]^{tree}")
    git log --format=%T $merge_base..$argv[2] | string match -q -- $branch_tree
end

function __g_clip --description 'pipe stdin into the available clipboard tool'
    if command -v pbcopy >/dev/null; pbcopy
    else if command -v wl-copy >/dev/null; wl-copy
    else if command -v xclip >/dev/null; xclip -selection clipboard
    else; cat >/dev/null; __g_err "no clipboard tool"; return 1; end
end

function __g_need_arg --description 'guard: print usage and fail if first arg is empty'
    test -n "$argv[1]"; and return 0
    __g_err "Usage: $argv[2..]"
    return 1
end

function __g_usage --description 'print the top-level ,g command help'
    echo "Usage: ,g <command> [args]"
    for fn in (functions --all | string match -r '^__g_cmd_.*')
        set -l name (string replace '__g_cmd_' '' $fn)
	set -l desc (functions -D -v $fn)[5]
        printf "  %-10s %s\n" $name $desc
    end
end

function __g_cmd_base --description 'print the detected base branch'
    __g_base
end

function __g_cmd_bco --description 'checkout the base branch'
    __g_inprocess_abort; or return 1
    __g_need_base; or return 1
    set -l base (__g_base)
    test (__g_cur) = $base; and echo "Already on $base"; and return
    __g_switch $base
end

function __g_cmd_new --description 'create a new branch off base (-w: in a new worktree)'
    __g_inprocess_abort; or return 1
    set -l to_wt false; set -l name ""
    for arg in $argv
        switch $arg
            case -w; set to_wt true
            case '-*'; __g_err "unknown flag: $arg"; return 1
            case '*'; set name $arg
        end
    end
    __g_need_arg "$name" ',g new <name> [-w]'; or return 1
    __g_need_base; or return 1
    set -l branch (__g_prefix $name)
    git show-ref --verify --quiet refs/heads/$branch
    and begin; __g_err "branch '$branch' already exists locally"; return 1; end
    set -l remote (__g_remote)
    test -n "$remote"; and git show-ref --verify --quiet refs/remotes/$remote/$branch
    and begin; __g_err "branch '$branch' already exists on $remote"; return 1; end
    __g_fetch_base
    set -l base_ref (__g_remote_branch)
    if test $to_wt = false
        __g_auto_stash (__g_cur) $branch; or return 1
        git checkout --no-track -b $branch $base_ref
        return
    end
    set -l worktree_path (__g_wt_path $branch); or return 1
    test -e $worktree_path; and begin; __g_err "path exists: $worktree_path"; return 1; end
    mkdir -p (dirname $worktree_path)
    git worktree add --no-track -b $branch $worktree_path $base_ref; and cd $worktree_path
end

function __g_convert_to_worktree --description 'move the current branch into a new worktree'
    set -l branch $argv[1]
    set -l worktree_path (__g_wt_path $branch); or return 1
    test -e $worktree_path; and begin; __g_err "path exists: $worktree_path"; return 1; end
    set -l name ",g/auto/$branch>$branch@"(__g_ts)": promote"
    set -l stashed false
    if __g_unclean
        git stash push -u -m $name; or return 1
        set stashed true
        echo "$name"
    end
    mkdir -p (dirname $worktree_path)
    if not begin; git checkout (__g_base); and git worktree add $worktree_path $branch; end
        test $stashed = true; and __g_err "stash kept: $name"
        return 1
    end
    cd $worktree_path
    test $stashed = true; and git stash pop
end

function __g_cmd_co --description 'checkout my branches (-a/--all every branch incl. remote, -d delete, -w worktree, - previous)'
    __g_inprocess_abort; or return 1
    set -l all false; set -l del false; set -l to_wt false; set -l query ""
    for arg in $argv
        switch $arg
            case -a --all; set all true
            case -d; set del true
            case -w; set to_wt true
            case -; set query -
            case '-*'; __g_err "unknown flag: $arg"; return 1
            case '*'; set query $arg
        end
    end

    if test "$query" = -
        set -l prev (git rev-parse --verify --quiet --abbrev-ref '@{-1}')
        test -n "$prev"; or begin; __g_err "no previous branch"; return 1; end
        __g_switch $prev
        return
    end

    set -l worktree_branches; set -l worktree_paths; set -l listed_path
    for line in (git worktree list --porcelain)
        string match -q 'worktree *' -- $line; and set listed_path (string sub -s 10 -- $line)
        string match -q 'branch refs/heads/*' -- $line; or continue
        set -a worktree_branches (string sub -s 19 -- $line); set -a worktree_paths $listed_path
    end
    set -l branches
    for branch in (git branch --format='%(refname:short)' | string match -v '(*')
        test $all = true
        or __g_branch_mine $branch
        or contains $branch $worktree_branches
        and set -a branches $branch
    end

    if test $all = true
        set -l remote (__g_remote)
        test -n "$remote"; and git fetch --prune --quiet $remote 2>/dev/null
        for rb in (git for-each-ref --format='%(refname:short)' refs/remotes)
            string match -q -- '*/*' $rb; or continue
            string match -q -r '(^|/)HEAD$' -- $rb; and continue
            set -l short (string replace -r '^[^/]+/' '' -- $rb)
            contains $short $branches; or set -a branches $short
        end
    else
        for head in (__g_gh pr list --author '@me' --state open --json headRefName -q '.[].headRefName' 2>/dev/null)
            contains $head $branches; or set -a branches $head
        end
    end

    test -n "$query"; and set branches (string match -- "*$query*" $branches)
    test (count $branches) -gt 0; or begin; __g_err "no matches"; return 1; end

    set -l pr_data (__g_gh pr list --state all --json number,state,headRefName -L 300 -q '.[] | "\(.headRefName)\t#\(.number) \(.state)"' 2>/dev/null)

    set -l wts; set -l prs
    set -l max_branch_w 0; set -l max_wt_w 0
    for branch in $branches
        set -l bw (string length -- $branch)
        test $bw -gt $max_branch_w; and set max_branch_w $bw
        set -l wpath ""
        set -l wt_index (contains -i -- $branch $worktree_branches); and set wpath $worktree_paths[$wt_index]
        set -a wts "$wpath"
        set -l ww (string length -- "$wpath")
        test $ww -gt $max_wt_w; and set max_wt_w $ww
        set -l pr ""
        for p in $pr_data
            set -l prefix $branch\t
            string match -q -- "$prefix*" $p; and set pr (string replace -- $prefix '' $p); and break
        end
        set -a prs "$pr"
    end

    set -l items
    for i in (seq (count $branches))
        set -a items (printf '%-*s  %-*s  %s' $max_branch_w $branches[$i] $max_wt_w "$wts[$i]" "$prs[$i]")
    end
    set -l sel (printf '%s\n' $items | gum choose --height 20 --header "branch:")
    test -z "$sel"; and echo "No selection"; and return 1
    set -l branch (string split -n ' ' -- $sel)[1]

    if test $del = true
        test $branch = (__g_base); and __g_err "refusing to delete base"; and return 1
        set -l existing_path (__g_wt_for $branch)
        set -l msg "Delete '$branch'"; test -n "$existing_path"; and set msg "$msg and worktree '$existing_path'"
        gum confirm --default=false "$msg?"; or begin; echo Cancelled; return 1; end
        set -l main_worktree (__g_main_wt)
        test "$existing_path" = "$main_worktree"; and begin; __g_err "'$branch' is checked out in the main worktree"; return 1; end
        if test -n "$existing_path"
            __g_stash_worktree $existing_path; or return 1
            test "$existing_path" = (__g_top); and cd $main_worktree
            git worktree remove $existing_path --force
        end
        git branch -D $branch
        return
    end

    if test $to_wt = true
        test $branch = (__g_cur); and __g_in_main; and __g_convert_to_worktree $branch; and return
        set -l existing_path (__g_wt_for $branch)
        test -n "$existing_path"; and cd $existing_path; and return
        __g_ensure_local $branch
        or begin; __g_err "no local or remote ref for '$branch'"; return 1; end
        set -l new_path (__g_wt_path $branch); or return 1
        test -e $new_path; and begin; __g_err "path exists: $new_path"; return 1; end
        mkdir -p (dirname $new_path)
        git worktree add $new_path $branch; and cd $new_path
        return
    end

    __g_switch $branch
end

function __g_cmd_sync --description 'fast-forward the base branch from its remote'
    __g_inprocess_abort; or return 1
    set -l remote (__g_remote); or begin; __g_err "no remote"; return 1; end
    __g_need_base; or return 1
    set -l base (__g_base)
    if test (__g_cur) != $base
        git fetch $remote $base
        return
    end
    git fetch $remote $base; and git merge --ff-only $remote/$base
    or begin; __g_err "non-fast-forward on $base"; return 1; end
end

function __g_cmd_merge --description 'merge the base branch into the current branch'
    __g_inprocess_abort; or return 1
    __g_need_base; or return 1
    __g_fetch_base
    git merge (__g_remote_branch)
    or begin; __g_err "conflict: git merge --continue | --abort"; return 1; end
end

function __g_cmd_rebase --description 'rebase the current branch onto the base branch'
    __g_inprocess_abort; or return 1
    __g_need_base; or return 1
    __g_fetch_base
    git rebase (__g_remote_branch)
    or begin; __g_err "conflict: git rebase --continue | --abort"; return 1; end
end

function __g_cmd_squash --description 'soft-reset to base and re-commit, squashing all branch commits'
    __g_inprocess_abort; or return 1
    __g_need_base; or return 1
    set -l base (__g_base)
    set -l fork (git merge-base (__g_remote_branch) HEAD)
    or begin; __g_err "no common commit with $base"; return 1; end
    set -l commit_count (git rev-list --count $fork..HEAD)
    test $commit_count -eq 0; and echo "Nothing to squash"; and return 1
    echo "Squashing $commit_count commit(s) ahead of $base..."
    git reset --soft $fork; and git commit
end

function __g_cmd_cmp --description 'show commits on the current branch that are not on the base'
    __g_need_base; or return 1
    __g_fetch_base
    git log (__g_remote_branch)..HEAD
end

function __g_cmd_diff --description 'review the full branch diff against the base in hunk'
    __g_need_base; or return 1
    __g_fetch_base
    hunk diff (__g_remote_branch)...HEAD $argv
end

function __g_cmd_done --description 'delete a finished branch and its worktree (-d forces unmerged)'
    __g_inprocess_abort; or return 1
    set -l force false; contains -- -d $argv; and set force true
    __g_need_base; or return 1
    set -l cur (__g_cur)
    set -l base (__g_base)
    test $cur = $base; and __g_err "on base; nothing to do"; and return 1

    __g_fetch_base
    set -l ref (__g_remote_branch)
    set -l merged false; __g_is_merged $cur $ref; and set merged true
    set -l pr_state ""; set -l pr_num ""
    if test $merged = false
        set -l prs (command -v gh >/dev/null; and gh pr view $cur --json state,number,headRefOid -q '.state + " " + (.number|tostring) + " " + .headRefOid' 2>/dev/null)
        set pr_state (string split ' ' -- $prs)[1]
        set pr_num (string split ' ' -- $prs)[2]
        set -l pr_head (string split ' ' -- $prs)[3]
        test "$pr_state" = MERGED; and git merge-base --is-ancestor $cur "$pr_head" 2>/dev/null; and set merged true
    end

    if test $merged = false
        test $force = false
        and begin; __g_err "'$cur' not merged; use -d to force"; return 1; end
        test "$pr_state" = OPEN; and __g_err "PR #$pr_num still open"
        gum confirm --default=false "Delete unmerged '$cur'?"
        or begin; echo Cancelled; return 1; end
    end

    set -l here (__g_top)
    if not __g_in_main
        set -l main_worktree (__g_main_wt)
        test -d $main_worktree; or begin; __g_err "main worktree missing: $main_worktree"; return 1; end
        __g_stash_worktree $here; or return 1
        cd $main_worktree
        git worktree remove $here --force; and git branch -D $cur; or return 1
    else
        __g_auto_stash $cur $base; or return 1
        git checkout $base; or return 1
        set -l other (__g_wt_for $cur)
        if test -n "$other"; and test "$other" != "$here"
            __g_stash_worktree $other; or return 1
            git worktree remove $other --force
        end
        git branch -D $cur; or return 1
    end
    echo "removed '$cur'"

    set -l remote (__g_remote)
    if test -n "$remote"
        echo ""
        echo "To clean remote:"
        echo "  git push $remote --delete $cur"
        test -n "$pr_num"; and test "$pr_state" != MERGED; and test "$pr_state" != CLOSED
        and echo "  gh pr close $pr_num"
        test (__g_cur) = $base; and git merge --ff-only $ref
    end
    return 0
end

function __g_pr_create --description 'push branch, open a PR via gh, and copy a review message'
    command -v gh >/dev/null; or begin; __g_err "gh required"; return 1; end
    set -l remote (__g_remote); or begin; __g_err "no remote"; return 1; end
    git push -u $remote (__g_cur); and gh pr create --fill-first; and __g_pr_share
end

function __g_pr_open --description 'open the PR for the current branch in the browser'
    gh pr view --web $argv
end

function __g_pr_share --description 'copy PR link and title to clipboard to share'
    command -v gh >/dev/null; or begin; __g_err "gh required"; return 1; end
    set -l link $argv[1]
    test -n "$link"; or set link (gh pr view --json url --jq .url 2>/dev/null)
    set -l pr (string match -r '((?:[^/]+/)?[^/]+/[^/]+)/pull/(\d+)' -- $link)
    test (count $pr) -eq 3; or begin; __g_err "bad PR link: $link"; return 1; end
    set -l title (gh pr view $pr[3] -R $pr[2] --json title -q .title 2>/dev/null)
    set -l text "Please review: $title
$link"
    echo $text | __g_clip
    echo "Copied:"; echo $text
end

function __g_cmd_pr --description 'PR commands'
    set -l sub $argv[1]
    __g_need_arg "$sub" ',g pr <create|open|share [link]>'; or return 1
    set -e argv[1]
    set -l fn __g_pr_$sub
    functions -q $fn; or begin; __g_err "unknown pr: $sub"; return 1; end
    $fn $argv
end

function __g_cmd_stash --description 'save a labelled manual stash (under ,g/manual/...)'
    __g_need_arg "$argv[1]" ',g stash <msg>'; or return 1
    set -l name ",g/manual/"(__g_cur)"@"(__g_ts)": "(string join ' ' $argv)
    git stash push -u -m $name; and echo "$name"
end

function __g_cmd_unstash --description 'pick and pop a stash (prefers ,g/-prefixed ones)'
    set -l all (git stash list)
    test (count $all) -eq 0; and echo "No stashes"; and return 1
    set -l mine (string match -- '*,g/*' $all)
    set -l list $mine; test (count $mine) -eq 0; and set list $all
    set -l sel (printf '%s\n' $list | gum choose --height 15 --header "stash:")
    test -z "$sel"; and echo "No selection"; and return 1
    git stash pop (string split ':' -m 1 -- $sel)[1]
end

function __g_cmd_status --description 'show worktree kind, ahead/behind base, and PR state'
    set -l facts (git rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD 2>/dev/null)
    set -l top $facts[1]; set -l common_dir $facts[2]; set -l cur $facts[3]
    set -l base (__g_base); set -l ref (__g_remote_branch)
    set -l kind main; test "$top" = "$(path dirname (path resolve $common_dir))"; or set kind linked
    echo "worktree:  $top  ($kind)"
    set -l counts
    test -n "$ref"; and set counts (git rev-list --left-right --count $ref...HEAD 2>/dev/null | string split \t)
    if test (count $counts) -eq 2
        echo "vs base:   $counts[2] ahead, $counts[1] behind ($ref)"
    end
    set -l pr_state unknown
    set -l output (__g_gh pr view $cur --json state -q .state 2>&1)
    if string match -q '*no pull requests*' -- $output
        set pr_state none
    else if test -n "$output"; and not string match -q '* *' -- $output
        set pr_state $output
    end
    echo "pr state:  $pr_state"
    if test "$cur" != "$base"; and test (count $counts) -eq 2; and test $counts[2] -gt 0
        echo ""; echo "Commits ahead of $ref:"; git log --oneline $ref..HEAD
    end
    return 0
end

function __g_cmd_clean --description 'delete my merged branches (--all/--prune wipes every non-base branch)'
    __g_inprocess_abort; or return 1
    __g_need_base; or return 1
    set -l base (__g_base); set -l cur (__g_cur)
    if contains -- --all $argv; or contains -- --prune $argv
        gum confirm --default=false "Delete every branch except '$base'?"
        or begin; echo Cancelled; return 1; end
        test $cur != $base; and begin; __g_auto_stash $cur $base; and git checkout $base; or return 1; end
        for branch in (git branch --format='%(refname:short)' | string match -v '(*' | string match -v $base)
            set -l worktree_path (__g_wt_for $branch)
            if test -n "$worktree_path"
                __g_stash_worktree $worktree_path; or return 1
                git worktree remove $worktree_path --force 2>/dev/null
            end
            git branch -D $branch
        end
        return
    end
    __g_fetch_base
    set -l ref (__g_remote_branch)
    set -l pr_merged
    command -v gh >/dev/null
    and set pr_merged (gh pr list --state merged --json headRefName,headRefOid -L 300 -q '.[] | "\(.headRefName) \(.headRefOid)"' 2>/dev/null)
    set -l main_worktree (__g_main_wt)
    set -l deleted 0
    for tip in (git branch --format='%(refname:short) %(objectname)' | string match -v '(*')
        set -l branch (string split -m 1 ' ' -- $tip)[1]
        test $branch = $base; and continue
        test $branch = $cur; and continue
        __g_is_merged $branch $ref; or contains -- $tip $pr_merged; or continue
        __g_branch_cleanable $branch $ref; or continue
        set -l worktree_path (__g_wt_for $branch)
        test "$worktree_path" = "$main_worktree"; and continue
        if test -n "$worktree_path"
            __g_stash_worktree $worktree_path; or return 1
            git worktree remove $worktree_path --force 2>/dev/null
        end
        echo "Deleting: $branch"
        git branch -D $branch
        set deleted (math $deleted + 1)
    end
    test $deleted -eq 0; and echo "Nothing to clean"
    return 0
end

function __g_cmd_coauthored --description 'print a Co-authored-by line for a GitHub username'
    set -l user $argv[1]
    __g_need_arg "$user" ',g coauthored <user>'; or return 1
    set -l data (curl -s https://api.github.com/users/$user)
    printf "Co-authored-by: %s <%d+%s@users.noreply.github.com>\n" \
        (echo $data | jq -r '.name // .login') (echo $data | jq .id) $user
end

function ,g --description 'dispatcher: route ,g <sub> to __g_cmd_<sub>'
    set -l sub $argv[1]
    test -z "$sub"; and __g_usage; and return 1
    set -e argv[1]
    set -e __g_memo_base __g_memo_remote __g_memo_email
    set -l fn __g_cmd_$sub
    functions -q $fn; or begin; __g_err "unknown: $sub"; __g_usage; return 1; end
    $fn $argv
end
