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

@test "FD1: new file without suffix" {
    make_file_retained "$SRC/a.txt" "A"
    run file_copy_duplicate "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "A"
    run ls "$DST"
    refute_output --partial "_${TIMESTAMP}"
}

@test "FD2: file changed - a duplicate is created and the reference is not updated" {
    make_file_retained "$SRC/a.txt" "NEW"
    make_file_retained "$DST/a.txt" "OLD"
    make_older_than_src "$SRC/a.txt" "$DST/a.txt"
    run file_copy_duplicate "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "NEW"
    assert_file_content "$(resolve_single_file "$DST/a.txt.$(get_older_date_str)_*.bak")" "OLD"
}

@test "FD3: identical file - no duplicate is created" {
    make_file_retained "$SRC/a.txt" "SAME"
    make_file_retained "$DST/a.txt" "SAME"
    run file_copy_duplicate "$SRC/a.txt" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/a.txt" "SAME"
    run ls "$DST"
    refute_output --partial "_${TIMESTAMP}"
}

@test "FD4: hidden file .bashrc -> .bashrc_<TS>" {
    make_file_retained "$SRC/.bashrc" "NEW"
    make_file_retained "$DST/.bashrc" "OLD"
    make_older_than_src "$SRC/.bashrc" "$DST/.bashrc"
    run file_copy_duplicate "$SRC/.bashrc" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/.bashrc" "NEW"
    assert_file_content "$(resolve_single_file "$DST/.bashrc.$(get_older_date_str)_*.bak")" "OLD"
}

@test "FD5: other complex names" {
    local file_names=(
        "a.tar.gz"
        "Aa.bB"
        "qqq.wwww.eee.rr.tt.Txt"
        "file.v1.2.txt"
        "ARCH.TAR.GZ"
        "scr.min.js"
    )
    local older_ts=".$(get_older_date_str)_*.bak"

    local -i idx=1
    for fname in "${file_names[@]}"; do
        make_file_retained "$SRC/$fname" "NEW$idx"
        make_file_retained "$DST/$fname" "OLD$idx"
        make_older_than_src "$SRC/$fname" "$DST/$fname"

        run file_copy_duplicate "$SRC/$fname" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
        ((idx++))
    done

    assert_success

    idx=1
    for fname in "${file_names[@]}"; do
        assert_file_content "$DST/$fname" "NEW$idx"
        assert_file_content "$(resolve_single_file "$DST/${fname}${older_ts}")" "OLD$idx"
        ((idx++))
    done
}
