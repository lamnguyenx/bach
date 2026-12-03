#!/bin/bash
# ==============================================================
#                         FILES
# ==============================================================
# File manipulation utilities

function get_md5sum_short() {
    md5sum "$1" | cut -d' ' -f1 | cut -c1-7
}

function archive() {
    for source in "$@"; do
        timestamp="$(get_timeslug)"
        target="$(dirname "$source")/__archived__/$timestamp---$(basename "$source")"

        [[ ! -e "$source" ]] && {
            log_ok "Skipped"
            continue
        }

        [[ -e "$target" ]] && {
            log_error "Detected pre-existing target:" "$target"
            continue
        }

        mkdir -p "$(dirname "$target")"
        mv "$source" "$target" || {
            log_error "Something went wrong"
            log_error "Perhaps due to file permission.."
        }

        log_ok "Archived" "'$source'" "--moved->" "'$target'"
    done
}

function convert_single_rclonelink() {
    local linkfile="$1"
    # Read the target path from the .rclonelink file
    target=$(cat "$linkfile")

    # Get the original filename (remove .rclonelink extension)
    original="${linkfile%.rclonelink}"

    # Check if target is not empty
    [[ -z "$target" ]] && {
        log_warning "Skipping empty: $linkfile"
        return
    }

    # Create the symlink
    if ln -sf "$target" "$original"; then
        log_ok "Created: $original -> $target"
        # Remove the .rclonelink file
        rm "$linkfile"
    else
        log_error "Failed: $linkfile"
    fi
}

alias rcv="convert_rclonelinks"
function convert_rclonelinks() {
    local target_dir="${1:-.}" # Default to current directory if no arg
    local num_procs="${2:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null | awk '{print $2}' || echo 4)}"

    # Cap num_procs at 8 to avoid excessive parallelism
    if ((num_procs > 8)); then
        num_procs=8
    fi

    log_info "Converting .rclonelink files to symlinks in: $target_dir"

    # Find all .rclonelink files recursively and process in parallel
    if command -v parallel >/dev/null 2>&1; then
        find "$target_dir" -type f -name "*.rclonelink" | parallel -j $num_procs convert_single_rclonelink
    else
        log_error "GNU parallel not found. Install it with 'brew install parallel' (macOS), 'apt/yum install parallel' (Linux), or 'conda install -c conda-forge parallel' (Conda), or process files individually with convert_single_rclonelink"
        return 1
    fi

    log_ok "Done!"
}

function ln_tree() {
    local source_dir="$1"
    local target_dir="$2"

    # Validation
    if [[ $# -lt 2 ]]; then
        log_error "Usage: ln_tree <source_dir> <target_dir>"
        return 1
    fi

    if [[ ! -e "$source_dir" ]]; then
        log_error "Source directory does not exist: $source_dir"
        return 1
    fi

    if [[ ! -d "$source_dir" ]]; then
        log_error "Source is not a directory: $source_dir"
        return 1
    fi

    # Create target directory if it doesn't exist
    if [[ ! -e "$target_dir" ]]; then
        mkdir -p "$target_dir" || {
            log_error "Failed to create target directory: $target_dir"
            return 1
        }
        log_ok "Created target directory: $target_dir"
    elif [[ ! -d "$target_dir" ]]; then
        log_error "Target exists but is not a directory: $target_dir"
        return 1
    fi

    # Check if source directory is empty
    if [[ -z "$(ls -A "$source_dir" 2>/dev/null)" ]]; then
        log_warning "Source directory is empty: $source_dir"
        return 0
    fi

    local item_count=0
    local success_count=0

    # Iterate through all children in source directory
    for item in "$source_dir"/*; do
        # Handle case where glob doesn't match anything
        [[ -e "$item" ]] || continue

        local basename
        basename=$(basename "$item")
        local target_path="$target_dir/$basename"

        # Calculate relative path from target to source
        local rel_path
        rel_path=$(realpath --relative-to="$target_dir" "$item" 2>/dev/null || python3 -c "import os.path; print(os.path.relpath('$item', '$target_dir'))" 2>/dev/null)

        if [[ -z "$rel_path" ]]; then
            log_error "Failed to calculate relative path for: $item"
            continue
        fi

        # Create the symlink using ln -sfnv
        # -s: symbolic link
        # -f: force overwrite
        # -n: don't dereference existing symlinks to directories
        # -v: verbose
        if ln -sfnv "$rel_path" "$target_path" 2>/dev/null; then
            ((success_count++))
        else
            log_error "Failed to create symlink: $target_path -> $rel_path"
        fi

        ((item_count++))
    done

    log_ok "Created $success_count/$item_count symlinks in $target_dir"
    return 0
}

function share_dir() {
    # Make a directory tree writable by a group (default: dev).
    #
    # Usage: share_dir [--dry] <dir> [group]
    #
    # This runs sudo commands that change ownership and permissions on <dir>
    # (and possibly its ancestors), so every sudo command is printed BEFORE
    # anything executes. Use --dry to print that list without running it.
    #
    # Steps:
    #   1. chmod o+x on ancestors the current user cannot traverse
    #   2. chgrp -R the tree to the group (owners are left untouched)
    #   3. chmod -R g+rwX (capital X: exec on dirs only, files stay non-exec)
    #   4. setgid (g+s) on every directory so new files inherit the group
    #
    # Idempotent: safe to rerun. New files still depend on the creator's
    # umask; for umask-independent sharing use default ACLs:
    #   setfacl -R -m g:<group>:rwX <dir> && find <dir> -type d -exec setfacl -m d:g:<group>:rwx {} +

    local dry=0
    local positional=()
    local arg
    for arg in "$@"; do
        case "$arg" in
        --dry | -n)
            dry=1
            ;;
        -h | --help)
            echo "Usage: share_dir [--dry] <dir> [group]"
            echo "Share a directory tree with a group (default: dev)."
            echo "Prints every sudo command before running it; --dry only prints."
            return 0
            ;;
        --*)
            log_error "Unknown option: $arg"
            log_error "Usage: share_dir [--dry] <dir> [group]"
            return 1
            ;;
        *)
            positional+=("$arg")
            ;;
        esac
    done

    if [[ ${#positional[@]} -lt 1 || ${#positional[@]} -gt 2 ]]; then
        log_error "Usage: share_dir [--dry] <dir> [group]"
        return 1
    fi

    local dir="${positional[0]}"
    local group="${positional[1]:-dev}"
    dir="${dir%/}"
    [[ -z "$dir" ]] && dir="/"

    # Prefix relative paths with PWD so the ancestor walk starts from root
    [[ "$dir" != /* ]] && dir="$PWD/$dir"

    if [[ "$dir" == "/" ]]; then
        log_error "Refusing to share the filesystem root"
        return 1
    fi

    # Check the group exists (Linux: getent, macOS: dscl)
    if [[ "$(uname)" == "Darwin" ]]; then
        dscl . -read "/Groups/$group" >/dev/null 2>&1 || {
            log_error "Group does not exist: $group"
            return 1
        }
    else
        getent group "$group" >/dev/null || {
            log_error "Group does not exist: $group"
            return 1
        }
    fi

    # Detect ancestors the current user cannot traverse (e.g. a home dir
    # missing o+x). -x is tested as the invoking user, so already-passable
    # parents are left alone. Read-only, so --dry sees the same plan.
    # NOTE: this walk must run BEFORE checking -d "$dir", and components
    # below an inaccessible ancestor cannot be stat'ed (hence the soft
    # existence check afterwards).
    local need_x=()
    local part path=""
    local IFS="/"
    for part in $dir; do
        [[ -z "$part" ]] && continue
        path="$path/$part"
        [[ -d "$path" && ! -x "$path" ]] && need_x+=("$path")
        [[ -d "$path" ]] || break
    done
    unset IFS

    if [[ ! -d "$dir" ]]; then
        if [[ ${#need_x[@]} -eq 0 ]]; then
            log_error "Not a directory: $dir"
            return 1
        fi
        # -d failed only because an ancestor blocks traversal; the target
        # is verified again after traverse is granted, before chgrp runs.
        log_warning "Cannot stat '$dir' yet (no traverse on ancestors) - proceeding, will verify"
    fi

    # Build the full sudo command list up front so it can be shown before
    # anything runs
    local plan=()
    for path in "${need_x[@]}"; do
        plan+=("chmod o+x '$path'")
    done
    plan+=("chgrp -R '$group' '$dir'")
    plan+=("chmod -R g+rwX '$dir'")
    plan+=("find '$dir' -type d -exec chmod g+s {} +")

    if ((dry)); then
        log_info "Dry run: no changes will be made. These commands would run with sudo:"
    else
        log_warning "About to run ${#plan[@]} command(s) with sudo on: $dir"
    fi
    local cmd
    for cmd in "${plan[@]}"; do
        echo "    sudo $cmd"
    done

    # Warn if this shell's umask strips group-write from newly created files
    if (( $(umask) & 020 )); then
        log_warning "Current umask ($(umask)) blocks group write; run 'umask 0002' or use setfacl default ACLs"
    fi

    if ((dry)); then
        log_ok "Dry run complete: nothing was executed"
        return 0
    fi

    for path in "${need_x[@]}"; do
        sudo chmod o+x "$path" || {
            log_error "Failed to grant traverse on: $path"
            return 1
        }
        log_warning "Granted traverse (o+x) on: $path"
    done

    # Re-verify now that traverse is granted; fails here BEFORE chgrp -R
    # if the target truly does not exist
    if [[ ! -d "$dir" ]]; then
        log_error "Not a directory: $dir"
        return 1
    fi

    sudo chgrp -R "$group" "$dir" || {
        log_error "chgrp failed for: $dir"
        return 1
    }
    sudo chmod -R g+rwX "$dir" || {
        log_error "chmod g+rwX failed for: $dir"
        return 1
    }
    sudo find "$dir" -type d -exec chmod g+s {} + || {
        log_error "setgid (g+s) failed for: $dir"
        return 1
    }

    log_ok "Shared" "$dir" "with group '$group':" "$(ls -ld "$dir")"
}

function merge_cat() {
    if [[ $# -eq 0 ]]; then
        log_error "Usage: merge_cat file1 file2 ... > output.md"
        return 1
    fi

    local first=1
    for file in "$@"; do
        if [[ ! -f "$file" ]]; then
            log_error "File not found: $file"
            return 1
        fi

        if [[ $first -eq 0 ]]; then
			printf "\n--------------------------------------------------------------"
			printf "\n--------------------------------------------------------------"
			printf "\n--------------------------------------------------------------"
            printf "\n\n"
        fi
        first=0

        cat "$file"
    done
}

# Export public API functions
export -f get_md5sum_short archive convert_rclonelinks ln_tree merge_cat share_dir

# Export internal helpers (needed by public functions in subshells)
export -f convert_single_rclonelink
