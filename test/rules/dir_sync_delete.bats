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

@test "D1: new file appears in dest" {
    make_file_retained "$SRC/src/a.txt" "A"
    run dir_sync_delete "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "A"
}

@test "D2: existing file is updated" {
    make_file_retained "$SRC/src/a.txt" "NEW"
    make_file_retained "$DST/src/a.txt" "OLD"
    make_older_than_src "$SRC/src/a.txt" "$DST/src/a.txt"
    run dir_sync_delete "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "NEW"
}

@test "D3: extra file in dest is deleted" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$DST/src/a.txt" "A"
    make_file_retained "$DST/src/b.txt" "B"
    run dir_sync_delete "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_exists "$DST/src/a.txt"
    assert_file_not_exists "$DST/src/b.txt"
}

@test "D4: empty source - dest is cleaned, directory is preserved" {
    make_dir "$SRC/src"
    make_file_retained "$DST/src/a.txt" "A"
    run dir_sync_delete "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_not_exists "$DST/src/a.txt"
    assert_dir_exists "$DST/src"
}

@test "D5: GLOBAL_EXCLUDES are applied" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$SRC/src/b.tmp" "TMP"
    local excludes=("*.tmp")
    run dir_sync_delete "$SRC/src" "$DST" excludes $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_exists "$DST/src/a.txt"
    assert_file_not_exists "$DST/src/b.tmp"
}
