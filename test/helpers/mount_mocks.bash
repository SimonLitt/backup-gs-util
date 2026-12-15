#!/usr/bin/env bash
# Mock versions of mount, mountpoint, and umount for testing mount_points().
# Behavior is controlled by environment variables:
#   MOCK_MOUNTPOINT_RC         - default return code for mountpoint (1)
#   MOCK_MOUNTPOINT_RC_<base>  - return code for mountpoint for a specific basename (overrides the default)
#   MOCK_MOUNT_RC              - return code for mount (0)
#   MOCK_UMOUNT_RC             - return code for umount (0)
#   MOCK_LOG                   - file to log calls to/home/_simon/_prg/python/

setup_mount_mocks() {
    local bin_dir="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin_dir"

    export MOCK_LOG="$BATS_TEST_TMPDIR/mock.log"
    : > "$MOCK_LOG"

    export MOCK_MOUNTPOINT_RC="${MOCK_MOUNTPOINT_RC:-1}"
    export MOCK_MOUNT_RC="${MOCK_MOUNT_RC:-0}"
    export MOCK_UMOUNT_RC="${MOCK_UMOUNT_RC:-0}"

    cat > "$bin_dir/mountpoint" <<'EOF'
#!/usr/bin/env bash
echo "mountpoint $*" >> "$MOCK_LOG"
arg="${@: -1}"
base="$(basename "$arg")"
var="MOCK_MOUNTPOINT_RC_${base}"
if [[ -n "${!var:-}" ]]; then
    exit "${!var}"
fi
exit "${MOCK_MOUNTPOINT_RC:-1}"
EOF

    cat > "$bin_dir/mount" <<'EOF'
#!/usr/bin/env bash
echo "mount $*" >> "$MOCK_LOG"
exit "${MOCK_MOUNT_RC:-0}"
EOF

    cat > "$bin_dir/umount" <<'EOF'
#!/usr/bin/env bash
echo "umount $*" >> "$MOCK_LOG"
exit "${MOCK_UMOUNT_RC:-0}"
EOF

    chmod +x "$bin_dir"/*
    export PATH="$bin_dir:$PATH"
    return 0
}

# Predicate: the log contains a substring.
mock_called() {
    grep -qF "$1" "$MOCK_LOG"
}

# Call assertions.
assert_mock_called() {
    if ! mock_called "$1"; then
        printf 'expected mock call: %s\n' "$1" >&2
        printf -- '--- mock log ---\n' >&2
        cat "$MOCK_LOG" >&2
        return 1
    fi
    return 0
}

assert_mock_not_called() {
    if mock_called "$1"; then
        printf 'unexpected mock call: %s\n' "$1" >&2
        printf -- '--- mock log ---\n' >&2
        cat "$MOCK_LOG" >&2
        return 1
    fi
    return 0
}

assert_mock_called_once() {
    local count
    count="$(grep -cF "$1" "$MOCK_LOG" || true)"
    if [[ "$count" -ne 1 ]]; then
        printf 'expected exactly one call: %s, got %s\n' "$1" "$count" >&2
        printf -- '--- mock log ---\n' >&2
        cat "$MOCK_LOG" >&2
        return 1
    fi
    return 0
}
