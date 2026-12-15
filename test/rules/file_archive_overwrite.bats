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

# --- file_archive_overwrite: accumulation in GROUP_ARCHIVE_FILES ---

@test "FA1: file_archive_overwrite accumulates paths in GROUP_ARCHIVE_FILES" {
    make_file_retained "$SRC/a.txt" "A"
    make_file_retained "$SRC/b.txt" "B"
    file_archive_overwrite "$SRC/a.txt"
    file_archive_overwrite "$SRC/b.txt"
    assert_equal "${#GROUP_ARCHIVE_FILES[@]}" 2
    assert_equal "${GROUP_ARCHIVE_FILES[0]}" "$SRC/a.txt"
    assert_equal "${GROUP_ARCHIVE_FILES[1]}" "$SRC/b.txt"
}

@test "FA2: file_archive_overwrite returns 0" {
    make_file_retained "$SRC/a.txt" "A"
    local st=0
    file_archive_overwrite "$SRC/a.txt" || st=$?
    assert_equal "$st" 0
    assert_equal "${#GROUP_ARCHIVE_FILES[@]}" 1
}

# --- _pack_files_list: archive is created, contains all accessible files ---

@test "FA3: _pack_files_list creates an archive with all files" {
    make_file_retained "$SRC/a.txt" "A"
    make_file_retained "$SRC/b.txt" "B"
    local archive="$DST/files.tar.gz"
    GROUP_ARCHIVE_FILES=("$SRC/a.txt" "$SRC/b.txt")
    run _pack_files_list "$archive" "file_archive_overwrite" "$TST_DEF_GRP_SPARSE" "${GROUP_ARCHIVE_FILES[@]}"
    assert_success
    assert_file_exists "$archive"
    assert_archive_contains "$archive" "a.txt"
    assert_archive_contains "$archive" "b.txt"
}

@test "FA4: _pack_files_list with an empty list does not create an archive and returns 0" {
    local archive="$DST/files.tar.gz"
    run _pack_files_list "$archive" "file_archive_overwrite" "$TST_DEF_GRP_SPARSE"
    assert_success
    assert_file_not_exists "$archive"
}

@test "FA5: _pack_files_list is resilient to an unreadable file - archive is created, accessible files included" {
    make_file_retained "$SRC/a.txt" "A"
    make_file_retained "$SRC/b.txt" "B"
    make_unreadable_or_skip "$SRC/b.txt"
    local archive="$DST/files.tar.gz"
    GROUP_ARCHIVE_FILES=("$SRC/a.txt" "$SRC/b.txt")
    run _pack_files_list "$archive" "file_archive_overwrite" "$TST_DEF_GRP_SPARSE" "${GROUP_ARCHIVE_FILES[@]}"
    assert_success
    assert_file_exists "$archive"
    assert_archive_contains "$archive" "a.txt"
    # b.txt is unreadable (tar --ignore-failed-read will skip it)
    refute_archive_contains "$archive" "b.txt"
}
