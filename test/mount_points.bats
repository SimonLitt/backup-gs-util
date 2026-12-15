#!/usr/bin/env bats

bats_load_library bats-support
bats_load_library bats-assert
load 'helpers/common'
load 'helpers/mount_mocks'

setup() {
    common_setup
    setup_mount_mocks
}

@test "M1: MOUNT_POINTS is empty - mount is not called" {
    MOUNT_POINTS=()
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_not_called "mount "
    assert_mock_not_called "mountpoint"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 0
}

@test "M2: mount point is already mounted - mount is not called" {
    local mp="$BATS_TEST_TMPDIR/mnt"
    mkdir -p "$mp"
    MOUNT_POINTS=("$mp")
    export MOCK_MOUNTPOINT_RC=0
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_not_called "mount $mp"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 0
}

@test "M3: not mounted, mount succeeds" {
    local mp="$BATS_TEST_TMPDIR/mnt"
    mkdir -p "$mp"
    MOUNT_POINTS=("$mp")
    export MOCK_MOUNTPOINT_RC=1
    export MOCK_MOUNT_RC=0
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_called_once "mount $mp"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 1
    assert_equal "${MOUNTED_BY_SCRIPT[0]}" "$mp"
}

@test "M4: mount returned an error - mount_points returned 1" {
    local mp="$BATS_TEST_TMPDIR/mnt"
    mkdir -p "$mp"
    MOUNT_POINTS=("$mp")
    export MOCK_MOUNTPOINT_RC=1
    export MOCK_MOUNT_RC=1
    local st=0
    mount_points || st=$?
    assert_equal "$st" 1
    assert_mock_called "mount $mp"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 0
}

@test "M5: dry-run, mount point is not mounted - mount is not called" {
    local mp="$BATS_TEST_TMPDIR/mnt"
    mkdir -p "$mp"
    MOUNT_POINTS=("$mp")
    DRY_RUN_FLAG=1
    export MOCK_MOUNTPOINT_RC=1
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_not_called "mount $mp"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 0
}

@test "M6: dry-run, mount point is already mounted - mount is not called" {
    local mp="$BATS_TEST_TMPDIR/mnt"
    mkdir -p "$mp"
    MOUNT_POINTS=("$mp")
    DRY_RUN_FLAG=1
    export MOCK_MOUNTPOINT_RC=0
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_not_called "mount $mp"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 0
}

@test "M7: multiple mount points, all succeed - order preserved" {
    local mp1="$BATS_TEST_TMPDIR/mnt1"
    local mp2="$BATS_TEST_TMPDIR/mnt2"
    local mp3="$BATS_TEST_TMPDIR/mnt3"
    mkdir -p "$mp1" "$mp2" "$mp3"
    MOUNT_POINTS=("$mp1" "$mp2" "$mp3")
    export MOCK_MOUNTPOINT_RC=1
    export MOCK_MOUNT_RC=0
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_called_once "mount $mp1"
    assert_mock_called_once "mount $mp2"
    assert_mock_called_once "mount $mp3"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 3
    assert_equal "${MOUNTED_BY_SCRIPT[0]}" "$mp1"
    assert_equal "${MOUNTED_BY_SCRIPT[1]}" "$mp2"
    assert_equal "${MOUNTED_BY_SCRIPT[2]}" "$mp3"
}

@test "M8: multiple mount points, the second is already mounted" {
    local mp1="$BATS_TEST_TMPDIR/mnt1"
    local mp2="$BATS_TEST_TMPDIR/mnt2"
    mkdir -p "$mp1" "$mp2"
    MOUNT_POINTS=("$mp1" "$mp2")
    export MOCK_MOUNTPOINT_RC=1
    export MOCK_MOUNTPOINT_RC_mnt1=1
    export MOCK_MOUNTPOINT_RC_mnt2=0
    export MOCK_MOUNT_RC=0
    local st=0
    mount_points || st=$?
    assert_equal "$st" 0
    assert_mock_called "mount $mp1"
    assert_mock_not_called "mount $mp2"
    assert_equal "${#MOUNTED_BY_SCRIPT[@]}" 1
    assert_equal "${MOUNTED_BY_SCRIPT[0]}" "$mp1"
}
