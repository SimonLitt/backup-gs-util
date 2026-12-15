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

@test "F1: new file is copied" {
    make_file_retained "$SRC/a.txt" "A"
    run file_copy_overwrite "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "A"
}

@test "F2: file is updated" {
    make_file_retained "$SRC/a.txt" "NEW"
    make_file_retained "$DST/a.txt" "OLD"
    make_older_than_src "$SRC/a.txt" "$DST/a.txt"
    run file_copy_overwrite "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "NEW"
}

@test "F3: identical file is not changed" {
    make_file_retained "$SRC/a.txt" "SAME"
    make_file_retained "$DST/a.txt" "SAME"
    run file_copy_overwrite "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "SAME"
}
