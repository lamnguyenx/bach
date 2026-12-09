#!/bin/bash
# Tests git_copy_clean: ignored files stay behind, tracked and
# untracked-not-ignored files (and symlinks) come along, submodules get their
# own .gitignore applied, and -g produces a clean working checkout.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/bach/init.sh
source "$SCRIPT_DIR/../lib/bach/init.sh"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

fail() {
    echo "❌ $*"
    exit 1
}

pass() {
    echo "   ✅ $*"
}

make_repo() {
    git init -q "$1"
    git -C "$1" config user.email test@example.com
    git -C "$1" config user.name test
}

# -----------------------------------
#            fixtures
# -----------------------------------

src="$workdir/src"
sub="$workdir/sub-src"
nested_sub="$workdir/nested-src"
nested_path='vendor/sub/deps/nested module'
nested_file=$'tracked\nfile.txt'
make_repo "$src"
make_repo "$sub"
make_repo "$nested_sub"

printf 'nested\n' >"$nested_sub/$nested_file"
printf '*.log\n' >"$nested_sub/.gitignore"
git -C "$nested_sub" add -A
git -C "$nested_sub" commit -qm "nested init"

printf 'sub-ignored/\n*.log\n' >"$sub/.gitignore"
printf 'sub\n' >"$sub/sub.txt"
mkdir -p "$sub/sub-ignored"
printf 'junk\n' >"$sub/sub-ignored/blob.bin"
git -C "$sub" add -A
git -C "$sub" commit -qm "sub init"
git -C "$sub" -c protocol.file.allow=always submodule add -q "$nested_sub" 'deps/nested module'
git -C "$sub" commit -qm "add nested submodule"

printf 'ignored_dir/\n*.log\n' >"$src/.gitignore"
mkdir -p "$src/src" "$src/ignored_dir" "$src/nested"
printf 'hello\n' >"$src/README.md"
printf 'code\n' >"$src/src/app.sh"
printf 'junk\n' >"$src/ignored_dir/big.bin"
printf 'log\n' >"$src/nested/run.log"
ln -s README.md "$src/link-to-readme"
git -C "$src" add .gitignore README.md src link-to-readme
git -C "$src" commit -qm "init"

git -C "$src" -c protocol.file.allow=always submodule add -q "$sub" vendor/sub
git -C "$src" commit -qm "add submodule"
git -C "$src" -c protocol.file.allow=always submodule update -q --init --recursive
mkdir -p "$src/vendor/sub/sub-ignored"
printf 'junk\n' >"$src/vendor/sub/sub-ignored/blob.bin"
printf 'junk\n' >"$src/$nested_path/ignored.log"

# -----------------------------------
#            tests
# -----------------------------------

echo "1. Testing usage..."
if git_copy_clean >/dev/null 2>&1; then
    fail "git_copy_clean with no arguments should fail"
fi
if ! git_copy_clean --help | grep -q "USAGE:"; then
    fail "--help should print usage"
fi
pass "usage and --help"

echo "2. Testing copy without .git..."
dst="$workdir/dst"
git_copy_clean "$src" "$dst" >/dev/null 2>&1 || fail "git_copy_clean failed"

[ -f "$dst/README.md" ] || fail "tracked file missing"
[ -f "$dst/src/app.sh" ] || fail "tracked file in subdir missing"
[ -L "$dst/link-to-readme" ] || fail "symlink not preserved as a symlink"
[ ! -e "$dst/ignored_dir" ] || fail "ignored directory was copied"
[ ! -e "$dst/nested/run.log" ] || fail "ignored file was copied"
[ ! -e "$dst/.git" ] || fail ".git copied without --with-git"
pass "tracked files in, ignored files out"

echo "3. Testing submodule contents..."
[ -f "$dst/vendor/sub/sub.txt" ] || fail "submodule tracked file missing"
[ -f "$dst/vendor/sub/.gitignore" ] || fail "submodule .gitignore missing"
[ ! -e "$dst/vendor/sub/sub-ignored" ] || fail "submodule ignored dir was copied"
[ -f "$dst/$nested_path/$nested_file" ] || fail "nested submodule file missing"
[ ! -e "$dst/$nested_path/ignored.log" ] || fail "nested submodule ignored file was copied"
pass "submodule files copied, its own ignores respected"

echo "4. Testing --with-git..."
printf 'untracked but visible\n' >"$src/NOTES.md"
git -C "$src" add NOTES.md
git -C "$src" commit -qm "notes"

dst_git="$workdir/dst-git"
git_copy_clean -g "$src" "$dst_git" >/dev/null 2>&1 || fail "git_copy_clean -g failed"

[ -f "$dst_git/NOTES.md" ] || fail "file from the latest commit missing"
[ -f "$dst_git/.git/HEAD" ] || fail ".git not copied"
[ -f "$dst_git/vendor/sub/.git" ] || fail "submodule .git gitfile not copied"
[ "$(git -C "$dst_git" rev-parse HEAD)" = "$(git -C "$src" rev-parse HEAD)" ] || fail "HEAD differs"
[ -z "$(git -C "$dst_git" status --porcelain)" ] || fail "copy has a dirty status"
pass "working checkout with clean status"

echo "5. Testing non-empty destination..."
printf 'old contents\n' >"$dst/README.md"
printf 'local only\n' >"$dst/keep.txt"
git_copy_clean "$src" "$dst" >/dev/null 2>&1 || fail "copy into existing destination failed"
cmp -s "$src/README.md" "$dst/README.md" || fail "matching destination file was not updated"
[ -f "$dst/keep.txt" ] || fail "destination-only file was removed"
pass "merges into existing local destination"

echo "6. Testing destination inside source..."
if git_copy_clean "$src" "$src/clean" >/dev/null 2>&1; then
    fail "should refuse a destination inside the source"
fi
pass "refuses destination inside source"

echo "7. Testing remote destinations..."
fakebin="$workdir/fakebin"
mkdir -p "$fakebin"
cat >"$fakebin/ssh" <<'EOF'
#!/bin/bash
forwardings_cleared=0
port=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o)
            [ "$2" = ClearAllForwardings=yes ] || exit 255
            forwardings_cleared=1
            shift 2
            ;;
        -p)
            port="$2"
            shift 2
            ;;
        -*)
            exit 255
            ;;
        *)
            break
            ;;
    esac
done
[ "$forwardings_cleared" -eq 1 ] || exit 255
[ "$port" = "${EXPECTED_SSH_PORT:-}" ] || exit 255
[ "$1" = testhost ] || exit 255
printf 'ssh\n' >>"$SSH_CALL_LOG"
shift
exec bash -c "$*"
EOF
chmod +x "$fakebin/ssh"
export PATH="$fakebin:$PATH"
export SSH_CALL_LOG="$workdir/ssh-calls"

remote_root="$workdir/remote"
mkdir -p "$remote_root"

remote_dst="$remote_root/proj"
remote_output="$workdir/remote-output"
git_copy_clean "$src" "testhost:$remote_dst" >"$remote_output" 2>&1 || fail "remote copy failed"
grep -Eq '[0-9]+%[[:space:]]+' "$remote_output" || fail "remote copy did not show progress by default"
[ -f "$remote_dst/README.md" ] || fail "remote tracked file missing"
[ ! -e "$remote_dst/ignored_dir" ] || fail "remote ignored directory was copied"
[ -f "$remote_dst/vendor/sub/sub.txt" ] || fail "remote submodule file missing"
[ ! -e "$remote_dst/vendor/sub/sub-ignored" ] || fail "remote submodule ignored dir was copied"
[ -f "$remote_dst/$nested_path/$nested_file" ] || fail "remote nested submodule file missing"
[ "$(wc -l <"$SSH_CALL_LOG")" -eq 1 ] || fail "remote copy should invoke SSH once"
pass "remote checkout and submodules copy over one SSH session"

remote_git="$remote_root/proj-git"
: >"$SSH_CALL_LOG"
git_copy_clean -g "$src" "testhost:$remote_git" >/dev/null 2>&1 || fail "remote --with-git failed"
[ -f "$remote_git/.git/HEAD" ] || fail "remote .git not copied"
[ -f "$remote_git/vendor/sub/.git" ] || fail "remote submodule .git not copied"
[ "$(git -C "$remote_git" rev-parse HEAD)" = "$(git -C "$src" rev-parse HEAD)" ] || fail "remote HEAD differs"
[ -z "$(git -C "$remote_git" status --porcelain)" ] || fail "remote copy has a dirty status"
[ "$(git -C "$remote_git/$nested_path" rev-parse HEAD)" = "$(git -C "$src/$nested_path" rev-parse HEAD)" ] || fail "remote nested HEAD differs"
[ "$(wc -l <"$SSH_CALL_LOG")" -eq 1 ] || fail "remote --with-git should invoke SSH once"
pass "remote --with-git uses one SSH session"

: >"$SSH_CALL_LOG"
printf 'old contents\n' >"$remote_dst/README.md"
printf 'remote only\n' >"$remote_dst/keep.txt"
git_copy_clean "$src" "testhost:$remote_dst" >/dev/null 2>&1 || fail "copy into existing remote destination failed"
cmp -s "$src/README.md" "$remote_dst/README.md" || fail "matching remote file was not updated"
[ -f "$remote_dst/keep.txt" ] || fail "remote-only file was removed"
[ "$(wc -l <"$SSH_CALL_LOG")" -eq 1 ] || fail "remote merge should invoke SSH once"
pass "merges into existing remote destination over one SSH session"

remote_url="$remote_root/proj-url"
git_copy_clean --force "$src" "ssh://testhost$remote_url" >/dev/null 2>&1 || fail "ssh:// copy with legacy --force failed"
[ -f "$remote_url/README.md" ] || fail "ssh:// tracked file missing"
[ -f "$remote_url/vendor/sub/sub.txt" ] || fail "ssh:// submodule file missing"
pass "ssh:// destination"

remote_port="$remote_root/proj-port"
EXPECTED_SSH_PORT=2222 git_copy_clean "$src" "ssh://testhost:2222$remote_port" >/dev/null 2>&1 || fail "ssh:// port copy failed"
[ -f "$remote_port/README.md" ] || fail "ssh:// port tracked file missing"
pass "ssh:// destination with port"

remote_space="$remote_root/proj space"
git_copy_clean "$src" "testhost:$remote_space" >/dev/null 2>&1 || fail "remote path with spaces failed"
[ -f "$remote_space/README.md" ] || fail "remote path with spaces missing file"
pass "quotes remote paths"

remote_filtered="$remote_root/proj-filtered"
git_copy_clean "$src" "testhost:$remote_filtered" --exclude "$nested_path/***" --stats >"$remote_output" 2>&1 || fail "trailing rsync options failed"
[ -f "$remote_filtered/vendor/sub/sub.txt" ] || fail "trailing exclude skipped an unrelated file"
[ ! -e "$remote_filtered/$nested_path" ] || fail "trailing exclude was not applied"
grep -q 'Total file size:' "$remote_output" || fail "trailing --stats did not show transfer statistics"
pass "forwards trailing rsync options"

if git_copy_clean "$src" "testhost:" >/dev/null 2>&1; then
    fail "empty remote path should be refused"
fi
pass "refuses invalid remote destination"

echo ""
echo "✅ All git_copy_clean tests passed"
