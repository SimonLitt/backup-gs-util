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

@test "A1: archive is created" {
    make_file_retained "$SRC/src/a.txt" "A"
    run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_archive_contains "$DST/src.tar.gz" "a.txt"
}

@test "A2: archive is overwritten" {
    make_file_retained "$SRC/src/a.txt" "A"
    run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_archive_contains "$DST/src.tar.gz" "a.txt"

    rm -f "$SRC/src/a.txt"
    make_file_retained "$SRC/src/b.txt" "B"
    run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_archive_contains "$DST/src.tar.gz" "b.txt"
    refute_archive_contains "$DST/src.tar.gz" "a.txt"
}

@test "A3: GLOBAL_EXCLUDES are applied" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$SRC/src/b.tmp" "TMP"
    local excludes=("*.tmp")
    run dir_archive_overwrite "$SRC/src" "$DST" excludes $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_archive_contains "$DST/src.tar.gz" "a.txt"
    refute_archive_contains "$DST/src.tar.gz" "b.tmp"
}

@test "A4: unreadable file inside directory - archive is created, accessible files included, status=0" {
    make_file_retained "$SRC/src/a.txt" "A"
    make_file_retained "$SRC/src/b.txt" "B"
    make_unreadable_or_skip "$SRC/src/b.txt"
    run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
    assert_success
    assert_file_exists "$DST/src.tar.gz"
    assert_archive_contains "$DST/src.tar.gz" "a.txt"
    # b.txt is unreadable (tar --ignore-failed-read will skip it)
    refute_archive_contains "$DST/src.tar.gz" "b.txt"
}

@test "A5: dir_archive_overwrite preserves hard links (hard links always enabled)" {
  make_dir "$SRC/src/sub"
  make_file_retained "$SRC/src/sub/a.txt" "HL"
  make_hard_link_retained "$SRC/src/sub/a.txt" "$SRC/src/sub/b.txt"
  assert_hard_linked "$SRC/src/sub/a.txt" "$SRC/src/sub/b.txt"

  run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $TST_DEF_GRP_SPARSE $TST_DEF_GRP_HARD_LINKS
  assert_success
  assert_file_exists "$DST/src.tar.gz"

  local extract_dir="$DST/extract"
  mkdir -p "$extract_dir"
  tar xzf "$DST/src.tar.gz" -C "$extract_dir"

  assert_hard_linked "$extract_dir/src/sub/a.txt" "$extract_dir/src/sub/b.txt"
}

@test "A6: dir_archive_overwrite with grp_sparse=1 preserves sparse files" {
  make_dir "$SRC/src/sub"
  local src_sparse="$SRC/src/sub/sparse.bin"
  make_sparse_file_retained "$src_sparse" "1M"

  if (( $(file_alloc_bytes "$src_sparse") >= $(file_size_bytes "$src_sparse") )); then
    skip "Filesystem does not support sparse files: $src_sparse"
  fi

  local -i grp_sparse=1
  run dir_archive_overwrite "$SRC/src" "$DST" TST_DEF_EXCLUDES $grp_sparse $TST_DEF_GRP_HARD_LINKS
  assert_success
  assert_file_exists "$DST/src.tar.gz"

  local extract_dir="$DST/extract"
  mkdir -p "$extract_dir"
  tar xzf "$DST/src.tar.gz" -C "$extract_dir"

  assert_file_sparse "$extract_dir/src/sub/sparse.bin"
}
