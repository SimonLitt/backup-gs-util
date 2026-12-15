#!/usr/bin/env bash
# Common helper functions for bats tests of backup-gs-util.sh.

SRC=""
DST=""
OLDER_DATE="201910101430.00"
NEWEST_DATE="203001010202.00"
SCRIPT_UNDER_TEST=""
RETAINED_FILES=()

# Prepare an isolated environment for a single @test.
common_setup() {
    SRC="$BATS_TEST_TMPDIR/src"
    DST="$BATS_TEST_TMPDIR/dst"
    mkdir -p "$SRC" "$DST"

    TST_DEF_EXCLUDES=()
    TST_DEF_GRP_SPARSE=0
    TST_DEF_GRP_HARD_LINKS=0

    local helpers_dir project_root
    helpers_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    project_root="$(cd "$helpers_dir/../.." && pwd)"
    SCRIPT_UNDER_TEST="$project_root/src/backup-gs-util.sh"

    # shellcheck disable=SC1090
    source "$SCRIPT_UNDER_TEST"

    # Reset state after source (load_cfg was not called - variables are mutable).
    MOUNT_POINTS=()
    #GLOBAL_EXCLUDES=()
    AVAILABLE_GROUPS=()
    MOUNTED_BY_SCRIPT=()
    GROUP_ARCHIVE_FILES=()
    SELECTED_GROUPS=()
    SUCCESS_GROUPS=0
    EXIT_CODE=0
    WARNINGS_SEEN=0
    FINAL_MESSAGE=""



    # Modes: ACL disabled (tmpfs), dry-run disabled, quiet disabled.
    DRY_RUN_FLAG=0
    ACLS_MODE_FLAG=0
    QUIET_FLAG=0
    LOG_FILE=""
    LOG_FILE_READY=0
    LOG_LEVEL=$LL_WARN
    return 0
}

# Verify that files created via make_file_retained still exist
common_teardown() {
    local path
    for path in "${RETAINED_FILES[@]}"; do
        assert_file_exists "$path"
    done
    return 0
}

# Records created files for verification and calls the standard make_file
# Usage: make_file_retained "$path" "$content"
make_file_retained() {
    local path="$1"
    RETAINED_FILES+=("$path")
    make_file "$@"
}

# Create a file with content, creating parent directories if needed.
make_file() {
    local path="$1"
    local content="$2"
    mkdir -p "$(dirname "$path")"
    printf '%s' "$content" > "$path"
    return 0
}

make_dir() {
    mkdir -p "$1"
    return 0
}

# Set mtime (for rsync -u tests).
set_mtime() {
    touch -d "$2" "$1"
    return 0
}

# Assert: file exists and its content matches the expected value.
assert_file_content() {
    local path="$1"
    local expected="$2"
    assert_file_exists "$path"
    local actual
    actual="$(cat "$path")"
    assert_equal "$actual" "$expected"
}

# Assert: archive contains a member.
assert_archive_contains() {
    local archive="$1"
    local member="$2"
    assert_file_exists "$archive"
    run tar tzf "$archive"
    assert_success
    assert_output --partial "$member"
}

# Assert: archive does NOT contain a member.
refute_archive_contains() {
    local archive="$1"
    local member="$2"
    assert_file_exists "$archive"
    run tar tzf "$archive"
    assert_success
    refute_output --partial "$member"
}

get_older_date_str() {
    # Normalize to "YYYY-MM-DD HH:MM:SS" format
    local iso_date="${OLDER_DATE:0:4}-${OLDER_DATE:4:2}-${OLDER_DATE:6:2} ${OLDER_DATE:8:2}:${OLDER_DATE:10:2}:${OLDER_DATE:13:2}"
    command date -d "$iso_date" +"$TIME_TEMPLATE"
}

get_newest_date_str() {
    # Normalize to "YYYY-MM-DD HH:MM:SS" format
    local iso_date="${NEWEST_DATE:0:4}-${NEWEST_DATE:4:2}-${NEWEST_DATE:6:2} ${NEWEST_DATE:8:2}:${NEWEST_DATE:10:2}:${NEWEST_DATE:13:2}"
    command date -d "$iso_date" +"$TIME_TEMPLATE"
}

# Make dest "older" than source - so that rsync without -u/-I considers the source newer.
# Usage: make_older_than_src "$SRC/a.txt" "$DST/a.txt"
make_older_than_src() {
    local src="$1"
    local dst="$2"
    if [[ ! -e "$src" ]]; then
        printf 'make_older_than_src: source does not exist: %s\n' "$src" >&2
        return 1
    fi
    if [[ ! -e "$dst" ]]; then
        printf 'make_older_than_src: dest does not exist: %s\n' "$dst" >&2
        return 1
    fi
    touch -t "$OLDER_DATE" "$dst"
    touch -t "$NEWEST_DATE" "$src"
    return 0
}

# Make a file unreadable. If the test is run as root - skip
# (root ignores permissions, so testing --ignore-failed-read is meaningless).
make_unreadable_or_skip() {
    local path="$1"
    if (( EUID == 0 )); then
        skip "root ignores file permissions; test requires non-root"
    fi
    chmod 000 "$path"
    return 0
}


# Finds exactly one file matching the pattern and returns its path.
resolve_single_file() {
    local pattern="$1"
    local file_nullglob
    file_nullglob=$(shopt -p nullglob || true)
    shopt -s nullglob
    local matches=( $pattern )
    eval "$file_nullglob"
    if (( ${#matches[@]} != 1 )); then
        fail "Expected exactly 1 file matching '$pattern', found: ${#matches[@]}"
    fi

    printf '%s\n' "${matches[0]}"
}

# Create a sparse file.
# Usage: make_sparse_file "$path" ["$apparent_size" | "min"]
make_sparse_file() {
  local path="$1"
  local size="${2:-min}"
  local dir
  dir="$(dirname "$path")"

  mkdir -p "$dir"

  if [[ "$size" == "min" ]]; then
    size="$(stat -f -c '%s' "$dir" 2>/dev/null)"
    [[ "$size" =~ ^[0-9]+$ ]] || size=4096
    (( size >= 512 )) || size=4096
  fi

  truncate -s "$size" "$path"
}

make_sparse_file_retained() {
    local path="$1"
    RETAINED_FILES+=("$path")
    make_sparse_file "$@"
}

# Logical file size in bytes.
file_size_bytes() {
  stat -c '%s' "$1"
}

# Actually allocated bytes (st_blocks is always in 512-byte units).
file_alloc_bytes() {
  local blocks
  blocks="$(stat -c '%b' "$1")"
  printf '%s\n' "$(( blocks * 512 ))"
}

# "device:inode" identifier - for checking hard links.
file_inode_id() {
  stat -c '%d:%i' "$1"
}

# Internal helper to get both sizes in a single stat call.
_file_sizes() {
  local size blocks
  read -r size blocks < <(stat -c '%s %b' "$1")
  printf '%s %s\n' "$size" "$(( blocks * 512 ))"
}

# Assert: file is sparse (allocated less than logical size).
assert_file_sparse() {
  local path="$1"
  assert_file_exists "$path"
  local size alloc
  read -r size alloc < <(_file_sizes "$path")
  if (( alloc >= size )); then
    fail "Expected a sparse file '$path': size=${size}B, allocated=${alloc}B (no holes)"
  fi
}

# Assert: file is NOT sparse (allocated at least logical size).
refute_file_sparse() {
  local path="$1"
  assert_file_exists "$path"
  local size alloc
  read -r size alloc < <(_file_sizes "$path")
  if (( alloc < size )); then
    fail "Expected a NON-sparse file '$path': size=${size}B, allocated=${alloc}B (has a hole)"
  fi
}

# Internal helper for validating and retrieving a pair of identifiers.
_get_two_inode_ids() {
  local a="$1"
  local b="$2"
  assert_file_exists "$a"
  assert_file_exists "$b"
  printf '%s %s\n' "$(file_inode_id "$a")" "$(file_inode_id "$b")"
}

make_hard_link(){
    ln "$@"
}
make_hard_link_retained(){
    local ln_path="$2"
    RETAINED_FILES+=("$ln_path")
    make_hard_link "$@"
}

# Assert: two paths are hard links to the same inode.
assert_hard_linked() {
  local a="$1"
  local b="$2"
  local id_a id_b
  read -r id_a id_b < <(_get_two_inode_ids "$a" "$b")
  if [[ "$id_a" != "$id_b" ]]; then
    fail "Expected hard links: '$a' ($id_a) and '$b' ($id_b) - different inodes"
  fi
}

# Assert: two paths have different inodes (hard link NOT preserved).
refute_hard_linked() {
  local a="$1"
  local b="$2"
  local id_a id_b
  read -r id_a id_b < <(_get_two_inode_ids "$a" "$b")
  if [[ "$id_a" == "$id_b" ]]; then
    fail "Expected different files, but '$a' and '$b' share the same inode ($id_a)"
  fi
}

# Assert: byte-for-byte identical files.
assert_files_identical() {
  local a="$1"
  local b="$2"
  assert_file_exists "$a"
  assert_file_exists "$b"
  if ! cmp -s "$a" "$b"; then
    fail "Files differ: '$a' and '$b'"
  fi
}

# Assert: files differ in content.
refute_files_identical() {
  local a="$1"
  local b="$2"
  assert_file_exists "$a"
  assert_file_exists "$b"
  if cmp -s "$a" "$b"; then
    fail "Expected files to differ, but they are identical: '$a' and '$b'"
  fi
}
