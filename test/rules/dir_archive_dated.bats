#!/usr/bin/env bats

bats_load_library bats-support
bats_load_library bats-assert
bats_load_library bats-file
load '../helpers/common'

setup() {
    common_setup
}

teardown() {
    common_teardown
}

@test "AD1: archive with timestamp is being created" {
    make_file_retained "$SRC/src/a.txt" "A"
    run dir_archive_dated "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_exists "$DST/src_${TIMESTAMP}.tar.gz"
    assert_archive_contains "$DST/src_${TIMESTAMP}.tar.gz" "a.txt"
}

@test "AD2: global excludes are applied" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$SRC/src/b.tmp" "TMP"
    local excludes=("*.tmp")
    run dir_archive_dated "$SRC/src" "$DST" excludes $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_archive_contains "$DST/src_${TIMESTAMP}.tar.gz" "a.txt"
    refute_archive_contains "$DST/src_${TIMESTAMP}.tar.gz" "b.tmp"
}
