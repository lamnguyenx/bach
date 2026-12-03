#!/bin/bash
# ==============================================================
#                           GIT
# ==============================================================
# -----------------------------------
#         core utilities
# -----------------------------------

function validate_git_repo() {
    # Validate that current directory is a git repository
    # Returns: 0 if valid git repo, 1 if not
    # Sets: GIT_ROOT variable to repository root path
    local git_root
    git_root=$(git rev-parse --show-toplevel 2>/dev/null)

    if [ $? -ne 0 ]; then
        log_error "Not in a git repository"
        return 1
    fi

    GIT_ROOT="$git_root"
    return 0
}

function change_directory() {
    # Safely change to a directory with confirmation logging
    # Args: $1 - target directory path
    #       $2 - optional description for logging
    local target_dir="$1"
    local description="${2:-directory}"

    if cd "$target_dir" 2>/dev/null; then
        log_ok "✅ Changed to $description: $target_dir"
        return 0
    else
        log_error "❌ Failed to change to $description: $target_dir"
        return 1
    fi
}

function process_submodules_recursive() {
    # Process all submodules recursively with a given function
    # Args: $1 - function name to call for each repo
    #       $2 - message to pass to the function
    local process_func="$1"
    local message="$2"

    # Store the original directory
    local original_dir=$(pwd)

    # Check if there are submodules
    if [ -f .gitmodules ]; then
        log_info "🔍 Found submodules, processing recursively..."

        # Get all submodule paths
        git submodule foreach --recursive --quiet 'echo $PWD' | while read -r submodule_path; do
            "$process_func" "$submodule_path" "$message"
        done

        # Return to original directory
        cd "$original_dir"
    else
        log_info "ℹ️  No submodules found"
    fi

    # Return to original directory
    cd "$original_dir"
}

function validate_params() {
    # Validate function parameters
    # Args: $1 - expected number of parameters
    #       $2 - function name for error messages
    #       remaining args - parameter descriptions
    local expected_count="$1"
    local func_name="$2"
    shift 2

    if [ $# -ne "$expected_count" ]; then
        echo "$func_name - ${*:1}"
        echo ""
        echo "USAGE:"
        echo "  $func_name ${*:2}"
        echo ""
        if [ $# -gt 0 ]; then
            echo "PARAMETERS:"
            local i=1
            for param_desc in "$@"; do
                echo "  \$$i    $param_desc"
                ((i++))
            done
        fi
        return 1
    fi
    return 0
}

function just_commit_push() {
    # Common logic for just_commit and just_push functions
    # Args: $1 - commit message
    #       $2 - whether to push (true/false)
    local message="$1"
    local should_push="$2"

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    git add .
    git commit -m "/// $message"

    if [ "$should_push" = "true" ]; then
        git push
    fi

    log_ok "🦝: $message"
}

function just_amend() {
    load_bach_config git
    local target="${1:-.}"
	git reset .
    git add "$target"
    git commit --amend --no-edit
}

function git_remember_passwords() {
    load_bach_config git
    git config --global credential.helper store
}

function git_remember_credentials() {
    load_bach_config git
    git config --global credential.helper store
}

function git_trust_current_dir() {
    load_bach_config git
    git config --global --add safe.directory
}

# Git submodule navigation system
# Provides interactive and programmatic navigation through git repository submodules
# Supports quick jumping by number, keyword searching, and interactive browsing

# Global arrays to store submodule information
declare -a GL_PATHS
declare -a GL_RELATIVE_PATHS
declare -a GL_LEVELS

function gl() {
    load_bach_config git
    # Main entry point for git submodule navigation
    #
    # USAGE:
    #   gl                    - Interactive mode: show all submodules with numbered list
    #   gl <number>          - Quick jump: navigate directly to submodule by index number
    #   gl <keyword>         - Search mode: find and jump to first matching submodule
    #   gl -h|--help         - Show this help message
    #
    # EXAMPLES:
    #   gl                   # Show interactive list of all submodules
    #   gl 3                 # Jump directly to submodule #3
    #   gl engine            # Search for submodule containing "engine" in path
    #   gl --help            # Display usage information
    #
    # FEATURES:
    #   - Hierarchical display organized by submodule nesting levels
    #   - Quick numeric navigation for efficiency
    #   - Fuzzy keyword searching within submodule paths
    #   - Recursive submodule discovery and traversal
    #   - Error handling for invalid repositories and selections

    # Handle help requests
    if [[ $# -eq 1 && ("$1" == "-h" || "$1" == "--help") ]]; then
        echo "gl - Git Submodule Navigation System"
        echo ""
        echo "USAGE:"
        echo "  gl                    Interactive mode: show all submodules with numbered list"
        echo "  gl <number>          Quick jump: navigate directly to submodule by index number"
        echo "  gl <keyword>         Search mode: find and jump to first matching submodule"
        echo "  gl -h|--help         Show this help message"
        echo ""
        echo "EXAMPLES:"
        echo "  gl                   # Show interactive list of all submodules"
        echo "  gl 3                 # Jump directly to submodule #3"
        echo "  gl engine            # Search for submodule containing 'engine' in path"
        echo ""
        echo "FEATURES:"
        echo "  • Hierarchical display organized by submodule nesting levels"
        echo "  • Quick numeric navigation for efficiency"
        echo "  • Fuzzy keyword searching within submodule paths"
        echo "  • Recursive submodule discovery and traversal"
        echo "  • Error handling for invalid repositories and selections"
        return 0
    fi

    # Validate argument count
    if [[ $# -gt 1 ]]; then
        log_error "Too many arguments. Expected 0 or 1 argument."
        log_error "Use 'gl --help' for usage information."
        return 1
    fi

    # Quick jump by number if argument provided and is numeric
    if [[ $# -eq 1 && "$1" =~ ^[0-9]+$ ]]; then
        gl_quick_jump "$1"
        return $?
    fi

    # Search by keyword if argument provided and is not numeric
    if [[ $# -eq 1 && ! "$1" =~ ^[0-9]+$ ]]; then
        gl_search "$1"
        return $?
    fi

    # Interactive mode - show all submodules
    gl_interactive
}

function gl_quick_jump() {
    load_bach_config git
    # Navigate directly to a submodule by its index number
    #
    # USAGE:
    #   gl_quick_jump <number>
    #
    # PARAMETERS:
    #   number    - Zero-based index of the submodule to navigate to
    #
    # EXAMPLES:
    #   gl_quick_jump 0      # Jump to root directory (index 0)
    #   gl_quick_jump 5      # Jump to submodule at index 5
    #
    # BEHAVIOR:
    #   - Validates the provided index against available submodules
    #   - Changes current directory to the target submodule path
    #   - Displays confirmation message with the new location
    #   - Returns error code 1 if index is invalid or out of range

    if ! validate_params 1 "gl_quick_jump" "Zero-based index of the submodule to navigate to"; then
        return 1
    fi

    local target_num="$1"

    # Validate numeric input
    if [[ ! "$target_num" =~ ^[0-9]+$ ]]; then
        log_error "Invalid argument '$target_num'. Expected a numeric index."
        log_error "Use 'gl_quick_jump' without arguments for usage information."
        return 1
    fi

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    # Get all paths using global arrays
    gl_collect_all_submodules "$GIT_ROOT" >/dev/null

    # Validate target number range
    if [ "$target_num" -ge ${#GL_PATHS[@]} ]; then
        log_error "Invalid index $target_num. Available range: 0-$((${#GL_PATHS[@]} - 1))"
        log_error "Use 'gl' to see all available submodules."
        return 1
    fi

    # Jump to target
    change_directory "${GL_PATHS[$target_num]}" "submodule" || return 1
    log_info "📍 Path: ${GL_RELATIVE_PATHS[$target_num]}"
}

function gl_search() {
    load_bach_config git
    # Search for and navigate to the first submodule matching a keyword
    #
    # USAGE:
    #   gl_search <keyword>
    #
    # PARAMETERS:
    #   keyword   - Search term to match against submodule relative paths
    #
    # EXAMPLES:
    #   gl_search engine     # Find submodule with "engine" in its path
    #   gl_search ui/core    # Find submodule with "ui/core" in its path
    #   gl_search test       # Find first submodule containing "test"
    #
    # BEHAVIOR:
    #   - Performs case-sensitive substring matching on relative paths
    #   - Navigates to the first matching submodule found
    #   - Displays both the full path and matched relative path
    #   - Returns error code 1 if no matches are found

    if ! validate_params 1 "gl_search" "Search term to match against submodule relative paths"; then
        return 1
    fi

    local keyword="$1"

    # Validate keyword is not empty
    if [[ -z "$keyword" ]]; then
        log_error "Search keyword cannot be empty."
        log_error "Use 'gl_search' without arguments for usage information."
        return 1
    fi

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    # Get all paths using global arrays
    gl_collect_all_submodules "$GIT_ROOT" >/dev/null

    # Search for first match
    for i in "${!GL_RELATIVE_PATHS[@]}"; do
        if [[ "${GL_RELATIVE_PATHS[$i]}" == *"$keyword"* ]]; then
            change_directory "${GL_PATHS[$i]}" "submodule" || return 1
            log_info "🔍 Matched: ${GL_RELATIVE_PATHS[$i]}"
            log_info "📍 Index: $i"
            return 0
        fi
    done

    log_error "❌ No submodule found matching keyword: '$keyword'"
    log_info "💡 Use 'gl' to see all available submodules."
    return 1
}

function gl_interactive() {
    load_bach_config git
    # Display interactive list of all submodules for user selection
    #
    # USAGE:
    #   gl_interactive
    #
    # BEHAVIOR:
    #   - Discovers and displays all submodules in hierarchical format
    #   - Organizes display by nesting levels for clarity
    #   - Prompts user for numeric selection or keyword search
    #   - Supports both direct index navigation and keyword searching
    #   - Handles empty repositories gracefully
    #
    # INTERACTIVE COMMANDS:
    #   <number>     - Navigate to submodule by index number
    #   <keyword>    - Search for submodule containing keyword
    #   Ctrl+C       - Cancel and exit
    #
    # DISPLAY FORMAT:
    #   LEVEL - 0
    #   (0) repository-name (root)
    #
    #   LEVEL - 1
    #   (1) submodule/path
    #   (2) another/submodule

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    # Collect and display all submodules
    log_info "🔍 Scanning for git submodules..."
    gl_collect_all_submodules "$GIT_ROOT"

    # If no submodules found
    if [ ${#GL_PATHS[@]} -eq 1 ]; then
        echo ""
        log_info "ℹ️  No submodules found in this repository."
        log_info "💡 This repository contains only the root directory."
        return 0
    fi

    # Prompt for selection
    echo ""
    echo "📋 Navigation Options:"
    echo "  • Enter a number (0-$((${#GL_PATHS[@]} - 1))) to jump directly"
    echo "  • Enter a keyword to search submodule paths"
    echo "  • Press Ctrl+C to cancel"
    echo ""
    echo -n "Your choice: "

    local selection
    read -r selection

    # Handle empty input
    if [[ -z "$selection" ]]; then
        log_error "❌ No selection made. Operation cancelled."
        return 1
    fi

    # Handle numeric selection
    if [[ "$selection" =~ ^[0-9]+$ ]]; then
        if [ "$selection" -lt ${#GL_PATHS[@]} ]; then
            change_directory "${GL_PATHS[$selection]}" "submodule" || return 1
            log_info "📍 Path: ${GL_RELATIVE_PATHS[$selection]}"
        else
            log_error "❌ Invalid selection: $selection (valid range: 0-$((${#GL_PATHS[@]} - 1)))"
            return 1
        fi
    else
        # Handle keyword search
        log_info "🔍 Searching for keyword: '$selection'"
        gl_search "$selection"
    fi
}

function gl_collect_all_submodules() {
    # Recursively discover and collect all git submodules in the repository
    #
    # USAGE:
    #   gl_collect_all_submodules <git_root>
    #
    # PARAMETERS:
    #   git_root  - Root directory of the git repository to scan
    #
    # BEHAVIOR:
    #   - Initializes global arrays (GL_PATHS, GL_RELATIVE_PATHS, GL_LEVELS)
    #   - Recursively traverses all submodules and nested submodules
    #   - Organizes results by nesting level for hierarchical display
    #   - Populates global arrays with discovered submodule information
    #   - Displays formatted output organized by levels
    #
    # GLOBAL ARRAYS POPULATED:
    #   GL_PATHS[]          - Full filesystem paths to each submodule
    #   GL_RELATIVE_PATHS[] - Relative paths from repository root
    #   GL_LEVELS[]         - Nesting level of each submodule (0=root)

    if ! validate_params 1 "gl_collect_all_submodules" "Root directory of the git repository to scan"; then
        return 1
    fi

    local git_root="$1"

    # Validate git_root exists and is a directory
    if [[ ! -d "$git_root" ]]; then
        echo "Error: Git root directory '$git_root' does not exist." >&2
        return 1
    fi

    # Initialize global arrays
    GL_PATHS=()
    GL_RELATIVE_PATHS=()
    GL_LEVELS=()

    # Add root directory
    GL_PATHS[0]="$git_root"
    GL_RELATIVE_PATHS[0]="(root)"
    GL_LEVELS[0]=0

    echo "---------------------------------------------------------------"
    echo "                                LEVEL - 0"
    echo "---------------------------------------------------------------"
    echo "(0) $(basename "$git_root") (root)"

    # Start recursive collection from root
    gl_find_submodules_recursive "$git_root" 1

    # Display organized by levels
    gl_display_by_levels
}

function gl_find_submodules_recursive() {
    # Recursively find submodules in a given directory and its subdirectories
    #
    # USAGE:
    #   gl_find_submodules_recursive <current_dir> <level>
    #
    # PARAMETERS:
    #   current_dir  - Directory to scan for submodules
    #   level        - Current nesting level (used for organization)
    #
    # BEHAVIOR:
    #   - Scans current directory for git submodules using 'git submodule status'
    #   - Recursively processes each discovered submodule
    #   - Populates global arrays with submodule information
    #   - Prevents duplicate entries in the global arrays
    #   - Handles nested submodules by incrementing the level counter

    if ! validate_params 2 "gl_find_submodules_recursive" "Directory to scan for submodules" "Current nesting level"; then
        return 1
    fi

    local current_dir="$1"
    local level="$2"
    local git_root="${GL_PATHS[0]}"

    # Validate parameters
    if [[ ! -d "$current_dir" ]]; then
        echo "Error: Directory '$current_dir' does not exist." >&2
        return 1
    fi

    if [[ ! "$level" =~ ^[0-9]+$ ]]; then
        echo "Error: Level '$level' must be a numeric value." >&2
        return 1
    fi

    # Check if current directory has .git (is a git repo)
    if [ ! -d "$current_dir/.git" ] && [ ! -f "$current_dir/.git" ]; then
        return
    fi

    # Get submodules in current directory
    while IFS= read -r line; do
        if [ -z "$line" ]; then
            continue
        fi

        # Extract the path from the output
        local submodule_path
        submodule_path=$(echo "$line" | awk '{print $2}')

        if [ -n "$submodule_path" ]; then
            local full_path="$current_dir/$submodule_path"

            # Check if we already have this path
            local already_exists=false
            for existing_path in "${GL_PATHS[@]}"; do
                if [ "$existing_path" = "$full_path" ]; then
                    already_exists=true
                    break
                fi
            done

            if [ "$already_exists" = false ]; then
                # Add to arrays
                local index=${#GL_PATHS[@]}
                GL_PATHS[$index]="$full_path"
                GL_LEVELS[$index]=$level

                # Calculate relative path from git root
                local rel_path="${full_path#$git_root/}"
                GL_RELATIVE_PATHS[$index]="$rel_path"

                # Recursively check this submodule for its own submodules
                if [ -d "$full_path" ]; then
                    gl_find_submodules_recursive "$full_path" $((level + 1))
                fi
            fi
        fi
    done < <(cd "$current_dir" 2>/dev/null && git submodule status 2>/dev/null)
}

function gl_display_by_levels() {
    # Display collected submodules organized by their nesting levels
    #
    # USAGE:
    #   gl_display_by_levels
    #
    # BEHAVIOR:
    #   - Reads from global arrays populated by gl_collect_all_submodules
    #   - Sorts submodules by their nesting level for organized display
    #   - Groups submodules under level headers (LEVEL - 0, LEVEL - 1, etc.)
    #   - Displays each submodule with its index number and relative path
    #   - Skips the root directory (index 0) as it's already displayed
    #
    # DISPLAY FORMAT:
    #   ---------------------------------------------------------------
    #                                LEVEL - 1
    #   ---------------------------------------------------------------
    #   (1) path/to/submodule
    #   (2) another/submodule/path

    local current_level=-1

    # Sort indices by level, then by path
    local -a sorted_indices
    for i in "${!GL_PATHS[@]}"; do
        if [ $i -eq 0 ]; then continue; fi # Skip root
        sorted_indices+=($i)
    done

    # Simple bubble sort by level
    for ((i = 0; i < ${#sorted_indices[@]}; i++)); do
        for ((j = i + 1; j < ${#sorted_indices[@]}; j++)); do
            local idx1=${sorted_indices[i]}
            local idx2=${sorted_indices[j]}
            if [ ${GL_LEVELS[idx1]} -gt ${GL_LEVELS[idx2]} ]; then
                # Swap
                local temp=${sorted_indices[i]}
                sorted_indices[i]=${sorted_indices[j]}
                sorted_indices[j]=$temp
            fi
        done
    done

    # Display sorted by levels
    for idx in "${sorted_indices[@]}"; do
        local level=${GL_LEVELS[idx]}

        # Print level header when level changes
        if [ $level -ne $current_level ]; then
            echo "---------------------------------------------------------------"
            echo "                                LEVEL - $level"
            echo "---------------------------------------------------------------"
            current_level=$level
        fi

        echo "($idx) ${GL_RELATIVE_PATHS[idx]}"
    done
}

function just_commit() {
    load_bach_config git
    local message="${@:-"just committed"}"
    just_commit_push "$message" "false"
}

function just_push() {
    load_bach_config git
    local message="${@:-"just pushed"}"
    just_commit_push "$message" "true"
}

function just_commit_all() {
    load_bach_config git
    message="${@:-"just committed"}"

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    # Function to commit in a single repository
    commit_repo() {
        local repo_path="$1"
        local commit_message="$2"

        cd "$repo_path" || return 1

        # Always do git add . first to catch untracked files
        git add .

        # Now check if there are any changes (staged or unstaged)
        if git diff --quiet && git diff --staged --quiet; then
            true # No changes to commit
        else
            log_info "📁 Processing: $repo_path"
            git commit -m "/// $commit_message" && log_ok "   🦝: $commit_message"
            echo ""
        fi
    }

    # Store the original directory
    local original_dir=$(pwd)

    # Commit in main repository first
    commit_repo "$original_dir" "$message"

    # Process all submodules
    process_submodules_recursive "commit_repo" "$message"

    # Check if submodule commits created changes in main repo
    if ! git diff --quiet; then
        log_info "📦 Committing submodule updates in main repository..."
        git add . && git commit -m "/// Updated submodules: $message" && log_ok "🦝: Updated submodules: $message"
    fi
}

function just_push_all() {
    load_bach_config git
    local message="${@:-"just pushed"}"

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    # Function to commit and push in a single repository
    push_repo() {
        local repo_path="$1"
        local push_message="$2"
        local repo_name=$(basename "$repo_path")

        cd "$repo_path" || return 1

        # Always do git add . first to catch untracked files
        git add .

        # Check if there are any changes to commit
        if git diff --quiet && git diff --staged --quiet; then
            # No changes to commit, check if there are unpushed commits
            local unpushed=$(git log --oneline @{u}.. 2>/dev/null | wc -l)
            if [ "$unpushed" -gt 0 ]; then
                log_info "📁 Processing: $repo_name"
                log_info "   📤 Pushing $unpushed unpushed commit(s)..."
                git push && log_ok "   🦝 Pushed: $repo_name"
                echo ""
            fi
        else
            # Commit and push changes
            log_info "📁 Processing: $repo_name"
            git commit -m "/// $push_message" && git push && log_ok "   🦝: $push_message"
            echo ""
        fi
    }

    # Store the original directory
    local original_dir=$(pwd)

    # Process main repository first
    push_repo "$original_dir" "$message"

    # Process all submodules
    process_submodules_recursive "push_repo" "$message"

    # Check if submodule commits created changes in main repo
    if ! git diff --quiet; then
        log_info "📦 Committing and pushing submodule updates in main repository..."
        git add . && git commit -m "/// Updated submodules: $message" && git push && log_ok "🦝: Updated submodules: $message"
    else
        # Check for unpushed commits in main repo
        local unpushed=$(git log --oneline @{u}.. 2>/dev/null | wc -l)
        if [ "$unpushed" -gt 0 ]; then
            log_info "📤 Pushing unpushed commits in main repository..."
            git push && log_ok "🦝 Main repo pushed"
        fi
    fi
}

# -----------------------------------
#          opencode commit
# -----------------------------------

function jco_configured_models() {
    # Print the configured models, one per line.
    #
    # BACH_JCO_MODEL may be a plain string with one model per line or a bash
    # array. Blank lines and surrounding whitespace are ignored.
    local entry line

    # Guard instead of "${BACH_JCO_MODEL[@]:-}" for bash 3.2 + set -u.
    if [ -z "${BACH_JCO_MODEL+set}" ]; then
        return 0
    fi

    for entry in "${BACH_JCO_MODEL[@]}"; do
        while IFS= read -r line; do
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            if [ -n "$line" ]; then
                printf '%s\n' "$line"
            fi
        done <<<"$entry"
    done
}

function jco_has_model_arg() {
    # Return success when -m/--model appears before the first non-option
    # argument (the same place jco stops parsing options).
    while [ $# -gt 0 ]; do
        case "$1" in
        -m | --model) return 0 ;;
        --) return 1 ;;
        -*) shift ;;
        *) return 1 ;;
        esac
    done
    return 1
}

function jco_select_model() {
    # Set JCO_MODEL_CHOICE from BACH_JCO_MODEL:
    #   no models  -> empty (let opencode pick its default)
    #   one model  -> that model
    #   many models-> ask, or use the first when stdin is not a terminal
    local -a models=()
    local line
    while IFS= read -r line; do
        models+=("$line")
    done < <(jco_configured_models)

    JCO_MODEL_CHOICE=""

    if [ "${#models[@]}" -eq 0 ]; then
        return 0
    fi

    if [ "${#models[@]}" -eq 1 ]; then
        JCO_MODEL_CHOICE="${models[0]}"
        return 0
    fi

    if [ -t 0 ]; then
        local choice PS3="Select model> "
        select choice in "${models[@]}"; do
            if [ -n "$choice" ]; then
                JCO_MODEL_CHOICE="$choice"
                return 0
            fi
            log_warning "⚠️  Invalid selection"
        done
        log_error "❌ No model selected"
        return 1
    fi

    JCO_MODEL_CHOICE="${models[0]}"
    log_warning "⚠️  Multiple models configured; using '${models[0]}' (non-interactive). Use -m to pick another."
    return 0
}

function jco() {
    load_bach_config git
    # Commit the current repository using opencode.
    #
    # USAGE:
    #   jco                        - Commit with the configured defaults
    #   jco "<extra instructions>" - Append instructions to the commit prompt
    #   jco -m <provider/model>    - Override the model for this run
    #   jco -h|--help              - Show this help message
    #
    # CONFIGURATION:
    #   ${XDG_CONFIG_HOME:-$HOME/.config}/bach/config.sh       (shared)
    #   ${XDG_CONFIG_HOME:-$HOME/.config}/bach/config-git.sh   (wins)
    #     BACH_JCO_MODEL         - Model(s) in provider/model form, one per line
    #     BACH_JCO_PROMPT_FILE   - Markdown commit prompt to use
    #     BACH_JCO_EXTRA         - Extra instructions appended to the prompt
    local usage='
Usage: jco [options] [extra instructions...]

  Commit the current repository with opencode.

  -m, --model <model>   Model to use (provider/model)
  -h, --help            Show this help message

Configuration is read from ${XDG_CONFIG_HOME:-$HOME/.config}/bach/config.sh
(shared) and config-git.sh (module-specific, wins):
  BACH_JCO_MODEL         Default model; one per line. When several are set,
                         jco asks which one to use (first when non-interactive)
  BACH_JCO_PROMPT_FILE   Markdown commit prompt file
  BACH_JCO_EXTRA         Extra instructions appended to the prompt
'

    local model=""
    local prompt_file="${BACH_JCO_PROMPT_FILE:-}"
    local extra="${BACH_JCO_EXTRA:-$'merge all into 1 commit\ndont need to ask, just commit'}"

    while [[ $# -gt 0 ]]; do
        case "$1" in
        -h | --help)
            printf '%s\n' "$usage"
            return 0
            ;;
        -m | --model)
            if [ -z "${2:-}" ]; then
                log_error "❌ $1 requires a model (provider/model)"
                return 1
            fi
            model="$2"
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -*)
            log_error "❌ Unknown option: $1"
            log_info "💡 Use 'jco --help' for usage information."
            return 1
            ;;
        *)
            break
            ;;
        esac
    done

    if [ $# -gt 0 ]; then
        extra="$extra
$*"
    fi

    # Expand a leading ~/ because it is not expanded inside variable values.
    case "$prompt_file" in
    "~/"*) prompt_file="$HOME/${prompt_file#\~/}" ;;
    esac

    if ! validate_git_repo; then
        return 1
    fi

    if ! command -v opencode >/dev/null 2>&1; then
        log_error "❌ opencode is not installed or not on PATH"
        return 1
    fi

    local prompt
    if [ -n "$prompt_file" ]; then
        if [ ! -f "$prompt_file" ]; then
            log_error "❌ Commit prompt file not found: $prompt_file"
            return 1
        fi
        prompt=$(cat "$prompt_file")
    else
        prompt='Review the current repository changes with git status and git diff, then create the commit(s).
- Group related changes into focused commits.
- Use imperative, sentence-cased commit messages that explain why.
- Never add AI attribution, generated-with lines, or Co-Authored-By trailers.'
    fi

    if [ -n "$extra" ]; then
        prompt="$prompt
---
$extra"
    fi

    # No -m: take the configured model(s), asking when more than one is set.
    if [ -z "$model" ]; then
        if ! jco_select_model; then
            return 1
        fi
        model="$JCO_MODEL_CHOICE"
    fi

    log_info "🤖 Running opencode commit${model:+ with model $model}..."

    if [ -n "$model" ]; then
        opencode run --auto -m "$model" -- "$prompt"
    else
        opencode run --auto -- "$prompt"
    fi
}

function jco_commit_submodules() {
    # Recursively commit submodules deepest-first using jco.
    # Continues after a submodule fails so other submodules can still be
    # committed. Returns non-zero when any submodule in the tree failed.
    # Args: $1 - repository directory
    #       remaining args - passed through to jco
    local repo_dir="$1"
    shift

    local gitmodules="$repo_dir/.gitmodules"
    if [ ! -f "$gitmodules" ]; then
        return 0
    fi

    local subtree_failed=0
    local submodule_path full_path
    while IFS= read -r submodule_path; do
        [ -z "$submodule_path" ] && continue

        full_path="$repo_dir/$submodule_path"

        if [ ! -d "$full_path" ]; then
            log_warning "⚠️  Skipping missing submodule: $submodule_path"
            continue
        fi

        # A populated submodule has a .git file (or directory); an empty
        # directory would otherwise be treated as part of its parent repo.
        if [ ! -e "$full_path/.git" ]; then
            log_warning "⚠️  Skipping uninitialized submodule: $submodule_path"
            continue
        fi

        if ! git -C "$full_path" rev-parse --git-dir >/dev/null 2>&1; then
            log_warning "⚠️  Skipping invalid submodule: $submodule_path"
            continue
        fi

        # Commit nested submodules before their parent. If a nested submodule
        # fails, skip the parent so it cannot record an incomplete state.
        if ! jco_commit_submodules "$full_path" "$@"; then
            log_warning "⚠️  Skipping submodule with failed nested submodule: $submodule_path"
            subtree_failed=1
            continue
        fi

        if [ -z "$(git -C "$full_path" status --porcelain 2>/dev/null)" ]; then
            log_info "ℹ️  No changes in submodule: $submodule_path"
            continue
        fi

        log_info "📁 Committing submodule: $submodule_path"
        if ! (
            cd "$full_path" || exit 1
            jco "$@"
        ); then
            log_error "❌ Failed to commit submodule: $full_path"
            JCO_COMMIT_FAILED+=("$full_path")
            subtree_failed=1
        fi
    done < <(git config --file "$gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null | cut -d' ' -f2-)

    return $subtree_failed
}

function jco_wants_help() {
    # Return success when any argument is -h or --help
    local arg
    for arg in "$@"; do
        case "$arg" in
        -h | --help) return 0 ;;
        esac
    done
    return 1
}

function jcoa() {
    load_bach_config git
    # Commit all submodules first, then the current repository, using opencode.
    #
    # USAGE:
    #   jcoa                        - Commit submodules first, then the repo
    #   jcoa "<extra instructions>" - Append instructions to the commit prompt
    #   jcoa -m <provider/model>    - Override the model for this run
    #   jcoa -h|--help              - Show this help message
    #
    # Accepts the same configuration as jco (config.sh + config-git.sh):
    #   BACH_JCO_MODEL, BACH_JCO_PROMPT_FILE, BACH_JCO_EXTRA
    local usage='
Usage: jcoa [options] [extra instructions...]

  Commit all submodules first (deepest first), then the current repository,
  using opencode. Already committed submodules are skipped on rerun.

  -m, --model <model>   Model to use (provider/model)
  -h, --help            Show this help message

Accepts the same configuration as jco (config.sh + config-git.sh):
  BACH_JCO_MODEL         Default model (provider/model)
  BACH_JCO_PROMPT_FILE   Markdown commit prompt file
  BACH_JCO_EXTRA         Extra instructions appended to the prompt
'

    if jco_wants_help "$@"; then
        printf '%s\n' "$usage"
        return 0
    fi

    if ! validate_git_repo; then
        return 1
    fi

    local git_root="$GIT_ROOT"

    # Pick the model once so commits in submodules don't re-prompt.
    local -a jco_args=("$@")
    if ! jco_has_model_arg "$@"; then
        if ! jco_select_model; then
            return 1
        fi
        if [ -n "$JCO_MODEL_CHOICE" ]; then
            jco_args=(-m "$JCO_MODEL_CHOICE" "${jco_args[@]}")
        fi
    fi

    # Run in a subshell so the caller's working directory never changes.
    (
        cd "$git_root" || {
            log_error "❌ Failed to change to repository root: $git_root"
            exit 1
        }

        log_info "🔍 Committing submodules first..."

        JCO_COMMIT_FAILED=()
        if ! jco_commit_submodules "$git_root" "${jco_args[@]}"; then
            log_error "❌ Failed to commit some submodules:"
            for failed_repo in "${JCO_COMMIT_FAILED[@]}"; do
                log_error "   - $failed_repo"
            done
            log_info "💡 Fix the issue and rerun; already committed repositories will be skipped."
            exit 1
        fi

        if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
            if ! jco "${jco_args[@]}"; then
                log_error "❌ Failed to commit repository root"
                exit 1
            fi
        else
            log_info "ℹ️  No changes to commit in repository root"
        fi
    )
}

function jco_push_submodules() {
    # Recursively push submodules deepest-first.
    # Continues after a submodule fails so other submodules can still be
    # pushed. Returns non-zero when any submodule in the tree failed.
    # Args: $1 - repository directory
    local repo_dir="$1"

    local gitmodules="$repo_dir/.gitmodules"
    if [ ! -f "$gitmodules" ]; then
        return 0
    fi

    local subtree_failed=0
    local submodule_path full_path unpushed_count
    while IFS= read -r submodule_path; do
        [ -z "$submodule_path" ] && continue

        full_path="$repo_dir/$submodule_path"

        if [ ! -d "$full_path" ] || [ ! -e "$full_path/.git" ]; then
            continue
        fi

        # Push nested submodules before their parent. If a nested submodule
        # fails, skip the parent so it cannot reference an unpushed child.
        if ! jco_push_submodules "$full_path"; then
            log_warning "⚠️  Skipping submodule with failed nested submodule: $submodule_path"
            subtree_failed=1
            continue
        fi

        if ! git -C "$full_path" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
            # No upstream: fail only when HEAD has commits not on any remote.
            unpushed_count=$(git -C "$full_path" rev-list --count HEAD --not --remotes 2>/dev/null) || unpushed_count=0
            if [ "${unpushed_count:-0}" -gt 0 ]; then
                log_error "❌ Submodule has unpushed commits but no upstream: $full_path"
                JCO_PUSH_FAILED+=("$full_path")
                subtree_failed=1
            else
                log_info "ℹ️  No unpushed commits in submodule: $submodule_path"
            fi
            continue
        fi

        if [ -z "$(git -C "$full_path" log --oneline '@{u}..' 2>/dev/null)" ]; then
            log_info "ℹ️  No unpushed commits in submodule: $submodule_path"
            continue
        fi

        log_info "📤 Pushing submodule: $submodule_path"
        if ! git -C "$full_path" push; then
            log_error "❌ Failed to push submodule: $full_path"
            JCO_PUSH_FAILED+=("$full_path")
            subtree_failed=1
        fi
    done < <(git config --file "$gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null | cut -d' ' -f2-)

    return $subtree_failed
}

function jcop() {
    load_bach_config git
    # Commit the current repository with jco, then push it.
    #
    # USAGE:
    #   jcop                        - Commit with the configured defaults, then push
    #   jcop "<extra instructions>" - Append instructions to the commit prompt
    #   jcop -m <provider/model>    - Override the model for this run
    #   jcop -h|--help              - Show this help message
    #
    # Accepts the same configuration as jco (config.sh + config-git.sh):
    #   BACH_JCO_MODEL, BACH_JCO_PROMPT_FILE, BACH_JCO_EXTRA
    local usage='
Usage: jcop [options] [extra instructions...]

  Commit the current repository with opencode, then push it.

  -m, --model <model>   Model to use (provider/model)
  -h, --help            Show this help message

Accepts the same configuration as jco (config.sh + config-git.sh):
  BACH_JCO_MODEL         Default model (provider/model)
  BACH_JCO_PROMPT_FILE   Markdown commit prompt file
  BACH_JCO_EXTRA         Extra instructions appended to the prompt
'

    if jco_wants_help "$@"; then
        printf '%s\n' "$usage"
        return 0
    fi

    jco "$@" || return 1

    log_info "📤 Pushing repository..."
    git push
}

function jcoap() {
    load_bach_config git
    # Commit submodules and the current repository with jcoa, then push all.
    #
    # USAGE:
    #   jcoap                        - Commit submodules first, then push all
    #   jcoap "<extra instructions>" - Append instructions to the commit prompt
    #   jcoap -m <provider/model>    - Override the model for this run
    #   jcoap -h|--help              - Show this help message
    #
    # Already committed/pushed repositories are skipped on rerun.
    # Accepts the same configuration as jco (config.sh + config-git.sh):
    #   BACH_JCO_MODEL, BACH_JCO_PROMPT_FILE, BACH_JCO_EXTRA
    local usage='
Usage: jcoap [options] [extra instructions...]

  Commit all submodules first (deepest first), then the current repository,
  using opencode, then push everything. Already committed/pushed repositories
  are skipped on rerun.

  -m, --model <model>   Model to use (provider/model)
  -h, --help            Show this help message

Repositories with unpushed commits but no upstream are reported as failures.
Accepts the same configuration as jco (config.sh + config-git.sh):
  BACH_JCO_MODEL         Default model (provider/model)
  BACH_JCO_PROMPT_FILE   Markdown commit prompt file
  BACH_JCO_EXTRA         Extra instructions appended to the prompt
'

    if jco_wants_help "$@"; then
        printf '%s\n' "$usage"
        return 0
    fi

    jcoa "$@" || return 1

    if ! validate_git_repo; then
        return 1
    fi

    local git_root="$GIT_ROOT"

    # Run in a subshell so the caller's working directory never changes.
    (
        cd "$git_root" || {
            log_error "❌ Failed to change to repository root: $git_root"
            exit 1
        }

        log_info "📤 Pushing submodules..."

        JCO_PUSH_FAILED=()
        if ! jco_push_submodules "$git_root"; then
            log_error "❌ Failed to push some submodules:"
            for failed_repo in "${JCO_PUSH_FAILED[@]}"; do
                log_error "   - $failed_repo"
            done
            log_warning "⚠️  Skipping repository push until submodules are pushed."
            log_info "💡 Fix the issue and rerun; already pushed repositories will be skipped."
            exit 1
        fi

        if ! git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
            unpushed_count=$(git rev-list --count HEAD --not --remotes 2>/dev/null) || unpushed_count=0
            if [ "${unpushed_count:-0}" -gt 0 ]; then
                log_error "❌ Repository has unpushed commits but no upstream"
                exit 1
            fi
            log_info "ℹ️  No unpushed commits in repository root"
            exit 0
        fi

        if [ -z "$(git log --oneline '@{u}..' 2>/dev/null)" ]; then
            log_info "ℹ️  No unpushed commits in repository root"
            exit 0
        fi

        log_info "📤 Pushing repository..."
        if ! git push; then
            log_error "❌ Failed to push repository"
            exit 1
        fi
    )
}

# -----------------------------------
#      just-committed discovery
# -----------------------------------

# Helpers shared by find_just_committed_all. Matches are stored in parallel
# indexed arrays (bash 3.2 compatible - no associative arrays / mapfile).
# FJC_M_REL[i]    relative path from the scan base ('' means the base itself)
# FJC_M_ABS[i]    absolute repository path
# FJC_M_NAME[i]   display name of the repository
# FJC_M_MSG[i]    HEAD commit subject (always starts with '/// ')
# FJC_M_HASH[i]   short commit hash
# FJC_M_AUTHOR[i] commit author
# FJC_M_DATE[i]   relative commit date
# FJC_M_BRANCH[i] current branch (or 'detached HEAD')
# FJC_NODES[]     every directory/leaf that leads to a match (tree building)

function fjc_reset() {
    # Reset all discovery state used by find_just_committed_all
    FJC_M_REL=()
    FJC_M_ABS=()
    FJC_M_NAME=()
    FJC_M_MSG=()
    FJC_M_HASH=()
    FJC_M_AUTHOR=()
    FJC_M_DATE=()
    FJC_M_BRANCH=()
    FJC_NODES=()
}

function fjc_parse_code_workspace() {
    # Parse a VSCode multi-root .code-workspace file
    # Args: $1 - path to the .code-workspace file
    # Output: one line per folder: "<name>\t<absolute path>"
    local ws_file="$1"

    if [ ! -f "$ws_file" ]; then
        log_error "❌ Workspace file not found: $ws_file"
        return 1
    fi

    local py
    py=$(command -v python3 || command -v python || true)
    if [ -z "$py" ]; then
        log_error "❌ python3 is required to parse code-workspace files"
        return 1
    fi

    "$py" - "$ws_file" <<'PY'
import json
import os
import sys

ws_file = sys.argv[1]
with open(ws_file, "r", encoding="utf-8") as handle:
    workspace = json.load(handle)

base = os.path.dirname(os.path.abspath(ws_file))
for folder in workspace.get("folders", []):
    path = folder.get("path", "")
    if not path:
        continue
    name = folder.get("name") or os.path.basename(os.path.normpath(path))
    abspath = os.path.normpath(os.path.join(base, path))
    sys.stdout.write("%s\t%s\n" % (name, abspath))
PY
}

function fjc_check_and_add() {
    # Record a repository only when its HEAD commit starts with '/// '
    # Args: $1 - relative path from the scan base ('' for the base itself)
    #       $2 - absolute repository path
    #       $3 - display name
    local rel_path="$1"
    local repo_path="$2"
    local repo_name="$3"

    if [ ! -d "$repo_path" ]; then
        return 1
    fi

    if ! git -C "$repo_path" rev-parse --git-dir >/dev/null 2>&1; then
        return 1
    fi

    local head_message
    head_message=$(git -C "$repo_path" log -1 --pretty=format:"%s" HEAD 2>/dev/null)

    if [[ "$head_message" != "/// "* ]]; then
        return 1
    fi

    # Skip duplicates (keeps the first, shallowest entry)
    local existing
    for existing in "${FJC_M_ABS[@]}"; do
        if [ "$existing" = "$repo_path" ]; then
            return 0
        fi
    done

    FJC_M_REL+=("$rel_path")
    FJC_M_ABS+=("$repo_path")
    FJC_M_NAME+=("$repo_name")
    FJC_M_MSG+=("$head_message")
    FJC_M_HASH+=("$(git -C "$repo_path" rev-parse --short HEAD 2>/dev/null)")
    FJC_M_AUTHOR+=("$(git -C "$repo_path" log -1 --pretty=format:"%an" HEAD 2>/dev/null)")
    FJC_M_DATE+=("$(git -C "$repo_path" log -1 --pretty=format:"%cr" HEAD 2>/dev/null)")
    FJC_M_BRANCH+=("$(git -C "$repo_path" symbolic-ref --short -q HEAD 2>/dev/null || echo 'detached HEAD')")
    return 0
}

function fjc_collect_submodules() {
    # Recursively scan git submodules below a repository and record matches
    # Args: $1 - repository directory to scan
    #       $2 - base directory used to compute relative paths
    local repo_dir="$1"
    local base_dir="$2"

    if [ ! -d "$repo_dir" ]; then
        return 0
    fi

    if ! git -C "$repo_dir" rev-parse --git-dir >/dev/null 2>&1; then
        return 0
    fi

    local sub_abs rel_path sub_name
    while IFS= read -r sub_abs; do
        [ -z "$sub_abs" ] && continue
        rel_path="${sub_abs#"$base_dir"/}"
        sub_name=$(basename "$sub_abs")
        fjc_check_and_add "$rel_path" "$sub_abs" "$sub_name"
    done < <(cd "$repo_dir" && git submodule foreach --recursive --quiet 'echo "$PWD"' 2>/dev/null)
}

function fjc_collect_workspace() {
    # Collect matching repositories from a VSCode .code-workspace file
    # Args: $1 - path to the .code-workspace file
    local ws_file="$1"
    local base_dir
    base_dir=$(cd "$(dirname "$ws_file")" && pwd)

    local folder_name folder_path rel_path
    while IFS=$'\t' read -r folder_name folder_path; do
        [ -z "$folder_path" ] && continue

        if [ "$folder_path" = "$base_dir" ]; then
            rel_path=""
        else
            rel_path="${folder_path#"$base_dir"/}"
            # Folders outside the workspace base fall back to their basename
            if [ "$rel_path" = "$folder_path" ] || [[ "$rel_path" == /* ]]; then
                rel_path=$(basename "$folder_path")
            fi
        fi

        fjc_check_and_add "$rel_path" "$folder_path" "$folder_name"
        # Folders may themselves contain submodules worth reporting
        fjc_collect_submodules "$folder_path" "$base_dir"
    done < <(fjc_parse_code_workspace "$ws_file")
}

function fjc_collect_current_repo() {
    # Collect matches from a repository and all of its submodules
    # Args: $1 - git repository root
    local git_root="$1"
    fjc_check_and_add "" "$git_root" "$(basename "$git_root")"
    fjc_collect_submodules "$git_root" "$git_root"
}

function fjc_add_node() {
    # Add a tree node path if it is not already present
    local candidate="$1"
    local existing
    for existing in "${FJC_NODES[@]}"; do
        if [ "$existing" = "$candidate" ]; then
            return 0
        fi
    done
    FJC_NODES+=("$candidate")
}

function fjc_build_nodes() {
    # Populate FJC_NODES with match leaves and all of their ancestor directories
    FJC_NODES=()
    local i rel_path node_path
    for i in "${!FJC_M_REL[@]}"; do
        rel_path="${FJC_M_REL[$i]}"
        [ -z "$rel_path" ] && continue
        node_path="$rel_path"
        while [ -n "$node_path" ] && [ "$node_path" != "." ]; do
            fjc_add_node "$node_path"
            node_path=$(dirname "$node_path")
        done
    done
}

function fjc_match_index() {
    # Print the match index for a relative path, or fail when not a match
    local rel_path="$1"
    local i
    for i in "${!FJC_M_REL[@]}"; do
        if [ "${FJC_M_REL[$i]}" = "$rel_path" ]; then
            printf '%s' "$i"
            return 0
        fi
    done
    return 1
}

function fjc_detail_for() {
    # Build the inline commit detail suffix for a tree node
    # Args: $1 - relative path ('' for the root)
    #       $2 - 'true' to include hash/author/date/branch details
    local rel_path="$1"
    local verbose="$2"
    local index

    if ! index=$(fjc_match_index "$rel_path"); then
        return 0
    fi

    local detail=" ${ANSIFmt__bright_green:-}🦝${ANSIFmt__reset:-} ${FJC_M_MSG[$index]}"
    if [[ "$verbose" == "true" || "$verbose" == "-v" ]]; then
        detail+=" ${ANSIFmt__gray:-}[${FJC_M_HASH[$index]} by ${FJC_M_AUTHOR[$index]} (${FJC_M_DATE[$index]})]${ANSIFmt__reset:-}"
        detail+=" ${ANSIFmt__gray:-}🌿 ${FJC_M_BRANCH[$index]}${ANSIFmt__reset:-}"
    fi
    printf '%s' "$detail"
}

function fjc_has_children() {
    # Return 0 when a tree node has at least one child
    local parent="$1"
    local node_path node_parent
    for node_path in "${FJC_NODES[@]}"; do
        node_parent=$(dirname "$node_path")
        [ "$node_parent" = "." ] && node_parent=""
        if [ "$node_parent" = "$parent" ]; then
            return 0
        fi
    done
    return 1
}

function fjc_print_children() {
    # Recursively render the ASCII tree for the children of a node
    # Args: $1 - parent relative path ('' for the root)
    #       $2 - prefix string used for indentation/connectors
    #       $3 - 'true' to include verbose commit details
    local parent="$1"
    local prefix="$2"
    local verbose="$3"

    local -a children=()
    local node_path node_parent
    for node_path in "${FJC_NODES[@]}"; do
        node_parent=$(dirname "$node_path")
        [ "$node_parent" = "." ] && node_parent=""
        if [ "$node_parent" = "$parent" ]; then
            children+=("$node_path")
        fi
    done

    local count=${#children[@]}
    if [ "$count" -eq 0 ]; then
        return 0
    fi

    # Sort children deterministically without mapfile (for bash 3.2 support)
    local sorted line
    sorted=$(printf '%s\n' "${children[@]}" | LC_ALL=C sort)
    children=()
    while IFS= read -r line; do
        children+=("$line")
    done <<<"$sorted"

    local i label connector new_prefix
    for ((i = 0; i < count; i++)); do
        node_path="${children[$i]}"
        label=$(basename "$node_path")

        if [ $((i + 1)) -eq "$count" ]; then
            connector="└── "
            new_prefix="${prefix}    "
        else
            connector="├── "
            new_prefix="${prefix}│   "
        fi

        echo "${prefix}${connector}${label}$(fjc_detail_for "$node_path" "$verbose")"

        if fjc_has_children "$node_path"; then
            fjc_print_children "$node_path" "$new_prefix" "$verbose"
        fi
    done
}

function fjc_render_tree() {
    # Render the full ASCII tree of repositories with '/// ' HEAD commits
    # Args: $1 - root label
    #       $2 - 'true' to include verbose commit details
    local root_label="$1"
    local verbose="$2"

    fjc_build_nodes
    printf '%s\n' "${root_label}$(fjc_detail_for "" "$verbose")"
    fjc_print_children "" "" "$verbose"
}

function find_just_committed_all() {
    load_bach_config git
    # Find repositories whose current HEAD commit starts with '/// '
    #
    # USAGE:
    #   find_just_committed_all [<workspace>|<dir>] [-v|--details]
    #
    # ARGUMENTS:
    #   <workspace>    Path to a VSCode .code-workspace file. When provided,
    #                  its folders (and their submodules) are scanned instead
    #                  of the current repository.
    #   <dir>          A directory inside a git repository to scan.
    #   -v|--details   Show commit hash, author, date and branch inline.
    #
    # OUTPUT:
    #   An ASCII tree of the matching repositories, nested by path. Only
    #   repositories with a '/// ' commit at HEAD are shown.
    local workspace_file=""
    local scan_dir=""
    local show_details="false"

    local arg
    for arg in "$@"; do
        case "$arg" in
        true)
            show_details="true"
            ;;
        false)
            show_details="false"
            ;;
        -v | --details | --verbose)
            show_details="true"
            ;;
        *.code-workspace)
            workspace_file="$arg"
            ;;
        "")
            ;;
        *)
            if [ -d "$arg" ]; then
                scan_dir="$arg"
            else
                workspace_file="$arg"
            fi
            ;;
        esac
    done

    log_info "🔍 Searching for repositories with '/// ' commits at current HEAD..."

    fjc_reset

    local root_label
    if [ -n "$workspace_file" ]; then
        if [ ! -f "$workspace_file" ]; then
            log_error "❌ Workspace file not found: $workspace_file"
            return 1
        fi
        root_label=$(basename "$workspace_file")
        root_label="${root_label%.code-workspace}"
        log_info "🗂️  Reading code-workspace: $workspace_file"
        fjc_collect_workspace "$workspace_file"
    elif [ -n "$scan_dir" ]; then
        if ! git -C "$scan_dir" rev-parse --show-toplevel >/dev/null 2>&1; then
            log_error "❌ Not a git repository: $scan_dir"
            return 1
        fi
        root_label=$(basename "$(git -C "$scan_dir" rev-parse --show-toplevel)")
        fjc_collect_current_repo "$(git -C "$scan_dir" rev-parse --show-toplevel)"
    else
        # Validate git repository and fall back to the current one + submodules
        if ! validate_git_repo; then
            return 1
        fi
        root_label=$(basename "$GIT_ROOT")
        fjc_collect_current_repo "$GIT_ROOT"
    fi

    local found_count=${#FJC_M_REL[@]}

    if [ "$found_count" -eq 0 ]; then
        log_info "📊 Found 0 repositories with '/// ' commits at current HEAD"
        return 0
    fi

    echo ""
    fjc_render_tree "$root_label" "$show_details"
    echo ""
    log_info "📊 Found $found_count repositories with '/// ' commits at current HEAD"
}

function remove_submodule() {
    load_bach_config git
    local submodule_path="$1"

    if [ -z "$submodule_path" ]; then
        log_info "Usage: remove_submodule <submodule_path>"
        return 1
    fi

    if [ ! -d "$submodule_path" ]; then
        log_error "Submodule path '$submodule_path' does not exist"
        return 1
    fi

    # Validate git repository
    if ! validate_git_repo; then
        return 1
    fi

    log_info "Removing submodule: $submodule_path"

    # Step 1: Deinitialize the submodule
    git submodule deinit -f "$submodule_path"

    # Step 2: Remove from git index and working tree
    git rm -f "$submodule_path"

    # Step 3: Remove from .git/modules (if exists)
    if [ -d ".git/modules/$submodule_path" ]; then
        rm -rf ".git/modules/$submodule_path"
    fi

    # Step 4: Clean up any remaining config
    git config --remove-section "submodule.$submodule_path" 2>/dev/null || true

    log_ok "Submodule '$submodule_path' removed successfully"
    log_warning "Don't forget to commit the changes!"
}

function git_ls_large_objects() {
    load_bach_config git
    git rev-list --objects --all |
        git cat-file --batch-check='%(objecttype) %(objectname) %(objectsize) %(rest)' |
        sort -k3 -n -r
}

function git_ls_ignored_files() {
    load_bach_config git
    # List ignored directories in the git repository
    # Shows directories that are ignored by .gitignore and not tracked by git
    git ls-files --others --ignored --exclude-standard
}

function git_ls_ignored_directories() {
    load_bach_config git
    # List ignored directories in the git repository
    # Shows directories that are ignored by .gitignore and not tracked by git
    git ls-files --others --ignored --exclude-standard --directory
}

# -----------------------------------
#            clean copy
# -----------------------------------

declare -a GCC_REPOS
declare -a GCC_RELS
GCC_REMOTE=0
GCC_REMOTE_HOST=""
GCC_REMOTE_PORT=""
GCC_REMOTE_PATH=""
GCC_REMOTE_BASE=""

function _git_copy_clean_usage() {
    cat <<'EOF'
git_copy_clean - copy a checkout without its git-ignored files

USAGE:
  git_copy_clean [-g|--with-git] [--force] <src> <dst>

OPTIONS:
  -g, --with-git   also copy .git and the submodules' .git files/dirs, so
                   <dst> is a working checkout (history + submodule stores)
  --force          allow copying into a non-empty <dst>
  -h, --help       show this help

EXAMPLES:
  git_copy_clean ~/git/proj ~/git/proj-clean
  git_copy_clean -g ~/git/proj ~/git/proj-02   # ready-to-run second checkout
  git_copy_clean ~/git/proj jk:/srv/proj       # copy to a remote host
  git_copy_clean ~/git/proj ssh://jk/srv/proj  # same, using an ssh:// URL

<dst> may be local, [user@]host:path, or
ssh://[user@]host[:port]/path. Remote destinations need ssh and are created
with mkdir -p. A local path containing ':' should be written as ./name:tag or
an absolute path so it is not mistaken for a remote destination.

Copies tracked + untracked-not-ignored files for the superproject and every
initialized submodule, so each repo's own .gitignore applies. Symlinks and
permissions are preserved; empty directories are not created.
Requires rsync >= 3.0 (macOS: brew install rsync).
EOF
}

function _git_copy_clean_collect() {
    # Collect a repo and its submodules recursively into GCC_REPOS/GCC_RELS
    # Args: $1 - repo path
    #       $2 - path relative to the copy root ("" for the superproject)
    local repo="$1"
    local rel="$2"
    local sub

    GCC_REPOS+=("$repo")
    GCC_RELS+=("$rel")

    # Gitlinks stay in the index even when a submodule is not initialized
    while IFS= read -r sub; do
        [ -n "$sub" ] || continue
        if [ ! -d "$repo/$sub" ] || ! git -C "$repo/$sub" rev-parse --git-dir >/dev/null 2>&1; then
            log_warning "Skipping uninitialized submodule: ${rel:+$rel/}$sub"
            continue
        fi
        _git_copy_clean_collect "$repo/$sub" "${rel:+$rel/}$sub"
    done < <(git -C "$repo" ls-files --stage | awk '$1 == "160000" { print $4 }')
}

function _git_copy_clean_quote() {
    # Quote a value for a POSIX remote shell
    local value="$1"
    value=${value//\'/\'\\\'\'}
    printf "'%s'" "$value"
}

function _git_copy_clean_remote_path_expr() {
    # Build a shell expression for a remote path, expanding a leading ~/
    local path="$1"
    case "$path" in
        "~")
            printf '~'
            ;;
        "~/"*)
            printf '~/%s' "$(_git_copy_clean_quote "${path#??}")"
            ;;
        *)
            _git_copy_clean_quote "$path"
            ;;
    esac
}

function _git_copy_clean_remote_join() {
    # Join a remote base path and a path relative to the copy root
    local path="$1"
    local rel="$2"

    if [ -z "$rel" ]; then
        printf '%s' "$path"
        return 0
    fi

    case "$path" in
        /)
            printf '/%s' "$rel"
            ;;
        */)
            printf '%s%s' "$path" "$rel"
            ;;
        *)
            printf '%s/%s' "$path" "$rel"
            ;;
    esac
}

function _git_copy_clean_parse_dest() {
    # Parse a destination into GCC_REMOTE_* state.
    # Returns 0 for local/valid remote, 2 for an invalid remote destination.
    local dst="$1"
    local rest
    local authority
    local path
    local host
    local port

    GCC_REMOTE=0
    GCC_REMOTE_HOST=""
    GCC_REMOTE_PORT=""
    GCC_REMOTE_PATH=""
    GCC_REMOTE_BASE=""

    case "$dst" in
        ssh://*)
            rest="${dst#ssh://}"
            authority="${rest%%/*}"
            if [ "$authority" = "$rest" ]; then
                return 2
            fi
            path="/${rest#*/}"
            if [ -z "$authority" ]; then
                return 2
            fi

            port=""
            case "$authority" in
                \[*\]:*)
                    port="${authority##*:}"
                    authority="${authority%:*}"
                    ;;
                \[*\])
                    ;;
                *:*)
                    port="${authority##*:}"
                    authority="${authority%:*}"
                    ;;
            esac
            if [ -n "$port" ]; then
                case "$port" in
                    *[!0-9]*)
                        return 2
                        ;;
                esac
            fi

            GCC_REMOTE=1
            GCC_REMOTE_HOST="$authority"
            GCC_REMOTE_PORT="$port"
            GCC_REMOTE_PATH="$path"
            GCC_REMOTE_BASE="${dst%/}"
            ;;
        *:*)
            host="${dst%%:*}"
            path="${dst#*:}"
            case "$host" in
                "" | */*)
                    return 0
                    ;;
            esac
            if [ -z "$path" ]; then
                return 2
            fi

            GCC_REMOTE=1
            GCC_REMOTE_HOST="$host"
            GCC_REMOTE_PATH="$path"
            GCC_REMOTE_BASE="${dst%/}"
            ;;
    esac

    return 0
}

function _git_copy_clean_ssh() {
    # Run a command on the previously parsed remote host
    local command="$1"
    if [ -n "$GCC_REMOTE_PORT" ]; then
        ssh -p "$GCC_REMOTE_PORT" "$GCC_REMOTE_HOST" "$command"
    else
        ssh "$GCC_REMOTE_HOST" "$command"
    fi
}

function git_copy_clean() {
    load_bach_config git
    # Copy a checkout without git-ignored files (superproject + submodules)
    #
    # USAGE:
    #   git_copy_clean [-g|--with-git] [--force] <src> <dst>
    #
    # EXAMPLES:
    #   git_copy_clean ~/git/proj ~/git/proj-clean
    #   git_copy_clean -g ~/git/proj ~/git/proj-02
    local with_git=0
    local force=0
    local src
    local dst
    local rsync_help
    local i
    local repo
    local rel
    local target
    local target_path
    local remote
    local remote_base
    local remote_path
    local qpath
    local size
    local -a rsync_opts

    while [ $# -gt 0 ]; do
        case "$1" in
            -h | --help)
                _git_copy_clean_usage
                return 0
                ;;
            -g | --with-git)
                with_git=1
                shift
                ;;
            --force)
                force=1
                shift
                ;;
            --)
                shift
                break
                ;;
            -?*)
                log_error "Unknown option: $1"
                return 1
                ;;
            *)
                break
                ;;
        esac
    done

    if [ $# -ne 2 ]; then
        log_error "Expected <src> and <dst>"
        _git_copy_clean_usage >&2
        return 1
    fi

    src="$1"
    dst="$2"

    if [ ! -d "$src" ]; then
        log_error "Source is not a directory: $src"
        return 1
    fi
    src="$(cd "$src" && pwd -P)"

    if ! git -C "$src" rev-parse --git-dir >/dev/null 2>&1; then
        log_error "Not a git repository: $src"
        return 1
    fi

    _git_copy_clean_parse_dest "$dst"
    case "$?" in
        0) ;;
        *)
            log_error "Invalid remote destination: $dst"
            return 1
            ;;
    esac
    remote="$GCC_REMOTE"
    remote_base="$GCC_REMOTE_BASE"
    remote_path="$GCC_REMOTE_PATH"

    if ! command -v rsync >/dev/null 2>&1; then
        log_error "rsync not found"
        return 1
    fi
    rsync_help="$(rsync --help 2>&1 || true)"
    if ! printf '%s\n' "$rsync_help" | grep -q -- '--from0'; then
        log_error "rsync >= 3.0 is required (macOS: brew install rsync)"
        return 1
    fi
    rsync_opts=(-a --from0 --files-from=-)
    if printf '%s\n' "$rsync_help" | grep -q -- '--ignore-missing-args'; then
        rsync_opts+=(--ignore-missing-args)
    fi

    if [ "$remote" -eq 1 ] && ! command -v ssh >/dev/null 2>&1; then
        log_error "ssh not found (required for remote destinations)"
        return 1
    fi

    if [ "$remote" -eq 1 ]; then
        if [ "$force" -eq 0 ]; then
            qpath="$(_git_copy_clean_remote_path_expr "$remote_path")"
            if _git_copy_clean_ssh "test -d $qpath && [ -n \"\$(ls -A $qpath 2>/dev/null)\" ]"; then
                log_error "Destination is not empty: $dst (use --force)"
                return 1
            fi
        fi
    else
        if [ -e "$dst" ] && [ -n "$(ls -A "$dst" 2>/dev/null)" ] && [ "$force" -eq 0 ]; then
            log_error "Destination is not empty: $dst (use --force)"
            return 1
        fi
        mkdir -p "$dst" || return 1
        dst="$(cd "$dst" && pwd -P)"

        case "$dst/" in
            "$src"/*)
                log_error "Destination is inside the source: $dst"
                return 1
                ;;
        esac
    fi

    GCC_REPOS=()
    GCC_RELS=()
    _git_copy_clean_collect "$src" ""

    for i in "${!GCC_REPOS[@]}"; do
        repo="${GCC_REPOS[$i]}"
        rel="${GCC_RELS[$i]}"

        if [ "$remote" -eq 1 ]; then
            target="$remote_base${rel:+/$rel}"
            target_path="$(_git_copy_clean_remote_join "$remote_path" "$rel")"
            qpath="$(_git_copy_clean_remote_path_expr "$target_path")"
            if ! _git_copy_clean_ssh "mkdir -p $qpath"; then
                log_error "Failed to create remote directory: $target_path"
                return 1
            fi
        else
            target="$dst${rel:+/$rel}"
            mkdir -p "$target" || return 1
        fi

        log_info "Copying files: ${rel:-<root>}"
        (
            cd "$repo" || exit 1
            git ls-files -z --cached --others --exclude-standard |
                rsync "${rsync_opts[@]}" ./ "$target/"
        ) || {
            log_error "Failed to copy: $repo"
            return 1
        }
    done

    if [ "$with_git" -eq 1 ]; then
        log_info "Copying .git (history and submodule object stores)..."
        if [ -f "$src/.git" ]; then
            log_warning "Source is a linked worktree; the copy shares its git dir"
            if [ "$remote" -eq 1 ]; then
                rsync -a "$src/.git" "$remote_base/.git" || return 1
            else
                cp "$src/.git" "$dst/.git" || return 1
            fi
        elif [ "$remote" -eq 1 ]; then
            rsync -a "$src/.git/" "$remote_base/.git/" || return 1
        else
            rsync -a "$src/.git/" "$dst/.git/" || return 1
        fi

        for i in "${!GCC_REPOS[@]}"; do
            if [ "$i" -eq 0 ]; then
                continue
            fi
            repo="${GCC_REPOS[$i]}"
            rel="${GCC_RELS[$i]}"
            if [ "$remote" -eq 1 ]; then
                target="$remote_base/$rel"
            else
                target="$dst/$rel"
            fi

            if [ -f "$repo/.git" ]; then
                if [ "$remote" -eq 1 ]; then
                    rsync -a "$repo/.git" "$target/.git" || return 1
                else
                    cp "$repo/.git" "$target/.git" || return 1
                fi
            elif [ -d "$repo/.git" ]; then
                rsync -a "$repo/.git/" "$target/.git/" || return 1
            fi
        done
    fi

    if [ "$remote" -eq 1 ]; then
        qpath="$(_git_copy_clean_remote_path_expr "$remote_path")"
        size="$(_git_copy_clean_ssh "du -sh $qpath 2>/dev/null | cut -f1" 2>/dev/null || true)"
    else
        size="$(du -sh "$dst" 2>/dev/null | cut -f1)"
    fi
    log_ok "Copied ${#GCC_REPOS[@]} repo(s) to $dst${size:+ ($size)}"
    if [ "$with_git" -eq 0 ]; then
        log_info "No .git copied; re-run with -g for a ready-to-run checkout"
    fi
}

# Export public API functions
export -f gl gl_quick_jump gl_search gl_interactive
export -f just_commit just_push just_commit_all just_push_all
export -f jco jcoa jcop jcoap
export -f jco_wants_help jco_commit_submodules jco_push_submodules
export -f jco_configured_models jco_has_model_arg jco_select_model
export -f find_just_committed_all remove_submodule
export -f git_ls_large_objects git_ls_ignored_files git_ls_ignored_directories
export -f git_copy_clean git_remember_passwords git_remember_credentials git_trust_current_dir just_amend

# Export internal helpers (needed by public functions in subshells)
export -f validate_params validate_git_repo change_directory process_submodules_recursive
export -f _git_copy_clean_usage _git_copy_clean_collect
export -f _git_copy_clean_quote _git_copy_clean_remote_path_expr
export -f _git_copy_clean_remote_join _git_copy_clean_parse_dest _git_copy_clean_ssh
export -f gl_collect_all_submodules gl_find_submodules_recursive gl_display_by_levels
export -f just_commit_push

# Export just-committed discovery helpers
export -f fjc_reset fjc_parse_code_workspace fjc_check_and_add fjc_collect_submodules
export -f fjc_collect_workspace fjc_collect_current_repo fjc_add_node fjc_build_nodes
export -f fjc_match_index fjc_detail_for fjc_has_children fjc_print_children fjc_render_tree
