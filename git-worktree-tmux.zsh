#!/bin/zsh

# Git Worktree + Tmux Helper Functions
# =====================================
#
# These functions help manage git worktrees with tmux sessions for better workflow
# when using tools like Claude Code while working on different branches.
#
# Usage:
#   wt main                       - Switch to main repository tmux session
#   wt <branch-name>              - Switch to worktree and tmux session for existing branch
#   wt -b <branch-name>           - Create new branch and worktree, then switch to it
#   wt-rebase                     - Fetch latest main and rebase current branch
#   wt-rm <branch-name>           - Remove specific worktree and its tmux session
#   wt-clean                      - Remove all worktrees except main (must run from main session)
#   wt-list                       - List all worktrees
#   wt-server start               - Start Rails server on calculated port for current worktree
#   wt-server port                - Show the port assigned to current worktree
#   wt-server link                - Show clickable URL for current worktree
#   wt-server list                - List all worktrees with their ports and server status
#
# How it works:
#   - Creates worktrees alongside main repo: /parent/myproject -> /parent/myproject-branch-name
#   - Branch names with slashes (feature/foo) become directory names (feature-foo)
#   - Tmux sessions named: <project-name>-<branch-name>
#   - Use -b flag to create new branches from 'main' (like git checkout -b)
#   - Assigns deterministic ports (3001-3200) based on branch name hash
#   - Main repo uses port 3000, worktrees use calculated ports
#   - Must be run from within a git repository
#
# Configuration (.wt-config.json in repo root):
#   {
#     "copy": [
#       ".env.development",
#       "config/credentials",
#       ".nvim.lua"
#     ]
#   }
#   - copy: Files/dirs to copy from main repo to worktrees (gitignored files, vim config, etc.)


# Helper function: Read .wt-config.json from main worktree
# Returns the config content or empty if not found
_wt_read_config() {
    local main_worktree="$1"
    local config_file="${main_worktree}/.wt-config.json"

    if [[ -f "$config_file" ]]; then
        cat "$config_file"
    fi
}


# Helper function: Copy files from config
# Reads 'copy' array from .wt-config.json and copies files to worktree
_wt_copy_files() {
    local main_worktree="$1"
    local worktree_dir="$2"

    local config=$(_wt_read_config "$main_worktree")

    if [[ -z "$config" ]]; then
        echo "  No .wt-config.json found, skipping file copy"
        return 0
    fi

    # Check if jq is available
    if ! command -v jq &>/dev/null; then
        echo "  Warning: jq not installed, cannot parse .wt-config.json"
        echo "  Install with: brew install jq"
        return 1
    fi

    # Get copy array from config
    local copy_paths=$(echo "$config" | jq -r '.copy[]?' 2>/dev/null)

    if [[ -z "$copy_paths" ]]; then
        echo "  No files configured to copy in .wt-config.json"
        return 0
    fi

    echo "Copying files from .wt-config.json..."

    # Process each path to copy
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue

        local source_path="${main_worktree}/${path}"
        local target_path="${worktree_dir}/${path}"

        # Check if source exists
        if [[ ! -e "$source_path" ]]; then
            echo "  ⚠ Source not found: $path"
            continue
        fi

        # Create parent directory if needed
        local target_parent="${target_path%/*}"
        if [[ ! -d "$target_parent" ]]; then
            /bin/mkdir -p "$target_parent"
        fi

        # Copy file or directory
        if [[ -d "$source_path" ]]; then
            /bin/cp -r "$source_path" "$target_path"
            echo "  ✓ $path (directory copied)"
        else
            /bin/cp "$source_path" "$target_path"
            echo "  ✓ $path"
        fi
    done <<< "$copy_paths"
}


# Helper function: Calculate deterministic port from branch name
# Port range: 3001-3200 (main repo uses 3000)
_wt_get_port() {
    local branch_name="$1"

    # Sanitize branch name (replace / with -)
    local sanitized="${branch_name//\//-}"

    # Calculate hash: sum of ASCII values of each character
    local sum=0
    for (( i=0; i<${#sanitized}; i++ )); do
        char="${sanitized:$i:1}"
        # Get ASCII value of character
        printf -v ascii '%d' "'$char"
        sum=$((sum + ascii))
    done

    # Map to port range 3001-3200 (200 ports)
    local port=$((sum % 200 + 3001))

    echo "$port"
}


# Main function: Create worktree and switch to tmux session
wt() {
    local create_branch=false
    local branch_name=""

    # Check for help flag
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'EOF'
wt - Git Worktree + Tmux Manager

USAGE:
    wt [-b] <branch-name>     Switch to or create worktree with tmux session
    wt -h, --help             Show this help message

OPTIONS:
    -b                        Create new branch from 'main' (like git checkout -b)

EXAMPLES:
    wt main                   Switch to main repository session
    wt feature/new-ui         Switch to existing 'feature/new-ui' branch worktree
    wt -b feature/new-api     Create new branch and worktree for 'feature/new-api'

RELATED COMMANDS:
    wt-rebase                 Fetch latest main and rebase current branch
    wt-rm <branch>            Remove worktree and tmux session
    wt-clean                  Remove all worktrees except main
    wt-list                   List all worktrees
    wt-server start           Start Rails server on calculated port
    wt-server port            Show port for current worktree
    wt-server link            Show clickable URL for current worktree
    wt-server list            List all worktrees with ports and server status
    wt-server --help          Show help for server commands

HOW IT WORKS:
    - Creates worktrees alongside main repo: /parent/project -> /parent/project-branch
    - Branch names with slashes become directory names (feature/foo -> feature-foo)
    - Tmux sessions named: <project-name>-<branch-name>
    - Assigns deterministic ports (3001-3200) based on branch name hash
    - Main repo uses port 3000, worktrees use calculated ports

CONFIGURATION:
    Create .wt-config.json in repo root to configure file copying:
    {
      "copy": [".env.development", "config/credentials", ".nvim.lua"]
    }
    Files listed in 'copy' will be copied from main repo to new worktrees.
    Useful for gitignored files needed by the app (env files, keys, local vim config).
EOF
        return 0
    fi

    # Parse arguments
    if [[ "$1" == "-b" ]]; then
        create_branch=true
        branch_name="$2"
    else
        branch_name="$1"
    fi

    if [[ -z "$branch_name" ]]; then
        echo "Usage: wt [-b] <branch-name>"
        echo "Try 'wt --help' for more information."
        return 1
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get the main worktree path (where .git directory is)
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Get project name (directory name of main repo)
    local project_name=$(basename "$main_worktree")

    # Get parent directory where worktrees live
    local parent_dir=$(dirname "$main_worktree")

    # Sanitize branch name for filesystem/tmux (replace / with -)
    local sanitized_branch="${branch_name//\//-}"

    # Worktree directory path
    local worktree_dir="${parent_dir}/${project_name}-${sanitized_branch}"

    # Tmux session name
    local session_name="${project_name}-${sanitized_branch}"

    # Special handling for main branch - switch to main repo instead of creating worktree
    if [[ "$branch_name" == "main" ]]; then
        if [[ "$create_branch" == true ]]; then
            echo "Error: Cannot create 'main' branch - it already exists"
            return 1
        fi

        # Main repo session
        local session_name="${project_name}-main"
        local port=3000

        # Handle tmux session for main
        if [[ -n "$TMUX" ]]; then
            # We're inside tmux
            if command tmux has-session -t "$session_name" 2>/dev/null; then
                echo "Switching to main repository tmux session: $session_name"
            else
                echo "Creating and switching to main repository tmux session: $session_name"
                command tmux new-session -d -s "$session_name" -c "$main_worktree"
            fi
            # Set port environment variable for the session
            command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
            command tmux switch-client -t "$session_name"
        else
            # We're outside tmux
            if command tmux has-session -t "$session_name" 2>/dev/null; then
                echo "Attaching to main repository tmux session: $session_name"
                # Set port environment variable for the session
                command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
                command tmux attach-session -t "$session_name"
            else
                echo "Creating and attaching to main repository tmux session: $session_name"
                command tmux new-session -d -s "$session_name" -c "$main_worktree"
                # Set port environment variable for the session
                command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
                command tmux attach-session -t "$session_name"
            fi
        fi
        return 0
    fi

    # Calculate port for this worktree
    local port=$(_wt_get_port "$branch_name")

    # Check if branch exists
    if ! git rev-parse --verify "$branch_name" &>/dev/null; then
        if [[ "$create_branch" == true ]]; then
            echo "Creating new branch '$branch_name' from 'main'..."
            if ! git rev-parse --verify main &>/dev/null; then
                echo "Error: 'main' branch not found"
                return 1
            fi
            git branch "$branch_name" main
        else
            echo "Error: Branch '$branch_name' does not exist"
            echo "Use 'wt -b $branch_name' to create a new branch"
            return 1
        fi
    else
        if [[ "$create_branch" == true ]]; then
            echo "Error: Branch '$branch_name' already exists"
            echo "Use 'wt $branch_name' to switch to it"
            return 1
        fi
    fi

    # Create worktree if it doesn't exist
    if [[ ! -d "$worktree_dir" ]]; then
        echo "Creating worktree at: $worktree_dir"
        git worktree add "$worktree_dir" "$branch_name"
        if [[ $? -ne 0 ]]; then
            echo "Error: Failed to create worktree"
            return 1
        fi

        # Copy files from .wt-config.json (run in subshell to isolate environment)
        ( _wt_copy_files "$main_worktree" "$worktree_dir" )
    else
        echo "Worktree already exists at: $worktree_dir"
    fi

    # Handle tmux session
    if [[ -n "$TMUX" ]]; then
        # We're inside tmux
        if command tmux has-session -t "$session_name" 2>/dev/null; then
            echo "Switching to existing tmux session: $session_name"
        else
            echo "Creating and switching to tmux session: $session_name"
            command tmux new-session -d -s "$session_name" -c "$worktree_dir"
        fi
        # Set port environment variable for the session
        command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
        command tmux switch-client -t "$session_name"
    else
        # We're outside tmux
        if command tmux has-session -t "$session_name" 2>/dev/null; then
            echo "Attaching to existing tmux session: $session_name"
            command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
            command tmux attach-session -t "$session_name"
        else
            echo "Creating and attaching to tmux session: $session_name"
            command tmux new-session -d -s "$session_name" -c "$worktree_dir"
            command tmux setenv -t "$session_name" WORKTREE_PORT "$port"
            command tmux attach-session -t "$session_name"
        fi
    fi
}


# Remove a specific worktree and its tmux session
wt-rm() {
    local force=false
    local branch_name=""

    # Parse arguments
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'EOF'
wt-rm - Remove Worktree and Tmux Session

USAGE:
    wt-rm [-f] <branch-name>  Remove worktree and its tmux session
    wt-rm -h, --help          Show this help message

OPTIONS:
    -f, --force               Force removal even with uncommitted changes

DESCRIPTION:
    Removes a worktree directory and kills its associated tmux session.
    The branch itself is NOT deleted from git.
    By default, prevents removal if there are uncommitted changes.

EXAMPLES:
    wt-rm feature/old-ui      Remove the feature/old-ui worktree and session
    wt-rm -f feature/old-ui   Force remove even with uncommitted changes

WARNING:
    This will kill the tmux session immediately.
    Using -f will delete uncommitted changes permanently.
EOF
        return 0
    fi

    # Check for force flag
    if [[ "$1" == "-f" || "$1" == "--force" ]]; then
        force=true
        branch_name="$2"
    else
        branch_name="$1"
    fi

    if [[ -z "$branch_name" ]]; then
        echo "Usage: wt-rm [-f] <branch-name>"
        echo "Try 'wt-rm --help' for more information."
        return 1
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get the main worktree path
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Get project name
    local project_name=$(basename "$main_worktree")

    # Get parent directory
    local parent_dir=$(dirname "$main_worktree")

    # Sanitize branch name
    local sanitized_branch="${branch_name//\//-}"

    # Worktree directory path
    local worktree_dir="${parent_dir}/${project_name}-${sanitized_branch}"

    # Tmux session name
    local session_name="${project_name}-${sanitized_branch}"

    # Check for uncommitted changes unless force flag is set
    if [[ "$force" == false ]] && [[ -d "$worktree_dir" ]]; then
        # Change to worktree directory and check for uncommitted changes
        local git_status=$(git -C "$worktree_dir" status --porcelain 2>/dev/null)

        if [[ -n "$git_status" ]]; then
            echo "Warning: Worktree '$branch_name' has uncommitted changes:"
            echo ""
            git -C "$worktree_dir" status --short
            echo ""
            echo "Please commit your changes or use 'wt-rm -f $branch_name' to force removal."
            return 1
        fi
    fi

    # Remove worktree first (before killing tmux session, in case we're in it)
    if [[ -d "$worktree_dir" ]]; then
        echo "Removing worktree: $worktree_dir"

        if [[ "$force" == true ]]; then
            git worktree remove --force "$worktree_dir"
        else
            git worktree remove "$worktree_dir"
        fi

        if [[ $? -eq 0 ]]; then
            echo "Worktree removed successfully"
        else
            echo "Error: Failed to remove worktree. You may need to use -f to force removal"
        fi
    else
        echo "Worktree not found at: $worktree_dir"
    fi

    # Remove tmux session if it exists
    if command tmux has-session -t "$session_name" 2>/dev/null; then
        echo "Killing tmux session: $session_name"
        # If we're in the session being removed, switch to main first
        if [[ -n "$TMUX" ]]; then
            local current_session=$(command tmux display-message -p '#S')
            if [[ "$current_session" == "$session_name" ]]; then
                local main_session="${project_name}-main"
                if command tmux has-session -t "$main_session" 2>/dev/null; then
                    echo "Switching to main session..."
                    command tmux switch-client -t "$main_session"
                fi
            fi
        fi
        command tmux kill-session -t "$session_name"
    fi
}


# Remove all worktrees except the main one
wt-clean() {
    local force=false

    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'EOF'
wt-clean - Remove All Worktrees Except Main

USAGE:
    wt-clean [-f]             Remove all worktrees except main
    wt-clean -h, --help       Show this help message

OPTIONS:
    -f, --force               Force removal even with uncommitted changes

DESCRIPTION:
    Removes ALL worktree directories and their tmux sessions, keeping only
    the main repository. You will be prompted for confirmation before deletion.
    By default, prevents removal if any worktree has uncommitted changes.

    IMPORTANT: This command must be run from the main session.
    If you're in a worktree session, run 'wt main' first.

EXAMPLES:
    wt main                   Switch to main session first
    wt-clean                  Clean up all worktrees (with confirmation)
    wt-clean -f               Force clean even with uncommitted changes

WARNING:
    This will kill all worktree tmux sessions and delete all worktree directories.
    The branches themselves are NOT deleted from git.
    Using -f will delete uncommitted changes permanently.
EOF
        return 0
    fi

    # Check for force flag
    if [[ "$1" == "-f" || "$1" == "--force" ]]; then
        force=true
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get the main worktree path
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Get project name
    local project_name=$(basename "$main_worktree")

    # Check if we're in tmux and NOT in the main session
    if [[ -n "$TMUX" ]]; then
        local current_session=$(command tmux display-message -p '#S')
        local main_session="${project_name}-main"

        if [[ "$current_session" != "$main_session" ]]; then
            echo "Error: wt-clean must be run from the main session"
            echo "Please run 'wt main' first, then run 'wt-clean'"
            return 1
        fi
    fi

    echo "This will remove all worktrees for project: $project_name"
    echo "Main worktree: $main_worktree"
    echo ""

    # List worktrees (excluding the main one)
    local worktree_list=$(git worktree list --porcelain | grep -A2 "^worktree" | grep -v "^$" | paste -d" " - - - | grep -v "branch refs/heads/main$" | grep -v "$main_worktree")

    if [[ -z "$worktree_list" ]]; then
        echo "No worktrees to remove (only main exists)"
        return 0
    fi

    echo "Worktrees to be removed:"
    git worktree list | grep -v "^$main_worktree "
    echo ""

    # Check for uncommitted changes in worktrees unless force flag is set
    if [[ "$force" == false ]]; then
        local -a worktrees_with_changes=()

        # Check each worktree for uncommitted changes
        git worktree list --porcelain | grep "^worktree" | awk '{print $2}' | while read -r worktree_path; do
            if [[ "$worktree_path" != "$main_worktree" ]]; then
                local git_status=$(git -C "$worktree_path" status --porcelain 2>/dev/null)
                if [[ -n "$git_status" ]]; then
                    local dir_name=$(basename "$worktree_path")
                    local sanitized_branch="${dir_name#${project_name}-}"
                    local change_count=$(echo "$git_status" | wc -l | tr -d ' ')
                    echo "  - $sanitized_branch: $change_count modified file(s)"
                    worktrees_with_changes+=("$sanitized_branch")
                fi
            fi
        done

        if [[ ${#worktrees_with_changes[@]} -gt 0 ]]; then
            echo ""
            echo "Warning: The above worktree(s) have uncommitted changes."
            echo "Please commit your changes or use 'wt-clean -f' to force removal."
            return 1
        fi
    fi

    read "confirm?Are you sure you want to remove all these worktrees? (y/N) "
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "Cancelled"
        return 0
    fi

    # Collect all worktree paths first (avoid subshell issues)
    local -a worktree_paths=()
    while IFS= read -r line; do
        local worktree_path=$(echo "$line" | awk '{print $1}')
        if [[ "$worktree_path" != "$main_worktree" ]]; then
            worktree_paths+=("$worktree_path")
        fi
    done < <(git worktree list | grep -v "^$main_worktree ")

    # Now remove each worktree
    local removed_count=0
    local failed_count=0

    for worktree_path in "${worktree_paths[@]}"; do
        echo ""
        echo "Removing worktree: $worktree_path"

        # Extract branch name from path to kill tmux session
        local dir_name=$(basename "$worktree_path")
        # Remove project prefix to get sanitized branch name
        local sanitized_branch="${dir_name#${project_name}-}"
        local session_name="${project_name}-${sanitized_branch}"

        # Kill tmux session if exists
        if command tmux has-session -t "$session_name" 2>/dev/null; then
            echo "  Killing tmux session: $session_name"
            command tmux kill-session -t "$session_name"
        fi

        # Remove worktree (with force flag if specified)
        if [[ "$force" == true ]]; then
            git worktree remove --force "$worktree_path" 2>&1
        else
            git worktree remove "$worktree_path" 2>&1
        fi

        if [[ $? -eq 0 ]]; then
            echo "  ✓ Successfully removed"
            ((removed_count++))
        else
            echo "  ✗ Failed to remove"
            ((failed_count++))
        fi
    done

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "Cleanup complete!"
    echo "  Removed: $removed_count"
    if [[ $failed_count -gt 0 ]]; then
        echo "  Failed: $failed_count"
    fi
}


# Rebase current worktree branch on latest main
wt-rebase() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'EOF'
wt-rebase - Rebase Current Branch on Latest Main

USAGE:
    wt-rebase                 Fetch latest main and rebase current branch
    wt-rebase -h, --help      Show this help message

DESCRIPTION:
    Fetches the latest main branch from origin and rebases the current
    worktree's branch on top of it. Equivalent to the rebase-with-main
    function but works correctly in worktree context.

WHAT IT DOES:
    1. git fetch origin main:main   (updates local main without checkout)
    2. git rebase main              (rebases current branch on main)

EXAMPLES:
    wt-rebase                 Update main and rebase current branch
EOF
        return 0
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    local current_branch=$(git rev-parse --abbrev-ref HEAD)

    if [[ "$current_branch" == "main" ]]; then
        echo "Already on main branch. Just pulling..."
        git pull
        return 0
    fi

    echo "Fetching latest main..."
    git fetch origin main:main

    echo "Rebasing $current_branch on main..."
    git rebase main
}


# List all worktrees
wt-list() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'EOF'
wt-list - List All Worktrees

USAGE:
    wt-list                   List all worktrees
    wt-list -h, --help        Show this help message

DESCRIPTION:
    Shows all git worktrees for the current repository.
    This is a wrapper around 'git worktree list'.

EXAMPLES:
    wt-list                   Display all worktrees

TIP:
    Use 'wt-server list' to see worktrees with their ports and server status.
EOF
        return 0
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    git worktree list
}


# Server management functions
wt-server() {
    local command="$1"

    case "$command" in
        -h|--help)
            cat <<'EOF'
wt-server - Rails Server Manager for Worktrees

USAGE:
    wt-server <command>

COMMANDS:
    start                     Start Rails server on calculated port
    port                      Show the port assigned to current worktree
    link, url                 Show clickable URL for current worktree
    list                      List all worktrees with ports and server status
    -h, --help                Show this help message

EXAMPLES:
    wt-server start           Start Rails server (uses port 3000 for main, calculated for worktrees)
    wt-server port            Display: 3042
    wt-server link            Display: http://localhost:3042
    wt-server list            Show all worktrees with running status

PORT ASSIGNMENT:
    - Main repo always uses port 3000
    - Worktrees use deterministic ports (3001-3200) based on branch name hash
    - Same branch always gets same port across sessions

SERVER STATUS:
    - 🟢 indicates server is currently running on that port
    - → indicates your current worktree in the list
EOF
            return 0
            ;;
        start)
            _wt_server_start
            ;;
        port)
            _wt_server_port
            ;;
        link|url)
            _wt_server_link
            ;;
        list)
            _wt_server_list
            ;;
        *)
            echo "Usage: wt-server {start|port|link|list}"
            echo "Try 'wt-server --help' for more information."
            return 1
            ;;
    esac
}


# Start Rails server with calculated port
_wt_server_start() {
    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get current directory
    local current_dir=$(pwd)

    # Get the main worktree path
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Check if we're in main repo (port 3000) or a worktree
    if [[ "$current_dir" == "$main_worktree"* ]] && [[ "$current_dir" == "$main_worktree" ]]; then
        # We're in main repo
        local port=3000
        echo "Starting Rails server on port $port (main repo)"
    else
        # We're in a worktree, get port from tmux environment or calculate it
        local port="${WORKTREE_PORT}"

        if [[ -z "$port" ]]; then
            # Port not set in environment, calculate it from current branch
            local branch=$(git rev-parse --abbrev-ref HEAD)
            port=$(_wt_get_port "$branch")
        fi

        echo "Starting Rails server on port $port"
    fi

    # Start Rails server
    rails s -p "$port"
}


# Show port for current worktree
_wt_server_port() {
    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get current directory
    local current_dir=$(pwd)

    # Get the main worktree path
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Check if we're in main repo or a worktree
    if [[ "$current_dir" == "$main_worktree"* ]] && [[ "$current_dir" == "$main_worktree" ]]; then
        echo "3000 (main repo)"
    else
        # Get port from tmux environment or calculate it
        local port="${WORKTREE_PORT}"

        if [[ -z "$port" ]]; then
            # Port not set in environment, calculate it from current branch
            local branch=$(git rev-parse --abbrev-ref HEAD)
            port=$(_wt_get_port "$branch")
        fi

        echo "$port"
    fi
}


# Show clickable link for current worktree
_wt_server_link() {
    local port=$(_wt_server_port)
    # Remove the "(main repo)" suffix if present
    port="${port%% *}"
    echo "http://localhost:$port"
}


# List all worktrees with ports and server status
_wt_server_list() {
    # Check if we're in a git repo
    if ! git rev-parse --git-dir &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get the main worktree path
    local main_worktree=$(git rev-parse --path-format=absolute --git-common-dir)
    main_worktree="${main_worktree%/.git}"

    # Get current directory to highlight current worktree
    local current_dir=$(pwd)

    # Arrays to store different categories
    local current_info=""
    local main_info=""
    local -a other_infos=()

    # Collect all worktrees (using process substitution to avoid subshell)
    while IFS= read -r line; do
        # Extract path and branch from the line
        local worktree_path=$(echo "$line" | awk '{print $1}')
        local branch=$(echo "$line" | grep -oE '\[.*\]' | tr -d '[]')

        # Skip if no branch
        if [[ -z "$branch" ]]; then
            continue
        fi

        # Calculate port
        local port
        if [[ "$branch" == "main" ]]; then
            port=3000
        else
            port=$(_wt_get_port "$branch")
        fi

        # Check if server is running
        local running_status=" "
        if lsof -i ":$port" -sTCP:LISTEN >/dev/null 2>&1; then
            running_status="🟢"
        fi

        # Format the line
        local formatted_line=$(printf "%s %-30s http://localhost:%d" "$running_status" "$branch" "$port")

        # Categorize
        if [[ "$current_dir" == "$worktree_path"* ]]; then
            current_info="$formatted_line"
        elif [[ "$branch" == "main" ]]; then
            main_info="$formatted_line"
        else
            other_infos+=("$formatted_line")
        fi
    done < <(git worktree list)

    # Now print in sections
    echo ""

    # Current worktree section
    if [[ -n "$current_info" ]]; then
        echo "━━━ CURRENT WORKTREE ━━━"
        echo "$current_info"
        echo ""
    fi

    # Main repository section
    if [[ -n "$main_info" ]] && [[ "$main_info" != "$current_info" ]]; then
        echo "━━━ MAIN REPOSITORY ━━━"
        echo "$main_info"
        echo ""
    fi

    # Other worktrees section
    if [[ ${#other_infos[@]} -gt 0 ]]; then
        echo "━━━ OTHER WORKTREES ━━━"
        printf '%s\n' "${other_infos[@]}"
        echo ""
    fi

    echo "Legend: 🟢 = server running"
}
