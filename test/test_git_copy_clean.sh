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
make_repo "$src"
make_repo "$sub"

printf 'sub-ignored/\n*.log\n' >"$sub/.gitignore"
printf 'sub\n' >"$sub/sub.txt"
mkdir -p "$sub/sub-ignored"
printf 'junk\n' >"$sub/sub-ignored/blob.bin"
git -C "$sub" add -A
git -C "$sub" commit -qm "sub init"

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
mkdir -p "$src/vendor/sub/sub-ignored"
printf 'junk\n' >"$src/vendor/sub/sub-ignored/blob.bin"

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
if git_copy_clean "$src" "$dst_git" >/dev/null 2>&1; then
    fail "should refuse a non-empty destination without --force"
fi
pass "refuses non-empty destination"

echo "6. Testing destination inside source..."
if git_copy_clean "$src" "$src/clean" >/dev/null 2>&1; then
    fail "should refuse a destination inside the source"
fi
pass "refuses destination inside source"

echo "7. Testing remote destinations..."
real_rsync="$(command -v rsync)"
[ -n "$real_rsync" ] || fail "rsync not found"

fakebin="$workdir/fakebin"
mkdir -p "$fakebin"
cat >"$fakebin/ssh" <<'EOF'
#!/bin/bash
while [ $# -gt 0 ]; do
    case "$1" in
        -p)
            shift 2
            ;;
        -*)
            shift
            ;;
        *)
            break
            ;;
    esac
done
shift
exec bash -c "$*"
EOF
cat >"$fakebin/rsync" <<'EOF'
#!/bin/bash
if [ "$1" = "--help" ] || [ "$1" = "--version" ]; then
    exec "$REAL_RSYNC" "$@"
fi
args=("$@")
last=$((${#args[@]} - 1))
case "${args[$last]}" in
    testhost:*) args[$last]="${args[$last]#testhost:}" ;;
    ssh://testhost:2222*) args[$last]="${args[$last]#ssh://testhost:2222}" ;;
    ssh://testhost*) args[$last]="${args[$last]#ssh://testhost}" ;;
esac
exec "$REAL_RSYNC" "${args[@]}"
EOF
chmod +x "$fakebin/ssh" "$fakebin/rsync"
export REAL_RSYNC="$real_rsync"
export PATH="$fakebin:$PATH"

remote_root="$workdir/remote"
mkdir -p "$remote_root"

remote_dst="$remote_root/proj"
git_copy_clean "$src" "testhost:$remote_dst" >/dev/null 2>&1 || fail "remote copy failed"
[ -f "$remote_dst/README.md" ] || fail "remote tracked file missing"
[ ! -e "$remote_dst/ignored_dir" ] || fail "remote ignored directory was copied"
[ -f "$remote_dst/vendor/sub/sub.txt" ] || fail "remote submodule file missing"
[ ! -e "$remote_dst/vendor/sub/sub-ignored" ] || fail "remote submodule ignored dir was copied"
pass "remote scp-style destination"

remote_git="$remote_root/proj-git"
git_copy_clean -g "$src" "testhost:$remote_git" >/dev/null 2>&1 || fail "remote --with-git failed"
[ -f "$remote_git/.git/HEAD" ] || fail "remote .git not copied"
[ -f "$remote_git/vendor/sub/.git" ] || fail "remote submodule .git not copied"
[ "$(git -C "$remote_git" rev-parse HEAD)" = "$(git -C "$src" rev-parse HEAD)" ] || fail "remote HEAD differs"
[ -z "$(git -C "$remote_git" status --porcelain)" ] || fail "remote copy has a dirty status"
pass "remote --with-git"

if git_copy_clean "$src" "testhost:$remote_dst" >/dev/null 2>&1; then
    fail "remote non-empty destination should be refused"
fi
pass "refuses non-empty remote destination"

remote_url="$remote_root/proj-url"
git_copy_clean "$src" "ssh://testhost$remote_url" >/dev/null 2>&1 || fail "ssh:// copy failed"
[ -f "$remote_url/README.md" ] || fail "ssh:// tracked file missing"
[ -f "$remote_url/vendor/sub/sub.txt" ] || fail "ssh:// submodule file missing"
pass "ssh:// destination"

remote_port="$remote_root/proj-port"
git_copy_clean "$src" "ssh://testhost:2222$remote_port" >/dev/null 2>&1 || fail "ssh:// port copy failed"
[ -f "$remote_port/README.md" ] || fail "ssh:// port tracked file missing"
pass "ssh:// destination with port"

remote_space="$remote_root/proj space"
git_copy_clean "$src" "testhost:$remote_space" >/dev/null 2>&1 || fail "remote path with spaces failed"
[ -f "$remote_space/README.md" ] || fail "remote path with spaces missing file"
pass "quotes remote paths"

if git_copy_clean "$src" "testhost:" >/dev/null 2>&1; then
    fail "empty remote path should be refused"
fi
pass "refuses invalid remote destination"

echo ""
echo "✅ All git_copy_clean tests passed"
