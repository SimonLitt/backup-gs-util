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

@test "U1: new file appears in dest" {
    make_file_retained "$SRC/src/a.txt" "A"
    run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "A"
}

@test "U2: source is newer - file is updated" {
    make_file_retained "$SRC/src/a.txt" "NEW"
    set_mtime "$SRC/src/a.txt" "2030-01-01 00:00:00"
    make_file_retained "$DST/src/a.txt" "OLD"
    set_mtime "$DST/src/a.txt" "2020-01-01 00:00:00"
    run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "NEW"
}

@test "U3: source is older - file is not updated" {
    make_file_retained "$SRC/src/a.txt" "OLD"
    set_mtime "$SRC/src/a.txt" "2020-01-01 00:00:00"
    make_file_retained "$DST/src/a.txt" "NEW"
    set_mtime "$DST/src/a.txt" "2030-01-01 00:00:00"
    run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "NEW"
}

@test "U4: extra file in dest remains (no --delete)" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$DST/src/a.txt" "A"
    make_file_retained "$DST/src/b.txt" "B"
    run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_content "$DST/src/a.txt" "A"
    assert_file_content "$DST/src/b.txt" "B"
}

@test "U5: GLOBAL_EXCLUDES are applied" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$SRC/src/b.tmp" "TMP"
    local excludes=("*.tmp")
    run dir_sync_update "$SRC/src" "$DST" excludes $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_exists "$DST/src/a.txt"
    assert_file_not_exists "$DST/src/b.tmp"
}

@test "U6: grp_sparse=1 - rsync -S transfers the hole (dest is sparse)" {
local DST="/home/_simon/_prg/bash/bckup-gs-util/tmp/dest/"
  local -i grp_sparse=1
  make_sparse_file_retained "$SRC/src/sub/sparse.bin" "1M"

  # If the filesystem does not support holes (e.g., tmpfs without settings or an old FS) - skip the test.
  if (( $(file_alloc_bytes "$SRC/src/sub/sparse.bin") >= $(file_size_bytes "$SRC/src/sub/sparse.bin") )); then
    skip "Filesystem does not support sparse files"
  fi

  run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $grp_sparse $TST_DEF_GRP_HARD_LINKS
  assert_success

  assert_files_identical "$SRC/src/sub/sparse.bin" "$DST/src/sub/sparse.bin"
  assert_file_sparse "$DST/src/sub/sparse.bin"
}

@test "U7: grp_hard_links=1 - rsync -H preserves the hard link" {
local DST="/home/_simon/_prg/bash/bckup-gs-util/tmp/dest/"
  local -i grp_hard_links=1
  make_file_retained "$SRC/src/sub/a.txt" "HL"
  make_hard_link_retained "$SRC/src/sub/a.txt" "$SRC/src/sub/b.txt"

  run dir_sync_update "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $grp_hard_links
  assert_success

  assert_file_content "$DST/src/sub/a.txt" "HL"
  assert_file_content "$DST/src/sub/b.txt" "HL"
  assert_hard_linked "$DST/src/sub/a.txt" "$DST/src/sub/b.txt"
}
