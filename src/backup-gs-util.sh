#!/usr/bin/env bash
#
# Automatic backup script for cron and manual execution.
#
# Copyright (C) 2026 Simon Litt <coding@1itt.net>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, version 3 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://gnu.org>.
#
# Usage:
#   ./backup-gs-util.sh [--group=g1] [--group=g2] [--log-level=info|warn|error] [--log=none|std|file] [--log-file=/path/to/file.log]
#

set -uo pipefail

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

declare -rg APP_NAME="backup-gs-util"       # original script name

# ==============================================================================
# SYSTEM VARIABLES AND DEFAULTS
# ==============================================================================
# --- Main system --------------------------------------------------------------
declare -rgi EC_SUCCESS=0                   # Exit code success
declare -rgi EC_WARNING=1                   # Exit code partial success (warnings/not all elements)
declare -rgi EC_CFG_WARN=2                  # Exit code error
declare -rgi EC_ERROR=3                     # Exit code error
declare -rgi EC_CFG_ERR=4                   # Exit code error
declare -rgi EC_FATAL=100                   # Exit code success
declare -gi EXIT_CODE="$EC_SUCCESS"         # EC_SUCCESS | EC_WARNING | EC_ERROR | EC_FATAL - see "Return codes" in usage()
declare -gi WARNINGS_SEEN=0                 # 1 - at least one group returned rc=2 (warning)
declare -g FINAL_MESSAGE=""                 # final message
declare -ga SELECTED_GROUPS=()              # final list of groups (after validation and deduplication)
declare -gi SUCCESS_GROUPS=0                # number of groups completed without errors or warnings
declare -g MOUNTED_BY_SCRIPT=()             # points mounted by this run (for cleanup)
declare -gi MV_CMD_IS_MODERN=0              # 1 - modern mv (supports --update=none-fail --update=all)
declare -rgi RSYNC_STDOUT_MAX_LINES=35      # trim stderr lines LOG_LEVEL >=LL_WARN
declare -rgi TAR_STDOUT_MAX_LINES=20        # trim rsync stdout lines LOG_LEVEL >=LL_INFO && !VERBOSE_FLAG
declare -rgi STDERR_MAX_LINES=20            # trim tar stdout lines LOG_LEVEL >=LL_INFO && !VERBOSE_FLAG
declare -rgi BOOL_NO=0                      # false value
declare -rgi BOOL_YES=1                     # true value
declare -g DEF_DIR_RULE="dir_error_msg"     # default rule for directories
declare -g DEF_FILE_RULE="file_error_msg"   # default rule for files

# --- Operating modes ----------------------------------------------------------
declare -gi SHOW_HELP_FLAG=0            # 1 - show help (-h/--help) and exit
declare -gi CHECK_CONFIG_FLAG=0         # 1 - check config and exit
declare -gi LIST_GROUPS_FLAG=0          # 1 - show available groups (--list-groups) and exit
declare -gi DRY_RUN_FLAG=0              # 1 - dry run without side effects (-n/--dry-run)
declare -gi QUIET_FLAG=0                # 1 - Quiet mode (-q/--quiet)
declare -gi VERBOSE_FLAG=0              # 1 - Verbose mode (-v/--quiet)
# --- Rules --------------------------------------------------------------------
declare -rgi RC_RULE_OK=0               # Success code for rules
declare -rgi RC_RULE_WARN=1             # Rule processed with warnings
declare -rgi RC_RULE_ERR=2              # Rule processing error

# --- Configuration data structures (filled in load_config) --------------------
declare -ga MOUNT_POINTS=()
declare -ga GLOBAL_EXCLUDES=()
declare -ga GLOBAL_INVALID_KEYS=()      # unknown keys from config

declare -ga AVAILABLE_GROUPS=()         # indexed array of loaded groups
declare -gA GROUP_DATA=()               # single associative array for scalar fields of all groups
declare -gA GROUP_ITEMS=()              # array of source paths (files and/or directories)
declare -gA GROUP_EXCLUDES=()           # local excludes
declare -gA GROUP_INVALID_KEYS=()       # unknown keys from config

# --- Logging ------------------------------------------------------------------
declare -rgi LL_DEBUG=1                 # Logging level debug
declare -rgi LL_INFO=2                  # Logging level info
declare -rgi LL_EXEC=3                  # Exclusive internal level for tool stdout
declare -rgi LL_WARN=4                  # Logging level warn
declare -rgi LL_ER_EXEC=5               # Exclusive internal level for tool stderr
declare -rgi LL_ERROR=6                 # Logging level error
declare -rga LL_NAMES=(                 # Translation of level code to text representation
    [LL_DEBUG]="DEBUG"
    [LL_INFO]="INFO"
    [LL_EXEC]="EXEC"
    [LL_WARN]="WARN"
    [LL_ER_EXEC]="EEXEC"
    [LL_ERROR]="ERROR"
)
declare -g LOG_FILE=""                      # final log file path
declare -gi LOG_FILE_READY=0                # 1 - write permission check for LOG_FILE (and its creation if necessary) performed
declare -gi LOG_LEVEL="$LL_WARN"            # LL_DEBUG | LL_INFO | LL_WARN | LL_ERROR - log display level. LL_EXEC and LL_ER_EXEC are never assigned
declare -gi LOG_LVL_IMPEXEC="$LL_ER_EXEC"   # log display level for important tools (clarity of error reason)

# --- Protection against repeated launch (lock-file) ---------------------------
# Path is resolved in init_environment: CLI --lock-file > default_lock_file().
# default_lock_file(): root - /run/<script>.lock, non-root - $XDG_STATE_HOME
# (default $HOME/.local/state)/<script>.lock, fallback /tmp if HOME is missing.
declare -g LOCK_FILE=""                # final lock file path
declare -g LOCK_FILE_CLI=""            # value from --lock-file (overrides default)
declare -g LOCK_FD=""                  # fd holding flock (closed by kernel on exit)

# --- Colors -------------------------------------------------------------------
# Support for NO_COLOR standard from environment. --no-color flag explicitly disables colors.
# Early messages (before full argument parsing) are output without colors
declare -gi NO_COLOR_FLAG=0; [[ -n "${NO_COLOR:-}" ]] && NO_COLOR_FLAG=1

declare -g NOFORMAT=''
declare -g RED=''
declare -g GREEN=''
declare -g ORANGE=''
declare -g BLUE=''
declare -g PURPLE=''
declare -g CYAN=''
declare -g YELLOW=''

declare -ag LL_COLORS=(
    [LL_DEBUG]=''
    [LL_INFO]=''
    [LL_EXEC]=''
    [LL_WARN]=''
    [LL_ER_EXEC]=''
    [LL_ERROR]=''
  )

# --- Miscellaneous ------------------------------------------------------------
declare -gi ACLS_MODE_FLAG=1                                # 1 - save POSIX ACL and xattr (rsync -A -X, tar --acls --xattrs)
declare -rgi REQUIRED_FREE_KB=$(( 5 * 1024 * 1024 ))        # 5 GB - minimum free space threshold at target path
declare -g NO_GROUP_NAME='<No Name>'

# --- Time ---------------------------------------------------------------------
declare -rg TIME_TEMPLATE='%Y-%m-%d-%H%M%S'
declare -rg TIMESTAMP="$(printf "%($TIME_TEMPLATE)T" -1)"   # fixed once per run

# ==============================================================================
# HELPERS & UTILS
# ==============================================================================

# LOCK-FILE (protection against parallel launch)
# Default path: /run for root, XDG_STATE_HOME (~/.local/state) for others.
# Launch context (cron/interactive) does NOT affect the path: path is per-user, stable.
default_lock_file() {
    local script_name
    script_name="$(basename "${BASH_SOURCE[0]}")"

    if (( EUID == 0 )); then
        printf '/run/%s.lock' "$script_name"
        return
    fi

    local state_dir="${XDG_STATE_HOME:-}"
    if [[ -z "$state_dir" ]]; then
        if [[ -n "${HOME:-}" ]]; then
            state_dir="$HOME/.local/state"
        else
            # HOME not set (extreme case, e.g., cron without HOME) - fallback per-UID in /tmp
            printf '/tmp/%s_%d.lock' "$script_name" "$EUID"
            return
        fi
    fi
    printf '%s/%s.lock' "$state_dir" "$script_name"
}

# Mounting partitions from MOUNT_POINTS.
# Returns 0 on success (including "nothing to mount" and dry-run cases),
# 1 if at least one point failed to mount. Populates MOUNTED_BY_SCRIPT.
mount_points() {
    local -r tag='mount'
    if (( ${#MOUNT_POINTS[@]} == 0 )); then
        return 0
    fi

    if ! command -v mountpoint >/dev/null 2>&1 || ! command -v mount >/dev/null 2>&1; then
        log_msg "$LL_ERROR" \
            "$(_ 'Utilities mountpoint and mount are required for partition mounting.')" \
            "$tag"
        return 1
    fi

    local mp part
    for mp in "${MOUNT_POINTS[@]}"; do
        part="${mp@Q}"
        if [[ ! -d "$mp" ]]; then
            log_msg "$LL_ERROR" \
                "$(_e 'Mount point does not exist: $part')" \
                "$tag"
            return 1
        fi
        if mountpoint -q "$mp" 2>/dev/null; then
            log_msg "$LL_INFO" \
                "$(_e 'Partition is already mounted: $part')" \
                "$tag"
        else
            if (( DRY_RUN_FLAG )); then
                log_msg "$LL_INFO" \
                    "$(_e 'Partition would have been mounted: $part')" \
                    "$tag"
            else
                if mount "$mp" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag"); then
                    MOUNTED_BY_SCRIPT+=("$mp")
                    log_msg "$LL_INFO" \
                        "$(_e 'Partition successfully mounted: $part')" \
                        "$tag"
                else
                    log_msg "$LL_ERROR" \
                        "$(_e 'Failed to mount partition (check permissions and /etc/fstab): $part')" \
                        "$tag"
                    return 1
                fi
            fi
        fi
    done
    return 0
}

gen_rnd_string_az09() {
  local -r length="$1"
  LC_ALL=C tr -dc 'a-z0-9' < /dev/urandom | head -c "$length"
}

# Removes all characters except: letters of any alphabet and digits (depends on UTF-8 locale)
# space, dot, dash, underscore
normalize_string() {
    local -n str_ref="$1"
    str_ref="${str_ref//[^[:alnum:] ._-]/}"
}

normalize_path() {
    local -          # Isolates shopt within the function
    local -n ref="$1"  # Reference to the passed variable
    shopt -s extglob

    ref="${ref%%+(/)}"
    [[ -n "$ref" ]]
}

# Check free space in $1 (>= $2 KB). Returns 0 if sufficient.
check_free_space() {
    local -r tag="check_free_space"
    local -r path="$1"
    local df_out available

    df_out=$(command df -k --output=avail "$path" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag"))
    if (( VERBOSE_FLAG )); then
        log_multiline "$LL_EXEC" "$df_out" "$tag"
    fi

    available="${df_out#*$'\n'}"
    available="${available// /}"
    log_msg "$LL_DEBUG" "$(_e 'Available: $available KB)')" "$tag"
    [[ -z "$available" ]] && return 1
    (( available >= REQUIRED_FREE_KB ))
}

mv_no_replace(){
    local -r src="$1"
    local -r dst="$2"
    local -r tag="$3"

    local mv_args=()
    if (( MV_CMD_IS_MODERN )); then
        mv_args+=(--update=none-fail)
    else
        mv_args+=(-n)
    fi

    # Redirection works, mv exit code is preserved as the function result
    command mv "${mv_args[@]}" -- "$src" "$dst" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag") || return $?

    # old mv -n returns 0 on conflict, so we double-check:
    (( MV_CMD_IS_MODERN )) || [[ ! -e "$src" ]]
}

mv_replace() {
    local -r src="$1"
    local -r dst="$2"
    local -r tag="$3"

    local mv_args=(-f)
    if (( MV_CMD_IS_MODERN )); then
        mv_args+=(--update=all)
    fi

    # Redirection works, mv exit code is preserved as the function result
    command mv "${mv_args[@]}" -- "$src" "$dst" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag") || return $?

    # old mv -n returns 0 on conflict - double-check
    (( MV_CMD_IS_MODERN )) || [[ ! -e "$src" ]]
}

build_rsync_defaults() {
    local -n _rsync_args="$1"
    local -r sparse_arg="$2"
    local -r hard_links_arg="$3"

    _rsync_args=()
    if (( sparse_arg )); then
        _rsync_args+=(-S)
    fi
    if (( hard_links_arg )); then
        _rsync_args+=(-H)
    fi
    if (( QUIET_FLAG )); then
        _rsync_args+=(-q)
    fi
    if (( DRY_RUN_FLAG )); then
        _rsync_args+=(-n)
    fi
    if (( ACLS_MODE_FLAG )); then
        _rsync_args+=(-A -X)
    fi
    if (( QUIET_FLAG == 0 && VERBOSE_FLAG )); then
        _rsync_args+=(-v)
        if (( LOG_LEVEL == LL_DEBUG )); then
            _rsync_args+=(-i --stats)
        fi
    fi

    return 0
}

build_rsync_excludes() {
    local -n _rsync_args="$1"
    local -n _excludes_ref="$2"

    _rsync_args=()
    for ex in "${_excludes_ref[@]}"; do
        _rsync_args+=("--exclude=$ex")
    done
    return 0
}

build_tar_defaults() {
    local -n _tar_args="$1"
    local -r sparse_arg="$2"

    _tar_args=("--ignore-failed-read") # if permissions are missing, archive will be partial but return code will be 0

    if (( sparse_arg )); then
        _tar_args+=(-S)
    fi

    if (( ACLS_MODE_FLAG )); then
        _tar_args+=(--acls --xattrs)   # target FS must support ACL/xattr. ext4/xfs/btrfs
    fi
    if (( QUIET_FLAG == 0 && VERBOSE_FLAG )); then
        _tar_args+=(-v)
        if (( LOG_LEVEL == LL_DEBUG )); then
            _tar_args+=(--totals --warning=all)
        fi
    fi

    return 0
}

build_tar_excludes() {
    local -n _tar_args="$1"
    local -n _excludes_ref="$2"

    _tar_args=()
    for ex in "${_excludes_ref[@]}"; do
        _tar_args+=("--exclude=$ex")
    done
    return 0
}

# ==============================================================================
# CONFIGURATION AND SETTINGS LOADING
# ==============================================================================

# Helper function: trim whitespace from edges by reference (in-place)
_cfg_trim() {
    local -n _trim_ref="$1"
    _trim_ref="${_trim_ref#"${_trim_ref%%[![:space:]]*}"}"
    _trim_ref="${_trim_ref%"${_trim_ref##*[![:space:]]}"}"
    return 0
}

# Helper function: trim + remove symmetric enclosing quotes by reference
_cfg_parse_value() {
    local -n _val_ref="$1"
    _cfg_strip_inline_comment _val_ref
    _cfg_trim _val_ref

    local -r len="${#_val_ref}"
    if (( len >= 2 )); then
        local first="${_val_ref:0:1}"
        local last="${_val_ref: -1}"
        if [[ ( "$first" == '"' && "$last" == '"' ) || ( "$first" == "'" && "$last" == "'" ) ]]; then
            _val_ref="${_val_ref:1:len-2}"
        fi
    fi

    return 0
}

# Check if value is a disable flag (0, false, no case-insensitive)
_cfg_is_disabled() {
    local val="${1,,}"
    [[ "$val" == "0" || "$val" == "false" || "$val" == "no" ]]
}

# Reset and initialize structures before loading
_cfg_reset_state() {
    MOUNT_POINTS=()
    GLOBAL_EXCLUDES=()
    GLOBAL_INVALID_KEYS=()
    AVAILABLE_GROUPS=()
    GROUP_DATA=()
    GROUP_ITEMS=()
    GROUP_EXCLUDES=()
    GROUP_INVALID_KEYS=()
    return 0
}

# Reset temporary buffer of the current group
_cfg_reset_group_buf() {
    local -n _name_ref="$1"
    local -n _enabled_ref="$2"
    local -n _dest_ref="$3"
    local -n _dir_rule_ref="$4"
    local -n _file_rule_ref="$5"
    local -n _sparse_ref="$6"
    local -n _hard_links_ref="$7"
    local -n _items_ref="$8"
    local -n _excludes_ref="$9"
    local -n _inv_keys_ref="${10}"

    _name_ref=""
    _enabled_ref="$BOOL_YES"
    _dest_ref=""
    _dir_rule_ref="$DEF_DIR_RULE"
    _file_rule_ref="$DEF_FILE_RULE"
    _sparse_ref="$BOOL_NO"
    _hard_links_ref="$BOOL_NO"
    _items_ref=()
    _excludes_ref=()
    _inv_keys_ref=()
    return 0
}

# Commit current group to memory (if it is not disabled)
_cfg_commit_group() {
    local -r idx="$1"
    local -r name="$2"
    local -r enabled="$3"
    local -r dest="$4"
    local -r dir_rule="$5"
    local -r file_rule="$6"
    local -r sparse="$7"
    local -r hard_links="$8"
    local -n _items_ref="$9"
    local -n _excludes_ref="${10}"
    local -n _inv_keys_ref="${11}"

    if _cfg_is_disabled "$enabled"; then
        return 0
    fi

    AVAILABLE_GROUPS+=("$idx")
    GROUP_DATA["${idx},name"]="$name"
    GROUP_DATA["${idx},enabled"]="$enabled"
    GROUP_DATA["${idx},dest"]="$dest"
    GROUP_DATA["${idx},dir_rule"]="$dir_rule"
    GROUP_DATA["${idx},file_rule"]="$file_rule"
    GROUP_DATA["${idx},sparse"]="$sparse"
    GROUP_DATA["${idx},hard_links"]="$hard_links"

    # Saving group elements
    local -i i=0
    local item=""
    for item in "${_items_ref[@]}"; do
        GROUP_ITEMS["${idx},${i}"]="$item"
        ((++i))
    done
    GROUP_DATA["${idx},items_count"]="$i"

    # Preserving exceptions
    local -i e=0
    local excl=""
    for excl in "${_excludes_ref[@]}"; do
        GROUP_EXCLUDES["${idx},${e}"]="$excl"
        ((++e))
    done
    GROUP_DATA["${idx},excludes_count"]="$e"

    # Preserving erroneous group keys
    local -i k=0
    local inv_key=""
    for inv_key in "${_inv_keys_ref[@]}"; do
        GROUP_INVALID_KEYS["${idx},${k}"]="$inv_key"
        ((++k))
    done
    GROUP_DATA["${idx},invalid_keys_count"]="$k"

    return 0
}

# Removing an inline comment (# or ; preceded by a required space)
# Ignores # and ; within single or double quotes
_cfg_strip_inline_comment() {
    local -n _str_ref="$1"
    local -r len="${#_str_ref}"
    local -i i=0
    local ch="" prev_ch="" quote=""

    for (( i = 0; i < len; i++ )); do
        ch="${_str_ref:i:1}"

        if [[ -n "$quote" ]]; then
            if [[ "$ch" == "$quote" ]]; then
                quote=""
            fi
        else
            if [[ "$ch" == '"' || "$ch" == "'" ]]; then
                quote="$ch"
            elif [[ ( "$ch" == "#" || "$ch" == ";" ) && "$prev_ch" == [[:space:]] ]]; then
                _str_ref="${_str_ref:0:i}"
                return 0
            fi
        fi

        prev_ch="$ch"
    done

    return 0
}

# Main config loading function
load_app_config() {
    local config_file="$1"
    local tag="load_config"

    local -r cfg="${config_file@Q}"
    # Check existence, type and access rights of the configuration file
    if [[ ! -e "$config_file" && ! -L "$config_file" ]]; then
        fatal_config "$(_e 'Configuration file not found: $cfg')"
    elif [[ ! -f "$config_file" ]]; then
        fatal_config "$(_e 'Another object or broken link is located at the configuration file path: $cfg')"
    elif [[ ! -r "$config_file" ]]; then
        fatal_config "$(_e 'Configuration file is not readable: $cfg')"
    fi

    _cfg_reset_state

    local -ri CIS_NONE=0
    local -ri CIS_UNKNOWN=1
    local -ri CIS_GLOBAL=2
    local -ri CIS_GROUP=3

    local -i current_section="$CIS_NONE"
    local -i next_group_idx=0

    # Temporary variables for accumulating the current group
    local grp_name grp_enabled grp_dest grp_dir_rule grp_file_rule grp_sparse grp_hard_links
    local -a grp_items grp_excludes grp_invalid_keys
    _cfg_reset_group_buf grp_name grp_enabled grp_dest grp_dir_rule grp_file_rule \
        grp_sparse grp_hard_links grp_items grp_excludes grp_invalid_keys

    local raw_line="" line="" header="<none>" key="" val="" cfg_line="" cfg_header=""

    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        line="${raw_line%$'\r'}" # Remove possible \r (CRLF)
        _cfg_trim line

        # Skip empty lines and full comment lines
        [[ -z "$line" || "${line:0:1}" == "#" || "${line:0:1}" == ";" ]] && continue

        # Any line starting with '[' is considered a section header
        if [[ "${line:0:1}" == "[" ]]; then
            # Immediately commit the previous group, even if the new header turns out to be invalid
            if (( current_section == CIS_GROUP )); then
                _cfg_commit_group "$next_group_idx" "$grp_name" "$grp_enabled" "$grp_dest" \
                    "$grp_dir_rule" "$grp_file_rule" "$grp_sparse" "$grp_hard_links" \
                    grp_items grp_excludes grp_invalid_keys
                ((next_group_idx++))
            fi

            _cfg_strip_inline_comment line
            _cfg_trim line

            cfg_line="${line@Q}"

            # Check for closing ']' after removing the comment
            if [[ "${line: -1}" != "]" ]]; then
                log_msg "$LL_WARN" \
                    "$(_e 'Invalid section header: $cfg_line')" \
                    "$tag"
                header="$line"
                current_section="$CIS_UNKNOWN"
                continue
            fi

            header="${line:1:${#line}-2}"
            _cfg_trim header
            cfg_header="${header@Q}"

            # Protection against nested/extra brackets like [group] garbage]
            if [[ "$header" == *"["* || "$header" == *"]"* ]]; then
                log_msg "$LL_WARN" \
                    "$(_e 'Invalid section header: $cfg_line')" \
                    "$tag"
                current_section="$CIS_UNKNOWN"
                continue
            fi

            if [[ "$header" == "global" ]]; then
                current_section="$CIS_GLOBAL"
            elif [[ "$header" == group:* || "$header" == "group" ]]; then
                current_section="$CIS_GROUP"
                _cfg_reset_group_buf grp_name grp_enabled grp_dest grp_dir_rule grp_file_rule \
                    grp_sparse grp_hard_links grp_items grp_excludes grp_invalid_keys

                grp_name="${header#group}"
                grp_name="${grp_name#:}"
                _cfg_trim grp_name
            else
                log_msg "$LL_WARN" \
                    "$(_e 'Unknown section: $cfg_header')" \
                    "$tag"
                current_section="$CIS_UNKNOWN"
            fi
            continue
        fi

        # Ignore lines outside valid sections
        (( current_section != CIS_GLOBAL && current_section != CIS_GROUP )) && continue

        # Line without '=' separator
        if [[ "$line" != *"="* ]]; then
            log_msg "$LL_WARN" \
                "$(_e 'Unrecognized line in section [$cfg_header]: $cfg_line')" \
                "$tag"
            continue
        fi

        key="${line%%=*}"
        _cfg_trim key

        val="${line#*=}"
        _cfg_parse_value val

        if (( current_section == CIS_GLOBAL )); then
            case "$key" in
                mount_point) MOUNT_POINTS+=("$val") ;;
                exclude)     GLOBAL_EXCLUDES+=("$val") ;;
                *)           GLOBAL_INVALID_KEYS+=("$key") ;;
            esac
        elif (( current_section == CIS_GROUP )); then
            case "$key" in
                enabled)    grp_enabled="$val" ;;
                dest)       grp_dest="$val" ;;
                dir_rule)   grp_dir_rule="$val" ;;
                file_rule)  grp_file_rule="$val" ;;
                sparse)     grp_sparse="$val" ;;
                hard_links) grp_hard_links="$val" ;;
                item)       grp_items+=("$val") ;;
                exclude)    grp_excludes+=("$val") ;;
                *)          grp_invalid_keys+=("$key") ;;
            esac
        fi
    done < "$config_file"

    # Commit the last group in the file
    if (( current_section == CIS_GROUP )); then
        _cfg_commit_group "$next_group_idx" "$grp_name" "$grp_enabled" "$grp_dest" \
            "$grp_dir_rule" "$grp_file_rule" "$grp_sparse" "$grp_hard_links" \
            grp_items grp_excludes grp_invalid_keys
    fi

    readonly GLOBAL_INVALID_KEYS GROUP_INVALID_KEYS
    return 0
}

find_cfg_file() {
    local -n out_cfg_path="$1"

    local script_source="${BASH_SOURCE[0]}"
    local script_dir dir
    dir="${script_source@Q}"
    script_dir="$(cd -- "$(dirname -- "$script_source")" &> /dev/null && pwd -P)" || \
        fatal_config "$(_e 'Failed to determine script directory: $dir')"

    local candidate_path=""

    if [[ "$script_dir" == */bin ]]; then
        if (( EUID == 0 )); then
            candidate_path="/etc/${APP_NAME}/${APP_NAME}.conf"
        else
            local config_base="${XDG_CONFIG_HOME:-$HOME/.config}"
            candidate_path="${config_base}/${APP_NAME}/${APP_NAME}.conf"
        fi
    else
        local script_name="${script_source##*/}"
        candidate_path="${script_dir}/${script_name%.*}.conf"
    fi

    if [[ ! -e "$candidate_path" ]]; then
        local path="${candidate_path@Q}"
        fatal_config "$(_e 'Configuration file not found: $path')"
    fi

    out_cfg_path="$candidate_path"
    return 0
}

# Internal helper for retrieving an array of group elements by index
_get_group_array() {
    local -r idx="$1"
    local -n _src_map="$2"
    local -r count_key="$3"
    local -n _out_arr="$4"

    _out_arr=()
    local -r count="${GROUP_DATA["${idx},${count_key}"]}"
    local -i i=0

    for (( i = 0; i < count; i++ )); do
        _out_arr+=("${_src_map["${idx},${i}"]}")
    done

    return 0
}

get_group_items() {
    _get_group_array "$1" GROUP_ITEMS "items_count" "$2"
    return 0
}

get_group_excludes() {
    _get_group_array "$1" GROUP_EXCLUDES "excludes_count" "$2"
    return 0
}

get_group_invalid_keys() {
    _get_group_array "$1" GROUP_INVALID_KEYS "invalid_keys_count" "$2"
    return 0
}

# Normalization and validation of mount point path (without FS access)
# Returns 0 on success, 1 on invalid path
_normalize_mount_point() {
    local -n _mp_ref="$1"

    # Non-empty, starts with '/', no control characters (ASCII 0x00-0x1F, 0x7F)
    if [[ -z "$_mp_ref" || "$_mp_ref" != /* || "$_mp_ref" == *[[:cntrl:]]* ]]; then
        return 1
    fi

    # Collapse repeated slashes: //mnt///usb -> /mnt/usb
    while [[ "$_mp_ref" == *"//"* ]]; do
        _mp_ref="${_mp_ref//\/\//\/}"
    done

    # Remove trailing slash (except for root '/')
    if [[ "$_mp_ref" != "/" ]]; then
        _mp_ref="${_mp_ref%/}"
    fi

    return 0
}

# Check exclusion pattern for rsync/tar --exclude
# Returns 0 on success, 1 on invalid pattern
_validate_exclude_pattern() {
    local pattern="$1"

    if [[ -z "$pattern" || "$pattern" == *[[:cntrl:]]* ]]; then
        return 1
    fi

    return 0
}

# Universal FS path normalization (absolute or relative)
# '.', '..', relative paths are allowed. Removes duplicate '//' and trailing '/' (except '/').
# Returns 0 on success, 1 if path is empty or contains control characters.
_normalize_fs_path() {
    local -n _path_ref="$1"

    if [[ -z "$_path_ref" || "$_path_ref" == *[[:cntrl:]]* ]]; then
        return 1
    fi

    # Collapse repeated slashes: a//b///c -> a/b/c
    while [[ "$_path_ref" == *"//"* ]]; do
        _path_ref="${_path_ref//\/\//\/}"
    done

    # Remove trailing slash (except for root '/')
    if [[ "$_path_ref" != "/" ]]; then
        _path_ref="${_path_ref%/}"
    fi

    return 0
}

# Normalize config boolean value to $BOOL_YES or $BOOL_NO
# Returns 0 on valid boolean value, 1 on error
_normalize_cfg_bool() {
    local -n _bool_ref="$1"
    local -r lower="${_bool_ref,,}"

    case "$lower" in
        1|true|yes)
            _bool_ref="$BOOL_YES"
            return 0
            ;;
        0|false|no)
            _bool_ref="$BOOL_NO"
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# Validate and normalize a single group by index.
# Returns 0 if group is valid and should remain in AVAILABLE_GROUPS.
# Returns 1 if group is invalid and should be excluded.
# Sets flag by reference _warn_flag_ref=1 on any warnings (even if group remained valid).
_normalize_and_validate_group() {
    local -r idx="$1"
    local -r is_validate="$2"
    local -n _warn_flag_ref="$3"
    local tag="normalize_cfg"

    local display_name="${GROUP_DATA["${idx},name"]}"
    normalize_string display_name
    if [[ -z "$display_name" ]]; then
        display_name="${NO_GROUP_NAME}_${idx}"
    fi
    GROUP_DATA["${idx},name"]="$display_name"

    # Logging unknown group keys (non-fatal for the group)
    local -a inv_keys=()
    get_group_invalid_keys "$idx" inv_keys
    local inv_key="" key
    for inv_key in "${inv_keys[@]}"; do
        key="${inv_key@Q}"
        log_msg "$LL_WARN" \
            "$(_e 'Group $display_name: unknown parameter $key')" \
            "$tag"
        _warn_flag_ref=1
    done

    # Validate and normalize dest (mandatory path)
    local dest="${GROUP_DATA["${idx},dest"]}"
    if ! _normalize_fs_path dest; then
        log_msg "$LL_WARN" \
            "$(_e 'Group $display_name: empty or incorrect dest (group skipped)')" \
            "$tag"
        return 1
    fi
    GROUP_DATA["${idx},dest"]="$dest"

    local rule
    # Validate dir_rule
    local dir_rule="${GROUP_DATA["${idx},dir_rule"]}"
    case "$dir_rule" in
        dir_sync_delete|dir_sync_update|dir_archive_overwrite|dir_archive_dated|dir_error_msg)
            ;;
        *)
            rule="${dir_rule@Q}"
            log_msg "$LL_WARN" \
                "$(_e 'Group $display_name: incorrect dir_rule=$rule (group skipped)')" \
                "$tag"
            return 1
            ;;
    esac

    # Validate file_rule
    local file_rule="${GROUP_DATA["${idx},file_rule"]}"
    case "$file_rule" in
        file_copy_overwrite|file_copy_duplicate|file_archive_overwrite|file_archive_dated|file_error_msg)
            ;;
        *)
            rule="${file_rule@Q}"
            log_msg "$LL_WARN" \
                "$(_e 'Group $display_name: incorrect file_rule=$rule (group skipped)')" \
                "$tag"
            return 1
            ;;
    esac

    local val
    # Validate and normalize boolean flags sparse and hard_links
    local sparse="${GROUP_DATA["${idx},sparse"]}"
    if ! _normalize_cfg_bool sparse; then
        val="${sparse@Q}"
        log_msg "$LL_WARN" \
            "$(_e 'Group $display_name: incorrect value sparse=$val (group skipped)')" \
            "$tag"
        return 1
    fi
    GROUP_DATA["${idx},sparse"]="$sparse"

    local hard_links="${GROUP_DATA["${idx},hard_links"]}"
    if ! _normalize_cfg_bool hard_links; then
        val="${hard_links@Q}"
        log_msg "$LL_WARN" \
            "$(_e 'Group $display_name: incorrect value hard_links=$val (group skipped)')" \
            "$tag"
        return 1
    fi
    GROUP_DATA["${idx},hard_links"]="$hard_links"

    # Normalize enabled (at this point the group is already not disabled, convert to $BOOL_YES)
    GROUP_DATA["${idx},enabled"]="$BOOL_YES"

    # Validate and normalize items (item)
    local -a raw_items=()
    get_group_items "$idx" raw_items

    local -a valid_items=()
    local item=""
    for item in "${raw_items[@]}"; do
        val="${item@Q}"
        if ! _normalize_fs_path item; then
            log_msg "$LL_WARN" \
                "$(_e 'Group $display_name: incorrect path item=$val (ignored)')" \
                "$tag"
            _warn_flag_ref=1
            continue
        fi

        if (( is_validate == BOOL_YES )) && [[ ! -e "$item" ]]; then
            log_msg "$LL_WARN" \
                "$(_e 'Group $display_name: object does not exist item=$val (ignored)')" \
                "$tag"
            _warn_flag_ref=1
            continue
        fi

        valid_items+=("$item")
    done

    if (( ${#valid_items[@]} == 0 )); then
        log_msg "$LL_WARN" \
            "$(_e 'Group $display_name: no valid items found (group skipped)')" \
            "$tag"
        return 1
    fi

    # Overwrite GROUP_ITEMS with cleaned list
    local -r old_items_count="${GROUP_DATA["${idx},items_count"]}"
    local -i i=0
    for (( i = 0; i < old_items_count; i++ )); do
        unset "GROUP_ITEMS[${idx},${i}]"
    done
    for (( i = 0; i < ${#valid_items[@]}; i++ )); do
        GROUP_ITEMS["${idx},${i}"]="${valid_items[$i]}"
    done
    GROUP_DATA["${idx},items_count"]="${#valid_items[@]}"

    # Merge GLOBAL_EXCLUDES and valid local group excludes
    local -a raw_excludes=()
    get_group_excludes "$idx" raw_excludes

    local -a merged_excludes=("${GLOBAL_EXCLUDES[@]}")
    local excl=""
    for excl in "${raw_excludes[@]}"; do
        if _validate_exclude_pattern "$excl"; then
            merged_excludes+=("$excl")
        else
            val="${excl@Q}"
            log_msg "$LL_WARN" \
                "$(_e 'Group $display_name: incorrect exclude pattern=$val (ignored)')" \
                "$tag"
            _warn_flag_ref=1
        fi
    done

    # Overwrite GROUP_EXCLUDES with final list (global + local)
    local -i old_excl_count="${GROUP_DATA["${idx},excludes_count"]}"
    for (( i = 0; i < old_excl_count; i++ )); do
        unset "GROUP_EXCLUDES[${idx},${i}]"
    done
    for (( i = 0; i < ${#merged_excludes[@]}; i++ )); do
        GROUP_EXCLUDES["${idx},${i}"]="${merged_excludes[$i]}"
    done
    GROUP_DATA["${idx},excludes_count"]="${#merged_excludes[@]}"

    return 0
}

normalize_and_validate_cfg() {
    local tag="normalize_cfg"
    local -r is_validate="$1"
    local -i has_errors=0

    # Log unknown parameters of the [global] section
    local param="" par
    for param in "${GLOBAL_INVALID_KEYS[@]}"; do
        par="${param@Q}"
        log_msg "$LL_WARN" \
            "$(_e 'Unknown GLOBAL section parameter: $par')" \
            "$tag"
        has_errors=1
    done

    # Validate and normalize MOUNT_POINTS (keep only valid ones)
    local -a valid_mount_points=()
    local mp="" part
    for mp in "${MOUNT_POINTS[@]}"; do
        if _normalize_mount_point mp; then
            valid_mount_points+=("$mp")
        else
            part="${mp@Q}"
            log_msg "$LL_WARN" \
                "$(_e 'Incorrect mount point path (ignored): $part')" \
                "$tag"
            has_errors=1
        fi
    done
    MOUNT_POINTS=("${valid_mount_points[@]}")

    # Validate GLOBAL_EXCLUDES (keep only valid ones)
    local -a valid_global_excludes=()
    local excl="" pattern
    for excl in "${GLOBAL_EXCLUDES[@]}"; do
        if _validate_exclude_pattern "$excl"; then
            valid_global_excludes+=("$excl")
        else
            pattern="${excl@Q}"
            log_msg "$LL_WARN" \
                "$(_e 'Incorrect global exclusion pattern (ignored): $pattern')" \
                "$tag"
            has_errors=1
        fi
    done
    GLOBAL_EXCLUDES=("${valid_global_excludes[@]}")

    # Validate and normalize each group (keep only valid ones)
    local -a valid_groups=()
    local -i grp_idx=0
    for grp_idx in "${AVAILABLE_GROUPS[@]}"; do
        if _normalize_and_validate_group "$grp_idx" "$is_validate" has_errors; then
            valid_groups+=("$grp_idx")
        else
            has_errors=1
        fi
    done
    AVAILABLE_GROUPS=("${valid_groups[@]}")

    # Fix configuration structures from further changes
    readonly MOUNT_POINTS GLOBAL_EXCLUDES GLOBAL_INVALID_KEYS AVAILABLE_GROUPS \
        GROUP_DATA GROUP_ITEMS GROUP_EXCLUDES GROUP_INVALID_KEYS

    return "$has_errors"
}


load_config() {
    local -r is_validate="$1"
    local cfg_path

    find_cfg_file cfg_path

    if ! load_app_config "$cfg_path"; then
        local cfg="${cfg_path@Q}"
        fatal_config "$(_e 'Config not loaded: $cfg')"
    fi

    normalize_and_validate_cfg "$is_validate"
}

test_config() {
    local exit_code="$EC_SUCCESS"

    if ! load_config $BOOL_NO; then # quick check without path validation
        if (( ${#AVAILABLE_GROUPS[@]} > 0 )); then
            exit_code="$EC_CFG_WARN"
            FINAL_MESSAGE="$(_e 'CONFIG CONTAINS ERRORS (code $exit_code): Some groups may have been lost.')"
        else
            exit_code="$EC_CFG_ERR"
            FINAL_MESSAGE="$(_e 'CONFIG IS INVALID (code $exit_code): Failed to load any groups.')"
        fi
    fi

    exit $exit_code
}

# ==============================================================================
# LOGGING
# ==============================================================================

setup_colors() {
  # Both output (stdout and stderr) are monitored to ensure maximum correctness
  if [[ -t 1 && -t 2 ]] && (( NO_COLOR_FLAG == 0 )) && [[ -z "$LOG_FILE" ]] && [[ "${TERM-}" != "dumb" ]]; then
    NOFORMAT=$'\033[0m'
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    ORANGE=$'\033[0;33m'
    BLUE=$'\033[0;34m'
    PURPLE=$'\033[0;35m'
    CYAN=$'\033[0;36m'
    YELLOW=$'\033[1;33m'
  else
    NOFORMAT=''
    RED=''
    GREEN=''
    ORANGE=''
    BLUE=''
    PURPLE=''
    CYAN=''
    YELLOW=''
  fi

  LL_COLORS=(
    [LL_DEBUG]="$CYAN"
    [LL_INFO]="$GREEN"
    [LL_EXEC]="$BLUE"
    [LL_WARN]="$ORANGE"
    [LL_ER_EXEC]="$PURPLE"
    [LL_ERROR]="$RED"
  )

  # Protecting variables from accidental modification later in the script
  readonly NOFORMAT RED GREEN ORANGE BLUE PURPLE CYAN YELLOW LL_COLORS
  return 0
}

# Reads a stream without restrictions and passes it line-by-line to log_msg.
# Usage: _stream_raw <level> <tag>
# ATTENTION: This runs in a sub-process (via process substitution).
# Any changes to variables (whether global or local to the parent shell)
# will NOT be visible in the parent shell. This function is intended
# solely for reading a stream and invoking log_msg; do not attempt
# to modify variables such as WARNINGS_SEEN, EXIT_CODE, SUCCESS_GROUPS, etc.,
# as any such changes will be lost.
_stream_raw() {
    local -r lvl="$1"
    local -r tag="$2"

    local line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        log_msg "$lvl" "$line" "$tag"
    done

    return 0
}

# Read stream with line limit (protection against SIGPIPE during truncation).
# Usage: _stream_limited <level> <tag> <stream_name> <max_lines>
# WARNING: executed in a subprocess (process substitution).
# All variable changes (global and parent's local) are NOT visible
# in the parent shell. The function is intended only for reading the stream
# and calling log_msg; do not change WARNINGS_SEEN, EXIT_CODE, SUCCESS_GROUPS, etc.
# here - changes will be lost.
_stream_limited() {
    local -r lvl="$1"
    local -r tag="$2"
    local -r stream_name="$3"
    local -r max_lines="$4"

    local line=""
    local -i n=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        if (( n >= max_lines )); then
            log_msg "$lvl" \
                "$(_e '... ($stream_name truncated, $max_lines lines shown)')" \
                "$tag"
            # Drain the rest of the stream to prevent the utility from failing with SIGPIPE
            cat >/dev/null
            break
        fi
        log_msg "$lvl" "$line" "$tag"
        (( n++ ))
    done

    return 0
}

# Basic function for unconditional formatting and output to terminal
# Warning: call only from log_write using dynamic scope
_log_terminal() {
    # Contract: function expects these variables from the calling context.
    # If any of them are not declared up the stack, the script will crash (set -u).
    : "$msg_level" "$lvl_str" "$ts" "$msg" "$extra_tag" "$msg_color"

    local lvl_color="${LL_COLORS[msg_level]}"

    local colored_prefix=""
    (( DRY_RUN_FLAG )) && colored_prefix+=" [${YELLOW}DRY-RUN${NOFORMAT}]"
    if [[ -n "$extra_tag" ]]; then
        colored_prefix+=" [${CYAN}${extra_tag}${NOFORMAT}]"
    fi

    local body="$msg"
    [[ -n "$msg_color" ]] && body="${msg_color}${msg}${NOFORMAT}"

    local formatted
    printf -v formatted '[%s] [%s%-5s%s]%s %s' \
       "$ts" "$lvl_color" "$lvl_str" "$NOFORMAT" "$colored_prefix" "$body"

    if (( msg_level >= LL_WARN )); then
        printf '%s\n' "$formatted" >&2
    else
       printf '%s\n' "$formatted"
    fi

    return 0
}

# Basic function for unconditional formatting and output (for log_msg and cleanup)
# Usage: log_write <level_num> <message> [extra_tag] [msg_color] [is_msg_duplicate]
log_write() {
    local -r msg_level="$1"
    local -r msg="$2"
    local -r extra_tag="${3}"
    local -r is_msg_duplicate="${4}"
    local -r msg_color="${5-}" # needed only for final message

    local ts
    printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1

    local lvl_str="${LL_NAMES[msg_level]}"

    if (( LOG_FILE_READY )); then
        # Write to file strictly without ANSI colors
        local plain_prefix=""
        (( DRY_RUN_FLAG )) && plain_prefix+=" [DRY-RUN]"
        [[ -n "$extra_tag" ]] && plain_prefix+=" [$extra_tag]"

        if ! printf '[%s] [%-5s]%s %s\n' "$ts" "$lvl_str" "$plain_prefix" "$msg" >> "$LOG_FILE" 2>/dev/null; then
            local file="${LOG_FILE@Q}"
            printf '[%s] [ERROR]%s [LOG-BROKEN] %s\n' \
                "$ts" \
                "$plain_prefix" \
                "$(_e 'Failed to write to file $file: $msg')" \
                >&2
        fi
    fi

    (( !LOG_FILE_READY || is_msg_duplicate )) && \
        _log_terminal "$ts" "$msg_level" "$msg" "$extra_tag" "$msg_color"

    return 0
}

# Usage: log_classify <cls> <extra_tag> <msg_ok> <msg_warn> <msg_err>
log_classify() {
    local -r cls="$1"
    local -r extra_tag="$2"
    local -r msg_ok="$3"
    local -r msg_warn="$4"
    local -r msg_err="$5"

    case "$cls" in
        "$RC_RULE_OK")   log_msg "$LL_INFO"  "$msg_ok"   "$extra_tag" ;;
        "$RC_RULE_WARN") log_msg "$LL_WARN"  "$msg_warn" "$extra_tag" ;;
        *)               log_msg "$LL_ERROR" "$msg_err"  "$extra_tag" ;;
    esac

    return "$cls"
}

# Usage: log_multiline <level_num> <multiline_message> [extra_tag]
log_multiline() {
    local -r msg_level="$1"
    (( QUIET_FLAG || msg_level < LOG_LEVEL )) && return 0

    local -r raw_msg="$2"
    [[ -z "$raw_msg" ]] && return 0

    local -r extra_tag="${3-}"

    local -a lines
    mapfile -t lines <<< "$raw_msg"

    local line
    for line in "${lines[@]}"; do
        [[ -n "$line" ]] && log_write "$msg_level" "$line" "$extra_tag" $(( VERBOSE_FLAG && DRY_RUN_FLAG ))
    done
}

# Usage: log_msg <level_num> <message> [extra_tag]
log_msg() {
    local -r msg_level="$1"
    # In quiet mode (-q), all intermediate logs are suppressed; we do not pass through anything below the logging level.
    (( QUIET_FLAG || msg_level < LOG_LEVEL )) && return 0

    log_write "$msg_level" "$2" "${3-}" $(( VERBOSE_FLAG && DRY_RUN_FLAG ))
}

# ==============================================================================
# PROCESSING RULE FUNCTIONS
# ==============================================================================

# Rule 1: Directory - recursive copy/overwrite with removal of missing ones
# WARNING: rsync/tar in this script works without -S/--sparse.
# Sparse files (disk images, some databases, virtual machines) will be
# copied as a whole, and not as "holes" - this leads to bloating of the backup.
# If sources contain sparse files, add -S to rsync and --sparse to tar
#self; By default this behavior is not enabled, so do not change
# performance for typical configs/web files.
# ATTENTION: rsync in this script works without -H (hardlinks are not saved):
# files with multiple hard links will be copied as independent
# copies - this increases the size of the backup, but does NOT affect the safety of the data.
# Informed choice: -H significantly slows down rsync on large trees, and
# The priority here is file safety, not space saving. If sources
# are guaranteed to contain hardlinks and the backup size is critical - add -H
# to rsync yourself; it is not enabled by default.
dir_sync_delete() {
    local -r rule_tag="dir_sync_delete"
    local -r src="$1"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"
    local -r grp_hard_links="$5"

    local base_name rc cls
    base_name="$(basename "$src")"

    local rsync_default_args=()
    build_rsync_defaults rsync_default_args "$grp_sparse" "$grp_hard_links"

    local rsync_excl_args=()
    build_rsync_excludes rsync_excl_args _grp_excludes

    run_tool "$rule_tag" "$RSYNC_STDOUT_MAX_LINES" command rsync -a "${rsync_default_args[@]}" --delete "${rsync_excl_args[@]}" "$src" "$dest/"
    rc=$?
    local destination="$dest/$base_name"
    destination="${destination@Q}"
    local source="${src@Q}"
    log_classify "$(classify_rsync_rc "$rc")" "$rule_tag" \
        "$(_e 'Directory synchronized: $source -> $destination')" \
        "$(_e 'rsync error (code $rc): $source -> $destination')" \
        "$(_e 'rsync: warning (code $rc): $source -> $destination')"
}

# Rule 2: Directory - recursive copy/update only and new files
dir_sync_update() {
    local -r rule_tag="dir_sync_update"
    local -r src="$1"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"
    local -r grp_hard_links="$5"

    local base_name rc cls
    base_name="$(basename "$src")"

    local rsync_default_args=()
    build_rsync_defaults rsync_default_args "$grp_sparse" "$grp_hard_links"

    local rsync_excl_args=()
    build_rsync_excludes rsync_excl_args _grp_excludes

    run_tool "$rule_tag" "$RSYNC_STDOUT_MAX_LINES" command rsync -a "${rsync_default_args[@]}" -u "${rsync_excl_args[@]}" "$src" "$dest/"
    rc=$?
    local destination="$dest/$base_name"
    destination="${destination@Q}"
    local -r source="${src@Q}"
    log_classify "$(classify_rsync_rc "$rc")" "$rule_tag" \
        "$(_e 'Directory updated: $source -> $destination')" \
        "$(_e 'rsync error during update (code $rc): $source -> $destination')" \
        "$(_e 'rsync: warning (code $rc): $source -> $destination')"
}

# Rule 3: Directory - archiving with overwriting old archive (exact name)
# Overwrite is atomic: tar writes to a temporary file in $dest, on success - mv (rename
# within the same FS). In case of fatal tar failure, the old archive remains intact.
dir_archive_overwrite() {
    local -r rule_tag="dir_archive_overwrite"
    local -r src="$1"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"

    local base_name parent_dir archive_path tmp_archive
    local -i rc=0 cls=0

    base_name="${src##*/}"
    parent_dir="${src%/*}"
    [[ "$parent_dir" == "$src" ]] && parent_dir="."
    archive_path="$dest/${base_name}.tar.gz"
    tmp_archive="${archive_path}.tmp.$$"

    local -r path="${archive_path@Q}"
    # Protection: if target path exists (including broken symlinks), but it's not a regular file
    if [[ ! -f "$archive_path" && ( -e "$archive_path" || -L "$archive_path" ) ]]; then
        log_msg "$LL_ERROR" \
            "$(_e 'Another object is located at the target archive path: $path')" \
            "$rule_tag"
        return "$RC_RULE_ERR"
    fi

    local tar_args=()
    build_tar_defaults tar_args "$grp_sparse"

    local tar_excl_args=()
    build_tar_excludes tar_excl_args _grp_excludes

    run_tar_or_dry "$rule_tag" "$archive_path" \
        -czf "$tmp_archive" "${tar_excl_args[@]}" "${tar_args[@]}" \
        -C "$parent_dir" -- "$base_name"
    rc=$?

    if (( DRY_RUN_FLAG )); then
        return "$RC_RULE_OK"
    fi
    cls="$(classify_tar_rc "$rc")"

    if (( cls == RC_RULE_OK || cls == RC_RULE_WARN )); then
        if ! mv_replace "$tmp_archive" "$archive_path" "$rule_tag"; then
            local temp="${tmp_archive@Q}"
            log_msg "$LL_ERROR" \
                "$(_e 'Error moving temporary archive: $temp -> $path')" \
                "$rule_tag"
            rm -f "$tmp_archive"
            return "$RC_RULE_ERR"
        fi
    else
        rm -f "$tmp_archive"
    fi

    local -r source="${src@Q}"
    log_classify "$cls" "$rule_tag" \
        "$(_e 'Archive created/overwritten: $source -> $path')" \
        "$(_e 'tar error (code $rc): $source -> $path')" \
        "$(_e 'tar: warning (code $rc), archive updated: $source -> $path')"
}

# Rule 4: Directory - archiving into a new archive with current date and time
# Assembly goes to a temporary file, transfer - via mv_no_replace (protection against overwriting
# on name collision and against appearance of incomplete archives on fatal tar failure).
dir_archive_dated() {
    local -r rule_tag="dir_archive_dated"
    local -r src="${1%/}"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"

    local base_name parent_dir archive_path tmp_archive
    local -i rc=0 cls=0

    base_name="${src##*/}"
    parent_dir="${src%/*}"
    [[ "$parent_dir" == "$src" ]] && parent_dir="."
    archive_path="$dest/${base_name}_${TIMESTAMP}.tar.gz"
    tmp_archive="${archive_path}.tmp.$$"

    local -r path="${archive_path@Q}"
    # Protection: if target archive already exists (or another object is in its place)
    if [[ -e "$archive_path" || -L "$archive_path" ]]; then
        log_msg "$LL_ERROR" \
            "$(_e 'Target archive or another object already exists: $path')" \
            "$rule_tag"
        return "$RC_RULE_ERR"
    fi

    local tar_args=()
    build_tar_defaults tar_args "$grp_sparse"

    local tar_excl_args=()
    build_tar_excludes tar_excl_args _grp_excludes

    run_tar_or_dry "$rule_tag" "$archive_path" \
        -czf "$tmp_archive" "${tar_excl_args[@]}" "${tar_args[@]}" \
        -C "$parent_dir" -- "$base_name"
    rc=$?

    if (( DRY_RUN_FLAG )); then
        return "$RC_RULE_OK"
    fi

    cls="$(classify_tar_rc "$rc")"

    if (( cls == RC_RULE_OK || cls == RC_RULE_WARN )); then
        if ! mv_no_replace "$tmp_archive" "$archive_path" "$rule_tag"; then
            local temp="${tmp_archive@Q}"
            log_msg "$LL_ERROR" \
                "$(_e 'Error moving temporary archive (possible name conflict): $temp -> $path')" \
                "$rule_tag"
            rm -f "$tmp_archive"
            return "$RC_RULE_ERR"
        fi
    else
        rm -f "$tmp_archive"
    fi

    local -r source="${src@Q}"
    log_classify "$cls" "$rule_tag" \
        "$(_e 'Incremental archive created: $source -> $path')" \
        "$(_e 'tar error (code $rc): $source -> $path')" \
        "$(_e 'tar: warning (code $rc), incremental archive created: $source -> $path')"
}

# Rule 5: Single file - copy/overwrite
file_copy_overwrite() {
    local -r rule_tag="file_copy_overwrite"
    local -r src="$1"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"
    local -r grp_hard_links="$5"
    local base_name target_file
    local -i rc=0

    base_name="${src##*/}"
    target_file="$dest/$base_name"

    local -r path="${target_file@Q}"
    # Protection: if target path exists (including broken symlinks), but it's not a regular file
    if [[ ! -f "$target_file" && ( -e "$target_file" || -L "$target_file" ) ]]; then
        log_msg "$LL_ERROR" \
            "$(_e 'Another object is located at the target file path: $path')" \
            "$rule_tag"
        return "$RC_RULE_ERR"
    fi

    local rsync_default_args=()
    build_rsync_defaults rsync_default_args "$grp_sparse" "$grp_hard_links"

    run_tool "$rule_tag" "$RSYNC_STDOUT_MAX_LINES" command rsync -a "${rsync_default_args[@]}" -- "$src" "$target_file"
    rc=$?

    local -r source="${src@Q}"
    log_classify "$(classify_rsync_rc "$rc")" "$rule_tag" \
        "$(_e 'File synchronized: $source -> $path')" \
        "$(_e 'File synchronization error (code $rc): $source')" \
        "$(_e 'rsync: warning (code $rc): $source')"
}

# Rule 6: Single file - copy/duplicate on change
file_copy_duplicate() {
    local -r rule_tag="file_copy_duplicate"
    local -r src="$1"
    local -r dest="$2"
    local -n _grp_excludes="$3"
    local -r grp_sparse="$4"
    local -r grp_hard_links="$5"
    local base_name target_file dup_suff
    local -i rc=0

    base_name="${src##*/}"
    target_file="$dest/$base_name"
    $path="${target_file@Q}"
    # Protection: if target path exists (including broken symlinks), but it's not a regular file
    if [[ ! -f "$target_file" && ( -e "$target_file" || -L "$target_file" ) ]]; then
        log_msg "$LL_ERROR" \
            "$(_e 'Another object is located at the target file path: $path')" \
            "$rule_tag"
        return "$RC_RULE_ERR"
    fi

    # If reference already exists, take its modification time for suffix;
    # if file doesn't exist yet, backup won't be created anyway, set current time
    if [[ -f "$target_file" ]]; then
        dup_suff=".$(date -r "$target_file" +"$TIME_TEMPLATE")_$(gen_rnd_string_az09 "6").bak"
    else
        dup_suff=".$(date +"$TIME_TEMPLATE")_$(gen_rnd_string_az09 "6").bak"
    fi

    local rsync_default_args=()
    build_rsync_defaults rsync_default_args "$grp_sparse" "$grp_hard_links"

    run_tool "$rule_tag" "$RSYNC_STDOUT_MAX_LINES" command rsync -a --backup --suffix="$dup_suff" "${rsync_default_args[@]}" -- "$src" "$target_file"
    rc=$?

    local -r source="${src@Q}"
    local -r suff="${dup_suff@Q}"
    log_classify "$(classify_rsync_rc "$rc")" "$rule_tag" \
        "$(_e 'File synchronized (old version saved with suffix $suff on change): $source -> $path')" \
        "$(_e 'File synchronization error (code $rc): $source')" \
        "$(_e 'rsync: warning (code $rc): $source')"
}

# Helper function to pack accumulated list of files into one .tar.gz
_pack_files_list() {
    local -r archive_path="$1"
    local -r rule_tag="$2"
    local -r grp_sparse="$3"
    shift 3
    local -r files=("$@")
    local rc cls

    if (( ${#files[@]} == 0 )); then
        return "$RC_RULE_OK"
    fi

    local tar_args=()
    # Saving full paths without leading / is done automatically.
    # Standard tar removes leading '/' itself and saves directory structure inside the archive.
    # Explicitly listed files are packed - excludes are NOT applied here.
    build_tar_defaults tar_args $grp_sparse
    run_tar_or_dry "$rule_tag" "$archive_path" \
        -czf "$archive_path" "${tar_args[@]}" "${files[@]}"
    rc=$?
    if (( DRY_RUN_FLAG )); then
        return "$RC_RULE_OK"
    fi

    local -r path="${archive_path@Q}"
    local -r cnt="${#files[@]}"
    log_classify "$(classify_tar_rc "$rc")" "$rule_tag" \
        "$(_e 'Files packed ($cnt items) into archive: $path')" \
        "$(_e 'tar error (code $rc): $path')" \
        "$(_e 'tar: warning (code $rc): $path')"
}

# Rule 7: Single files - pack all group files into one archive (overwrite)
file_archive_overwrite() {
    local -r src="$1"
    # Accumulate path in array, packing will happen at the end of group processing
    GROUP_ARCHIVE_FILES+=("$src")
    return "$RC_RULE_OK"
}

# Rule 8: Single files - pack all group files into one archive with date
file_archive_dated() {
    local -r src="$1"
    # Accumulate path in array, packing will happen at the end of group processing
    GROUP_ARCHIVE_FILES+=("$src")
    return "$RC_RULE_OK"
}

# Stub rule: error when directory falls into file-only group
dir_error_msg() {
    local -r src="$1"
    local -r dest="$2"

    local -r source="${src@Q}"
    local -r destination="${dest@Q}"

    log_msg "$LL_ERROR" \
        "$(_e 'Logical error: directory passed to file-only group $source (destination: $destination)')" \
        "dir_error_msg"
    return "$RC_RULE_ERR"
}

# Stub rule: error when single file falls into directory-only group
file_error_msg() {
    local -r src="$1"
    local -r dest="$2"
    log_msg "$LL_ERROR" \
        "$(_e 'Logical error: single file passed to directory-only group $source (destination: $destination)')" \
        "file_error_msg"
    return "$RC_RULE_ERR"
}

# ==============================================================================
# GROUP PROCESSING
# ==============================================================================

# Execute an external utility, routing stdout/stderr based on LOG_LEVEL,
# VERBOSE_FLAG, and QUIET_FLAG.
# Usage: run_tool <tag> <stdout_max_lines> <cmd> [args...]
run_tool() {
    local -r tag="$1"
    local -r stdout_max_lines="$2"
    shift 2

    # In quiet mode or at error level, silence both streams without creating FIFOs
    if (( QUIET_FLAG || LOG_LEVEL >= LL_ERROR )); then
        "$@" >/dev/null 2>&1
        return $?
    fi

    local fd_out fd_err
    local pid_out=""
    local pid_err=""
    local -i rc=0

    # Route stdout (only with VERBOSE_FLAG and level more detailed than warn)
    if (( VERBOSE_FLAG && LOG_LEVEL < LL_WARN )); then
        if (( LOG_LEVEL <= LL_DEBUG )); then
            exec {fd_out}> >(_stream_raw "$LL_EXEC" "$tag")
        else
            exec {fd_out}> >(_stream_limited "$LL_EXEC" "$tag" "stdout" "$stdout_max_lines")
        fi
        pid_out=$!
    else
        exec {fd_out}>/dev/null
    fi

    # Route stderr
    if (( LOG_LEVEL == LL_WARN )); then
        exec {fd_err}> >(_stream_limited "$LOG_LVL_IMPEXEC" "$tag" "stderr" "$STDERR_MAX_LINES")
        pid_err=$!
    elif (( LOG_LEVEL < LL_WARN )); then
        exec {fd_err}> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag")
        pid_err=$!
    else
        exec {fd_err}>/dev/null
    fi

    "$@" >&"$fd_out" 2>&"$fd_err"
    rc=$?

    exec {fd_out}>&- {fd_err}>&-

    [[ -n "$pid_out" ]] && wait "$pid_out" 2>/dev/null
    [[ -n "$pid_err" ]] && wait "$pid_err" 2>/dev/null

    return "$rc"
}

# Wrapper for tar with DRY_RUN_FLAG support.
# Arguments: <rule_tag> <archive_path> <tar arguments...>
run_tar_or_dry() {
    local -r rule_tag="$1"
    local -r archive_path="$2"
    shift 2

    if (( DRY_RUN_FLAG )); then
        local -r path="${archive_path@Q}"
        log_msg "$LL_INFO" \
            "$(_e 'Would create archive: $path')" \
            "$rule_tag"
        return 0
    fi

    run_tool "$rule_tag" $TAR_STDOUT_MAX_LINES command tar "$@"
}

classify_rsync_rc() {
    case "$1" in
        0)     echo "$RC_RULE_OK" ;;
        23|24) echo "$RC_RULE_WARN" ;;
        *)     echo "$RC_RULE_ERR" ;;
    esac
}

classify_tar_rc() {
    case "$1" in
        0) echo "$RC_RULE_OK" ;;
        1) echo "$RC_RULE_WARN" ;;
        *) echo "$RC_RULE_ERR" ;;
    esac
}

normalize_selected() {
    local -r tag='prepare'
    # Basic configuration validation
    if (( ${#AVAILABLE_GROUPS[@]} == 0 )); then
        fatal_exit "$(_ 'No groups defined in the script configuration.')"
    fi

    # If list is not specified, select all available (immediately with integer keys)
    if (( ${#SELECTED_GROUPS[@]} == 0 )); then
        SELECTED_GROUPS=("${AVAILABLE_GROUPS[@]}")
        local -r groups="${SELECTED_GROUPS[*]}"
        log_msg "$LL_INFO" \
            "$(_e 'Flag --group not set. All available groups selected: $groups')" \
            "$tag"
    else
        # Create a dictionary (associative array) for instant O(1) lookup.
        # Map both numeric key and text name to their numeric key.
        local -A group_lookup=()
        local idx name

        for idx in "${AVAILABLE_GROUPS[@]}"; do
            # Mapping 1: Numeric key -> Numeric key
            group_lookup["$idx"]="$idx"

            # Mapping 2: Text name -> Numeric key
            # Quotes inside brackets are critical for preserving spaces and Cyrillic
            name="${GROUP_DATA["${idx},name"]}"
            group_lookup["$name"]="$idx"
        done

        # Validation, translation to keys and deduplication
        local -a valid_ids=()
        local -A seen_ids=()
        local req resolved_id

        for req in "${SELECTED_GROUPS[@]}"; do
            # Reliable check for key existence (works with spaces and special characters)
            if [[ -n "${group_lookup["$req"]+x}" ]]; then
                resolved_id="${group_lookup["$req"]}"

                # Deduplication: add only if key hasn't been seen yet
                if [[ -z "${seen_ids["$resolved_id"]+x}" ]]; then
                    seen_ids["$resolved_id"]=1
                    valid_ids+=("$resolved_id")
                fi
            else
                log_msg "$LL_ERROR" \
                    "$(_e 'Requested group '$req' not found (neither by numeric key nor by name).')" \
                    "$tag"
                EXIT_CODE="$EC_ERROR"
            fi
        done

        # Final check and overwrite global array
        if (( ${#valid_ids[@]} == 0 )); then
            fatal_exit "$(_ 'None of the specified groups were found. Backup is impossible.')"
        fi

        # Overwrite array and protect it from accidental changes
        SELECTED_GROUPS=("${valid_ids[@]}")
        local -r groups="${SELECTED_GROUPS[*]}"
        log_msg "$LL_DEBUG" \
            "$(_e 'The following groups selected: $groups')"
    fi

    readonly SELECTED_GROUPS

    return 0
}

process_groups() {
    local -r tag='process'
    normalize_selected

    local grp destination items_count excludes_count
    local -i i
    for grp_idx in "${SELECTED_GROUPS[@]}"; do
        grp=${GROUP_DATA["${grp_idx},name"]}
        log_msg "$LL_INFO" "$(_e 'Start processing group: $grp')"

        if (( !GROUP_DATA["${grp_idx},enabled"] )); then
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: disabled group reached the handler')" \
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        local grp_dest="${GROUP_DATA["${grp_idx},dest"]}"
        local grp_dir_rule="${GROUP_DATA["${grp_idx},dir_rule"]}"
        local grp_file_rule="${GROUP_DATA["${grp_idx},file_rule"]}"
        local grp_sparse="${GROUP_DATA["${grp_idx},sparse"]}"
        local grp_hard_links="${GROUP_DATA["${grp_idx},hard_links"]}"
        local grp_items=()
        local grp_excludes=()

        destination="${grp_dest@Q}"

        i=0
        items_count="${GROUP_DATA["${grp_idx},items_count"]}"
        for (( i = 0; i < items_count; i++ )); do
            grp_items+=("${GROUP_ITEMS["${grp_idx},$i"]}")
        done
        excludes_count="${GROUP_DATA["${grp_idx},excludes_count"]}"
        for (( i = 0; i < excludes_count; i++ )); do
            grp_excludes+=("${GROUP_EXCLUDES["${grp_idx},$i"]}")
        done

        if ! normalize_path grp_dest; then
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: Target directory is empty or points to root: $destination')"\
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        local -i group_has_error=0
        local -i group_has_warning=0
        local -i rc=0

        # Check target directory (must exist beforehand and be writable)
        if [[ -z "$grp_dest" || ! -d "$grp_dest" ]]; then
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: target directory does not exist: $destination')" \
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        if [[ ! -w "$grp_dest" ]]; then
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: no write permission in target directory: $destination')" \
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        local rule
        # Check correctness of assigned rule functions
        case "$grp_dir_rule" in
            dir_sync_delete|dir_sync_update|dir_archive_overwrite|dir_archive_dated|dir_error_msg) ;;
            *)
                rule="$grp_dir_rule@Q"
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: unknown rule for directories specified $rule')" \
                    "$tag"
                EXIT_CODE="$EC_ERROR"
                continue
                ;;
        esac

        case "$grp_file_rule" in
            file_copy_overwrite|file_copy_duplicate|file_archive_overwrite|file_archive_dated|file_error_msg) ;;
            *)
                rule="$grp_file_rule@Q"
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: unknown rule for files specified $rule')" \
                    "$tag"
                EXIT_CODE="$EC_ERROR"
                continue
                ;;
        esac

        # Check for empty item list
        if (( ${#grp_items[@]} == 0 )); then
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: path list for backup is empty - this is a configuration error.')" \
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        if ! check_free_space "$grp_dest"; then
            local -r required="$((REQUIRED_FREE_KB/1024/1024))"
            log_msg "$LL_ERROR" \
                "$(_e 'Group $grp: insufficient free space in $destination (required >= $required GB)')" \
                "$tag"
            EXIT_CODE="$EC_ERROR"
            continue
        fi

        # Associative array for catching duplicate paths within a group
        declare -A seen_paths=()
        declare -A seen_basenames=()
        local GROUP_ARCHIVE_FILES=()

        for raw_item in "${grp_items[@]}"; do
            local item="$raw_item"
            local gitem
            if ! normalize_path item; then
                gitem="${raw_item@Q}"
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: empty or root string in grp_items list: $gitem')" \
                    "$tag"
                group_has_error=1
                continue
            fi
            gitem="${item@Q}"

            # Check for path duplication in config
            if [[ -v "seen_paths[$item]" ]]; then
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: logical error - path duplication in list: $gitem')" \
                    "$tag"
                group_has_error=1
                continue
            fi
            seen_paths["$item"]=1

            # Check source path existence
            if [[ ! -e "$item" ]]; then
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: source path does not exist: $gitem')" \
                    "$tag"
                group_has_error=1
                continue
            fi

            # Check read permissions
            if [[ ! -r "$item" ]]; then
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: no read permission: $gitem')" \
                    "$tag"
                group_has_error=1
                continue
            fi

            # Basename collision: two different files with the same name in one
            # group will give the same target in grp_dest. For rules
            # file_copy_* this is overwriting/ambiguous reference - fix error.
            if [[ -f "$item" ]] && [[ "$grp_file_rule" == file_copy_overwrite || "$grp_file_rule" == file_copy_duplicate ]]; then
                local item_base
                item_base="$(basename -- "$item")"
                if [[ -v "seen_basenames[$item_base]" ]]; then
                    local dest_path="$grp_dest/$item_base"
                    local -r path="${dest_path@Q}"
                    local -r seen="${seen_basenames[$item_base]@Q}"
                    log_msg "$LL_ERROR" \
                        "$(_e 'Group $grp: filename collision in file_copy_* - $gitem and $seen both result in $path')" \
                        "$tag"
                    group_has_error=1
                    continue
                fi
                seen_basenames["$item_base"]="$item"
            fi

            # Separate processing by entity type (directory vs regular file)
            if [[ -d "$item" ]]; then
                "$grp_dir_rule" "$item" "$grp_dest" grp_excludes "$grp_sparse" "$grp_hard_links" ||
                rc=$?
                (( group_has_warning |= (rc == RC_RULE_WARN) ))
                (( group_has_error   |= (rc != RC_RULE_OK && rc != RC_RULE_WARN) ))
            elif [[ -f "$item" ]]; then
                "$grp_file_rule" "$item" "$grp_dest" grp_excludes "$grp_sparse" "$grp_hard_links"
                rc=$?
                (( group_has_warning |= (rc == RC_RULE_WARN) ))
                (( group_has_error   |= (rc != RC_RULE_OK && rc != RC_RULE_WARN) ))
            else
                log_msg "$LL_ERROR" \
                    "$(_e 'Group $grp: unsupported file type (not directory and not regular file): $gitem')" \
                    "$tag"
                group_has_error=1
            fi
        done

        local target_archive=""
        if [[ "$grp_file_rule" == "file_archive_overwrite" && ${#GROUP_ARCHIVE_FILES[@]} -gt 0 ]]; then
            target_archive="$grp_dest/${grp}.tar.gz"
        elif [[ "$grp_file_rule" == "file_archive_dated" && ${#GROUP_ARCHIVE_FILES[@]} -gt 0 ]]; then
            target_archive="$grp_dest/${grp}_${TIMESTAMP}.tar.gz"
        fi

        if [[ -n "$target_archive" ]]; then
            _pack_files_list "$target_archive" "$grp_file_rule" "$grp_sparse" "${GROUP_ARCHIVE_FILES[@]}"
            rc=$?
            (( group_has_warning |= (rc == RC_RULE_WARN) ))
            (( group_has_error   |= (rc != RC_RULE_OK && rc != RC_RULE_WARN) ))
        fi

        unset seen_paths
        unset seen_basenames

        if (( group_has_error == 0 && group_has_warning == 0 )); then
            ((SUCCESS_GROUPS++))
            log_msg "$LL_INFO" "$(_e 'Group $grp completed successfully')"
        elif (( group_has_error == 0 )); then
            WARNINGS_SEEN=1
            log_msg "$LL_WARN" "$(_e 'Group $grp completed with warnings')"
        else
            EXIT_CODE="$EC_ERROR"
            log_msg "$LL_ERROR" "$(_e 'Group $grp completed with errors')"
        fi
    done
    return "$EC_SUCCESS"
}

# ==============================================================================
# LIFECYCLE
# ==============================================================================

# Validator predicate: checks that an option value is neither empty nor starts with '-'.
# In case of an error, it adds a description to the `parse_errors` array (from the `parse_args` scope).
# Returns 0 on success, 1 on error.
check_arg() {
    local -r opt="$1"
    local -r val="$2"

    if [[ -z "$val" || "$val" == -* ]]; then
        parse_errors+=("$(_e 'Option '\''$opt'\'' requires a valid argument (received: '\''$val'\'')')")
        return 1
    fi

    return 0
}

# Parsing and validation of command-line arguments using GNU getopt.
# If -h/--help is present, errors regarding option value are ignored,
# ensuring the help message remains accessible even when incomplete flags are provided.
# Color variables are empty at this stage; therefore, should a fatal_exit occur early,
# cleanup() will output FINAL_MESSAGE without any ANSI codes.
parse_args() {
    local -r tag="parse_args"
    # Invariant: before CLI parsing, the list of selected groups must be empty
    if (( ${#SELECTED_GROUPS[@]} > 0 )); then
        loacal -r list=${#SELECTED_GROUPS[@]}
        fatal_exit "$(_e 'Internal error: premature initialization of selected groups ($list).')"
    fi

    local parsed
    local -r short_opts="g:l:nqhtv"
    local -r long_opts="group:,log-level:,log-file:,lock-file:,acls:,list-groups,check-config,quiet,dry-run,no-color,verbose,help"

    if ! parsed=$(getopt -o "$short_opts" -l "$long_opts" -n "${BASH_SOURCE[0]##*/}" -- "$@" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "$tag")); then
	local ashort='-h' along='--help'
	fatal_exit "$(_e 'Command line syntax error. Use $ashort or $along for help.')"
    fi

    eval set -- "$parsed"

    local -a parse_errors=()
    local -i has_log_level=0
    local raw_log_level=""
    local -i has_acls=0
    local acls_val=""

    while true; do
        case "$1" in
            -g|--group)
                if check_arg "$1" "$2"; then
                    SELECTED_GROUPS+=("$2")
                fi
                shift 2
                ;;
            --list-groups)
                LIST_GROUPS_FLAG=1;
                shift
                ;;
            -n|--dry-run)
                DRY_RUN_FLAG=1
                shift
                ;;
            --acls)
                if check_arg "$1" "$2"; then
                    has_acls=1
                    acls_val="${2,,}"
                fi
                shift 2
                ;;
            -l|--log-level)
                if check_arg "$1" "$2"; then
                    has_log_level=1
                    raw_log_level="${2,,}"
                fi
                shift 2
                ;;
            -v|--verbose)
                VERBOSE_FLAG=1
                shift
                ;;
            -q|--quiet)
                QUIET_FLAG=1
                shift
                ;;
            --log-file)
                if check_arg "$1" "$2"; then
                    LOG_FILE="$2"
                fi
                shift 2
                ;;
            --no-color)
                NO_COLOR_FLAG=1
                shift
                ;;
            --lock-file)
                if check_arg "$1" "$2"; then
                    LOCK_FILE_CLI="$2"
                fi
                shift 2
                ;;
            -t|--check-config)
                CHECK_CONFIG_FLAG=1
                shift
                ;;
            -h|--help)
                SHOW_HELP_FLAG=1
                shift
                ;;
            --)
                shift
                break
                ;;
            *)
                fatal_exit "$(_e 'Internal argument parsing error: '$1'.')"
                ;;
        esac
    done

    # When help is requested, do not validate conflicts/values. Fix even extra
    # parameters (e.g., ACLS_MODE_FLAG) and immediately return control to main().
    if (( SHOW_HELP_FLAG )); then
        readonly NO_COLOR_FLAG SHOW_HELP_FLAG QUIET_FLAG VERBOSE_FLAG DRY_RUN_FLAG LOG_FILE LOCK_FILE_CLI ACLS_MODE_FLAG LOG_LEVEL LIST_GROUPS_FLAG CHECK_CONFIG_FLAG LOG_LVL_IMPEXEC
        return 0
    fi

    # Check for extra positional arguments
    if (( $# > 0 )); then
        parse_errors+=("$(_e 'unexpected positional argument '$1' (use -g or --group to specify a group)')")
    fi

    if (( has_acls )); then
        case "$acls_val" in
            on)  ACLS_MODE_FLAG=1 ;;
            off) ACLS_MODE_FLAG=0 ;;
            *)   parse_errors+=("$(_e 'invalid value for --acls: '$acls_val' (expected: on, off)')") ;;
        esac
    fi

    if (( has_log_level )); then
        case "$raw_log_level" in
            debug) LOG_LEVEL="$LL_DEBUG" ;;
            info)  LOG_LEVEL="$LL_INFO" ;;
            warn)  LOG_LEVEL="$LL_WARN" ;;
            error) LOG_LEVEL="$LL_ERROR" ;;
            *)     parse_errors+=("$(_e 'invalid log level: '$raw_log_level' (expected: debug, info, warn, error)')") ;;
        esac
    fi

    # If parsing errors have accumulated, output them as a single list separated by '; '
    if (( ${#parse_errors[@]} > 0 )); then
        local joined_errors=""
        local err
        for err in "${parse_errors[@]}"; do
            if [[ -n "$joined_errors" ]]; then
                joined_errors+="; $err"
            else
                joined_errors="$err"
            fi
        done
        fatal_exit "$(_e 'Command line parameter errors: $joined_errors.')"
    fi

    # Strict check for mutually exclusive options
    if (( CHECK_CONFIG_FLAG )); then
        if (( DRY_RUN_FLAG || LIST_GROUPS_FLAG || QUIET_FLAG || ${#LOG_FILE} > 0 )); then
            fatal_exit "$(_ 'Option -t/--check-config is incompatible with -n/--dry-run, --list-groups, --log-file, and -q/--quiet.')"
        fi
        if (( LOG_LEVEL >= LL_ERROR )); then
            fatal_exit "$(_ 'Option -t/--check-config is meaningless with log level error (all validation messages will be suppressed).')"
        fi
    fi

    if (( QUIET_FLAG )); then
        if (( VERBOSE_FLAG )); then
            fatal_exit "$(_ 'Options -q/--quiet and -v/--verbose are mutually exclusive. Use -h or --help for help.')"
        fi
        if (( has_log_level && LOG_LEVEL < LL_ERROR )); then
            fatal_exit "$(_ 'Option -q/--quiet is incompatible with log level more detailed than error. Use -h or --help for help.')"
        fi
        LOG_LEVEL=$LL_ERROR
    elif (( ! has_log_level )); then
        if (( VERBOSE_FLAG )); then
            LOG_LEVEL="$LL_INFO"
        elif (( DRY_RUN_FLAG && LOG_LEVEL > LL_INFO )); then
            LOG_LEVEL="$LL_INFO"
        fi
    elif (( LOG_LEVEL > LL_INFO )); then
        if (( DRY_RUN_FLAG && LOG_LEVEL >= LL_ERROR )); then
            fatal_exit "$(_ 'Option -n/--dry-run is meaningless with log level error (all action messages will be suppressed).')"
        fi
        if (( VERBOSE_FLAG )); then
            log_write "$LL_WARN" \
                "$(_ 'Log level higher than info is set with active -v/--verbose: some messages will be suppressed.')" \
                "$tag" 0
        fi
        if (( DRY_RUN_FLAG )); then
            log_write "$LL_WARN" \
                "$(_ 'Log level higher than info is set with active -n/--dry-run: informational messages about actions will be suppressed.')" \
                "$tag" 0
        fi
    fi

    # Ensure it reaches stderr level (LOG_LEVEL >= LL_WARN) and is displayed (not in -q mode)
    LOG_LVL_IMPEXEC=$(( LOG_LEVEL >= LL_ERROR ? LL_ERROR : LL_ER_EXEC ))

    # Fix immutability of parsed parameters
    # (readonly for SELECTED_GROUPS is set after deduplication in init_environment)
    readonly QUIET_FLAG VERBOSE_FLAG DRY_RUN_FLAG NO_COLOR_FLAG SHOW_HELP_FLAG LOG_FILE \
                LOCK_FILE_CLI ACLS_MODE_FLAG LOG_LEVEL LOG_LVL_IMPEXEC LIST_GROUPS_FLAG CHECK_CONFIG_FLAG

    return 0
}

load_gettext_lib() {
    local -r script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd -P)" || \
        fatal_config "$(_e 'Failed to determine script directory: $dir')"

    if [[ -d "$script_dir/locale" ]]; then
        export TEXTDOMAINDIR="$script_dir/locale"
    elif [[ -d "$HOME/.local/share/locale" ]]; then
        export TEXTDOMAINDIR="$HOME/.local/share/locale"
    else
        export TEXTDOMAINDIR="/usr/share/locale"
    fi

    export TEXTDOMAIN="$APP_NAME"

    if [[ -r /usr/bin/gettext.sh ]]; then
        . /usr/bin/gettext.sh
    else
        gettext() {
            printf '%s' "$1"
        }

        eval_gettext() {
            local text="$1"
            local varname value
            while [[ "$text" =~ (\$(\{([a-zA-Z_][a-zA-Z0-9_]*)\}|([a-zA-Z_][a-zA-Z0-9_]*))) ]]; do
                local full_match="${BASH_REMATCH[1]}"
                varname="${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}"
                value="${!varname-}"
                text="${text//"$full_match"/$value}"
            done
            printf '%s' "$text"
        }

        ngettext() {
            if [[ "$3" -eq 1 ]] 2>/dev/null; then
                printf '%s' "$1"
            else
                printf '%s' "$2"
            fi
        }

        eval_ngettext() {
            if [[ "$3" -eq 1 ]] 2>/dev/null; then
                eval_gettext "$1"
            else
                eval_gettext "$2"
            fi
        }
    fi

    _() {
        gettext "$1"
    }

    _e() {
        eval_gettext "$1"
    }

    _n() {
        ngettext "$1" "$2" "$3"
    }

    _ne() {
        eval_ngettext "$1" "$2" "$3"
    }
}

# Check basic environment requirements before starting work
# Color variables are empty at this stage, so early fatal_exit
# will output FINAL_MESSAGE without ANSI codes in cleanup().
check_environment() {
    if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
        local -r ver="${BASH_VERSION:-unknown}"
        fatal_exit "$(_e 'Bash version 4.4 or higher is required (current: $ver).')"
    fi
    local util
    if ! command -v getopt >/dev/null 2>&1; then
	util='getopt'
        fatal_exit "$(_e 'Required utility not found: $util')"
    fi

    # GNU getopt always returns code 4 when called with -T
    local rc=0
    getopt -T >/dev/null 2>&1 || rc=$?
    if (( rc != 4 )); then
        fatal_exit "$(_ 'GNU getopt is required (incompatible version installed).')"
    fi
    return 0
}

init_environment() {
    # Lock: resolve path, prepare directory, acquire lock.
    # Placed FIRST to prevent parallel runs from corrupting LOG_FILE
    # and creating race conditions during initialization.
    local lock_path
    if [[ -n "$LOCK_FILE_CLI" ]]; then
        lock_path="$LOCK_FILE_CLI"
    else
        lock_path="$(default_lock_file)"
    fi
    LOCK_FILE="$lock_path"
    readonly LOCK_FILE

    local lock_dir util path
    lock_dir="$(dirname "$LOCK_FILE")"
    if [[ ! -d "$lock_dir" ]]; then
        # Explicit path from CLI - do not create, it's the user's responsibility.
        if [[ -n "$LOCK_FILE_CLI" ]]; then
	    path="${lock_dir@Q}"
            fatal_exit "$(_e 'Directory for lock file does not exist: $path')"
        fi
        # Default path (XDG) - create according to XDG convention.
        mkdir -p "$lock_dir" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "lock") \
            || fatal_exit "$(_e 'Failed to create directory for lock file: ${lock_dir@Q}')"
    fi

    if ! command -v flock >/dev/null 2>&1; then
        fatal_exit "$(_ 'Required utility not found: $util')"
    fi

    local err_file
    err_file="$(mktemp)"
    if ! { exec {LOCK_FD}>>"$LOCK_FILE"; } 2>"$err_file"; then
        local err_msg=$(<"$err_file")
        rm -f "$err_file"
        [[ -n "$err_msg" ]] && log_multiline "$LL_ERROR" "$err_msg" "lock"
        fatal_exit "$(_e 'Failed to open lock file: ${LOCK_FILE@Q}')"
    fi
    rm -f "$err_file"

    if ! flock -n "$LOCK_FD"; then
        local holder_pid=""
        holder_pid="$(cat "$LOCK_FILE" 2>/dev/null)" || holder_pid=""
        if [[ -z "$holder_pid" ]]; then
            holder_pid="?"
        fi
	path="${LOCK_FILE@Q}"
        fatal_exit "$(_e 'Script is already running (lock file: $path, PID: $holder_pid).')"
    fi

    # Lock acquired - overwrite with our own PID
    : > "$LOCK_FILE" 2>/dev/null || true
    printf '%s\n' "$$" >&"$LOCK_FD"

    # Check and prepare log file if --log-file is used
    if [[ -n "$LOG_FILE" ]]; then
        local log_dir
        log_dir="$(dirname "$LOG_FILE")"
        if [[ ! -d "$log_dir" ]]; then
	    path="${log_dir@Q}"
            fatal_exit "$(_e 'Directory for log file does not exist: $path')"
        fi
        if ! touch "$LOG_FILE" 2> >(_stream_raw "$LOG_LVL_IMPEXEC" "log_file") || [[ ! -w "$LOG_FILE" ]]; then
            path="${LOG_FILE@Q}"
            fatal_exit "$(_e 'No permissions to create or write to log file: $path')"
        fi
        LOG_FILE_READY=1
    fi
    readonly LOG_FILE_READY

    log_msg "$LL_INFO" "$(_e 'Backup script started ($TIMESTAMP)')"

    # Check for system utilities
    if ! command -v rsync >/dev/null 2>&1; then
	util='rsync'
        fatal_exit "$(_e 'Required utility not found: $util')"
    fi
    if ! command -v tar >/dev/null 2>&1; then
	util='tar'
        fatal_exit "$(_e 'Required utility not found: $util')"
    fi

    # LC_ALL=C disables help translation, grep searches for none-fail mode support
    if LC_ALL=C command mv --help 2>&1 | grep -q 'none-fail'; then
        MV_CMD_IS_MODERN=1
    fi
    readonly MV_CMD_IS_MODERN

    # Mount partitions from config
    if ! mount_points; then
        fatal_exit "$(_'Partition mounting failed (see log for details).')"
    fi

    return 0
}

close_lock() {
    # LOCK_FD might be uninitialized (remaining "") if fatal_exit
    # is triggered within init_environment before the lock is acquired
    # (e.g., the directory for the lock file does not exist, flock is unavailable,
    # the file cannot be opened, or the script is already running). In such cases,
    # close_lock is called from cleanup (via trap EXIT) - and it should
    # silently do nothing.
    # Therefore, the check using :- (rather than just "$LOCK_FD") is intentional;
    # despite Rule 1, this is not a case of masking a typo, but rather
    # handling a legitimate state: "the lock was never acquired."
    if [[ -n "${LOCK_FD:-}" ]]; then
        exec {LOCK_FD}>&-
    fi
    return 0
}

cleanup() {
    local tag
    local -r current_rc="$?"

    if (( current_rc != EC_SUCCESS && EXIT_CODE == EC_SUCCESS )); then
        EXIT_CODE="$current_rc"
    fi

    tag='umount'
    # Gentle unmounting of partitions mounted by this run
    if (( ${#MOUNTED_BY_SCRIPT[@]} > 0 )); then
        local mp part
        for mp in "${MOUNTED_BY_SCRIPT[@]}"; do
            if mountpoint -q "$mp" 2>/dev/null; then
                part="${mp@Q}"
                if (( DRY_RUN_FLAG )); then
                    log_msg "$LL_INFO" "$(_e 'Partition would have been unmounted: $part')" "$tag"
                else
                    if umount "$mp" 2>/dev/null; then
                        log_msg "$LL_INFO" "$(_e 'Partition successfully unmounted: $part')" "$tag"
                    else
                        log_msg "$LL_WARN" "$(_e 'Failed to unmount partition (device busy): $part')" "$tag"
                        if (( EXIT_CODE == EC_SUCCESS )); then
                            EXIT_CODE="$EC_ERROR"
                        fi
                    fi
                fi
            fi
        done
    fi

    # Determine level, status color, and final message text
    # If EXIT_CODE is already EC_FATAL (called by fatal_exit), keep the original FINAL_MESSAGE
    # Determine level and status color (instead of manual string assembly)
    local summary_lvl="$LL_ERROR"
    local status_color="$RED"

    if (( EXIT_CODE == EC_FATAL )); then
        summary_lvl="$LL_ERROR"
        status_color="$RED"
    elif (( EXIT_CODE == EC_ERROR && SUCCESS_GROUPS == 0 )); then
        EXIT_CODE="$EC_FATAL"
        summary_lvl="$LL_ERROR"
        status_color="$RED"
        FINAL_MESSAGE="$(_e 'CRITICAL ERROR (code $EC_FATAL): None of the selected groups were successfully saved.')"
    elif (( EXIT_CODE == EC_CFG_WARN || EXIT_CODE == EC_CFG_ERR)); then
        summary_lvl="$LL_ERROR"
        status_color="$RED"
    elif (( EXIT_CODE == EC_ERROR )); then
        summary_lvl="$LL_WARN"
        status_color="$YELLOW"
        FINAL_MESSAGE="$(_e 'COMPLETED WITH ERRORS (code $EC_ERROR): Successfully saved groups: $SUCCESS_GROUPS.')"
    elif (( EXIT_CODE == EC_SUCCESS && WARNINGS_SEEN )); then
        EXIT_CODE="$EC_WARNING"
        summary_lvl="$LL_WARN"
        status_color="$YELLOW"
        FINAL_MESSAGE="$(_e 'COMPLETED WITH WARNINGS (code $EC_WARNING): successfully saved groups: $SUCCESS_GROUPS, but there were warnings.')"
    elif (( EXIT_CODE == EC_SUCCESS )); then
        summary_lvl="$LL_INFO"
        status_color="$GREEN"
        if (( CHECK_CONFIG_FLAG ));then
            local -r groups="${#AVAILABLE_GROUPS[@]}"
            FINAL_MESSAGE="$(_e 'SUCCESS (code $EC_SUCCESS): Config loaded. Groups: $groups.')"
        else
            FINAL_MESSAGE="$(_e 'SUCCESS (code $EC_SUCCESS): All selected groups saved ($SUCCESS_GROUPS).')"
        fi
    else
        summary_lvl="$LL_ERROR"
        status_color="$RED"
        FINAL_MESSAGE="$(_e 'ABORTED OR UNEXPECTED ERROR (code $EXIT_CODE).')"
    fi

    # Output the result in all cases, except for successful execution without --dry-run in quiet mode (-q)
    (( QUIET_FLAG && EXIT_CODE == EC_SUCCESS && !DRY_RUN_FLAG )) || \
        log_write "$summary_lvl" "$FINAL_MESSAGE" "SUMMARY" $(( DRY_RUN_FLAG )) "$status_color"

    close_lock
    exit "$EXIT_CODE"
}

fatal_exit() {
    FINAL_MESSAGE="$1"
    exit "$EC_FATAL"
}

fatal_config() {
    FINAL_MESSAGE="$1"
    exit "$EC_CFG_ERR"
}

# Usage help
usage() {
    local -r exit_code="${1}"
    local -r script_name="$(basename "${BASH_SOURCE[0]}")"

    local -r lock_name="${script_name}.lock" # TODO: decide later
    local incomp val cnt exclude param arg params util arch level ret code path output
    # Main header and usage syntax
    printf '%b%s%b\n\n' "$GREEN" "$(_ 'Automatic backup script (for cron and manual execution).')" "$NOFORMAT"
    printf '%b%s%b\n' "$YELLOW" "$(_ 'Usage:')" "$NOFORMAT"
    printf '    %s %s\n\n' "$script_name" "$(_ '[OPTIONS]')"
    printf '%b%s%b\n' "$YELLOW" "$(_ 'Options:')" "$NOFORMAT"

    # Option: -g, --group
    arg='--list-groups'
    printf '    %b-g, --group=<%s|%s>%b\n' "$CYAN" "$(_ 'name')" "$(_ 'index')" "$NOFORMAT"
    printf '        %b\n' "$(_e \
'Select a backup group by name or numeric index (as shown by $arg). Can
        be specified multiple times.')"
    printf '        %b\n\n' "$(_ 'Default: backup all available groups.')"

    printf '    %b--list-groups%b\n' "$CYAN" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Display list of groups.')"
    incomp='--check-config'
    printf '        %s\n\n' "$(_e 'Incompatible with $incomp.')"

    # Option: -n, --dry-run
    printf '    %b-n, --dry-run%b\n' "$CYAN" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Dry run: show what would be done without side effects.')"
    util='rsync'
    param='-n'
    arg='--delete'
    arch='tar'
    printf '        %s\n' "$(_e \
'$util receives $param (files are not written, $arg does not trigger),
        $arch is not executed (instead writes "would create archive: <path>").')"
    param='--log-level'
    arg='--quiet'
    level='info'
    printf '        %s\n' "$(_e 'If $param is not explicitly set and $arg is not specified,
        automatically sets level to $level.')"
    incomp='--log-level=error'
    printf '        %s\n' "$(_e 'Incompatible with $incomp.')"
    output='DRY-RUN'
    printf '        %s\n' "$(_e \
'Each log line is marked with [$output] prefix, final
        message is displayed even on success.')"
    param='--log-file=/path'
    arg='--verbose'
    level='--log-level'
    printf '        %s\n' "$(_e \
'When running with $param the final message is duplicated to stdout
        on success and to stderr on error or warning, and when
        used together with $arg duplicates all output to stdout/stderr
        at the specified $level.')"

    incomp='--check-config'
    printf '        %s\n\n' "$(_e 'Incompatible with $incomp.')"

    # Option: --acls
    printf '    %b--acls=<on|off>%b\n' "$CYAN" "$NOFORMAT"
    printf '        %s\n' "$(_ \
'Save POSIX ACL and extended attributes (xattr) during copying
        and archiving. Default: on.')"
    util='rsync'
    arch='tar'
    printf '        %s\n' "$(_e \
'The off value only makes sense if the target filesystem does not support
        ACL/xattr (FAT, exFAT, some NFS mounts) - otherwise $util
        will fail with an error, and $arch will silently lose attributes.)')"

    printf '        %s\n\n' "$(_ \
'For correct ACL operation the target filesystem must be ext4/xfs/btrfs.')"

    # Option: -l, --log-level
    printf '    %b-l, --log-level=<%s>%b\n' "$CYAN" "$(_ 'level')" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Minimum importance level for message output.')"
    printf '        %s\n' "$(_ 'Allowed values: debug, info, warn, error (default: warn).')"

    util='rsync'
    arch='tar'
    val="$STDERR_MAX_LINES"
    printf '        %s\n' "$(_e 'Affects both the script'\''s own messages and $util/$arch output:')"
    printf '          %s\n' "$(_e 'warn  - shows up to $val lines of stderr from $util/$arch;')"
    param='--verbose'
    val="$RSYNC_STDOUT_MAX_LINES"
    cnt="$TAR_STDOUT_MAX_LINES"
    printf '          %s\n' "$(_e \
'info  - shows all stderr from $util/$arch; with $param also
                  shows stdout (up to $val lines for $util
                  and up to $cnt lines for $arch);')"
    util='rsync'
    arch='tar'
    param='--verbose'
    printf '          %s\n' "$(_e \
'debug - shows all stderr from $util/$arch, and with $param -
                  all stdout without truncation.')"
    util='rsync'
    arch='tar'
    level='--log-level=error'
    arg='-l debug'
    printf '        %b%s%b %s\n\n' "$YELLOW" "$(_ 'Warning:')" "$NOFORMAT" "$(_e \
'with $level stderr for $util/$arch is not shown
        at all; use $arg for debugging.')"

    # Option: -v, --verbose
    printf "    %b-v, --verbose%b\n" "$CYAN" "$NOFORMAT"
    util='rsync'
    arch='tar'
    arg='-v'
    printf "        %s\n" "$(_e \
'Verbose output: enables progress/file list output for
        $util/$arch ($arg).')"
    param='--log-level'
    printf "        %s\n" "$(_e 'If $param is not explicitly set, raises logging level to info.')"
    param='--log-level=debug'
    arg='-i --stats'
    params='--totals --warning=all'
    util='rsync'
    arch='tar'
    printf "        %s\n" "$(_e \
'With $param additionally enables $arg for $util
        and $params for $arch.')"

     param='--log-file=/path'
     arg='--dry-run'
     level='--log-level'
    printf '        %s\n' "$(_e \
'When used together with $param and $arg
        duplicates all output to stdout/stderr at the specified $level.')"
    incomp='--quiet'
    printf '        %s\n\n' "$(_e 'Incompatible with $incomp.')"

    # Option: -q, --quiet
    printf '    %b-q, --quiet%b\n' "$CYAN" "$NOFORMAT"
    param='--dry-run'
    printf '        %s\n' "$(_e \
'Quiet mode: disable all intermediate logs (only 1
        final message is displayed on error or warning, on success
        nothing is displayed except in $param mode).')"
    param='--log-file'
    printf '        %s\n' "$(_e \
'Works the same whether outputting to terminal or writing
        to $param (in this case terminal is silent, and only one
        final message may be written to the file).')"
    incomp='--check-config'
    printf '        %s\n' "$(_e 'Incompatible with $incomp.')"

    param='--log-level=error'
    arg='--verbose'
    level='error'
    params='debug, info, warn'
    printf '        %b%s%b %s\n\n' "$YELLOW" "$(_ 'Warning:')" "$NOFORMAT" "$(_e \
'sets $param; incompatible with $arg
        and with explicit setting of more detailed then $level level ($params).')"

       # Option: --log-file
    printf '    %b--log-file=<%s>%b\n' "$CYAN" "$(_ 'path')" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Write logs to specified file instead of terminal.')"
    output='/info -> stdout, warn/error -> stderr'
    printf '        %s\n' "$(_e 'Default: output to terminal ($output).')"
    param='NO_COLOR'
    arg='--no-color'
    printf '        %s\n' "$(_e \
'Ignores both $arg and environment variable $param - output
        to file is always without ANSI codes.')"
    incomp='--check-config'
    printf '        %s\n' "$(_e 'Incompatible with $incomp.')"
    param='--log-file=/path'
    code="$EC_FATAL"
    printf '        %b%s%b %s\n\n' "$RED" "$(_ 'Warning:')" "$NOFORMAT" "$(_e \
'running with $param without
        write permissions to the file will exit with code $code.')"

    printf '        %b%s%b\n' "$YELLOW" "$(_ 'Log rotation:')" "$NOFORMAT"
    param='--log-file=/path'
    path='/etc/logrotate.d/backup'
    printf "        %s\n" "$(_e \
'With $param the script writes to file without rotation. For automatic
        rotation configure logrotate, for example $path:')"
    printf '%s\n\n' \
'            /var/log/backup.log {
                weekly
                rotate 8
                compress
                missingok
                notifempty
                copytruncate
            }'

    # Option: --no-color
    printf '    %b--no-color%b\n' "$CYAN" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Completely disable colored output.')"
    param='NO_COLOR'
    printf '        %s\n\n' "$(_e \
'Default: determined by the value of environment variable $param.')"

    # Option: --lock-file
    printf '    %b--lock-file=<%s>%b\n' "$CYAN" "$(_ 'path')" "$NOFORMAT"
    printf '        %s\n' "$(_ 'Override lock file path (protection against parallel execution).')"
    printf '        %s\n' "$(_ 'Default:')"

    path="/run/$lock_name"
    path="${path@Q}"
    printf '          %s\n' "$(_e 'root    - $path')"
    path="\${XDG_STATE_HOME:-\$HOME/.local/state}/$lock_name"
    path="${path@Q}"
    printf '          %s\n' "$(_e 'non-root - $path')"
    printf '        %b%s%b %s\n' "$YELLOW" "$(_ 'Warning:')" "$NOFORMAT" "$(_ \
'parallel runs with DIFFERENT lock file paths
        do NOT block each other. Responsibility for consistency lies with
        the user.')"
    printf '        %s\n\n' "$(_ \
'Empty lock file after completion is normal; it does not mean that someone
        is working.')"

    # Option: -t, --check-config
    printf '    %b-t, --check-config%b\n' "$CYAN" "$NOFORMAT"
    ret="$EC_SUCCESS"
    code="$EC_CFG_ERR"
    printf '        %s\n' "$(_e \
'Check configuration file correctness and exit ($ret - no errors,
        $code - errors found).')"
    printf '        %s\n' "$(_ \
'Does not acquire lock file and does not check existence of
        source paths or mount points.')"
    local -r p1='--dry-run'
    local -r p2='--list-groups'
    local -r p3='--log-file'
    local -r p4='--quiet'
    printf '        %s\n\n' "$(_e 'Incompatible with $p1, $p2, $p3 and $p4.')"

    # Option: -h, --help
    printf '    %b-h, --help%b\n' "$CYAN" "$NOFORMAT"
    printf '        %s\n\n' "$(_ 'Show this help and exit.')"

    # Return codes section
    printf '%b%s%b\n' "$YELLOW" "$(_ 'Return codes:')" "$NOFORMAT"
    printf '    %s   - %s\n' "$EC_SUCCESS" "$(_ \
'All selected groups successfully saved without errors.
          Or help was displayed.')"
    printf '    %s   - %s\n' "$EC_WARNING" "$(_ 'No errors, but there were warnings (rsync 23/24, tar 1).')"
    param='-t/--check-config'
    printf '    %s   - %s\n' "$EC_CFG_WARN" "$(_e \
'With $param some groups loaded from config were read with
          errors, but at least 1 group was loaded.')"
    printf '    %s   - %s\n' "$EC_ERROR" "$(_ \
'Some operations finished with errors, but at least 1 group was saved
          without errors.')"
    printf '    %s   - %s\n' "$EC_CFG_ERR" "$(_ 'Configuration loading/parsing error.')"
    printf '    %s - %s\n\n' "$EC_FATAL" "$(_ \
'Critical error (CLI error, no rsync/tar, mount failure,
          or 0 successful groups).')"

    # Exclusions section
    printf '%b%s%b\n' "$YELLOW" "$(_ 'Exclusions:')" "$NOFORMAT"
    exclude='exclude = *'
    exclude="${exclude@Q}"
    printf '    %s\n' "$(_e \
'Global $exclude apply to recursive operations (rsync and tar for
    directories).')"
    val='item = *'
    val="${val@Q}"
    printf '    %s\n\n' "$(_e 'Exclusions do not apply to files explicitly listed in $val.')"

    # Examples section
    printf '%b%s%b\n' "$YELLOW" "$(_ 'Usage examples:')" "$NOFORMAT"
    printf '    # %s\n    %s\n\n' "$(_ 'Backup all groups with terminal output')" \
        "$script_name"
    printf '    # %s\n    %s --group=home --quiet --log-file=/var/log/backup.log\n\n' "$(_ \
'Backup specific groups in quiet mode with only final
    # message on error/warning written to file (convenient for cron)')" \
        "$script_name"
    printf '    # %s\n    %s -g configs -g projects -l info\n' "$(_ \
'Manual run with verbose terminal output (supports spaces and
    # short flags)')" \
        "$script_name"

    trap - EXIT
    exit "$exit_code"
}

main() {
    load_gettext_lib

    NO_GROUP_NAME="$(_ '<No Name>')"
    readonly NO_GROUP_NAME

    check_environment
    parse_args "$@"
    setup_colors

    if (( SHOW_HELP_FLAG )); then
        usage "$EC_SUCCESS"
    fi

    if (( CHECK_CONFIG_FLAG )); then
        test_config
    fi

    load_config "$BOOL_YES"

    if (( LIST_GROUPS_FLAG )); then
        local -a items=()
        if (( ${#AVAILABLE_GROUPS[@]} > 0 )); then
            for grp_idx in "${AVAILABLE_GROUPS[@]}"; do
                get_group_items "$grp_idx" items
                printf "  ${BLUE}[%+2s]${NOFORMAT}    \"${GREEN}%s${NOFORMAT}\" (%s)\n" "$grp_idx" "${GROUP_DATA["${grp_idx},name"]}" "${GROUP_DATA["${grp_idx},dest"]}"
            done
        fi
        trap - EXIT
        exit "$EC_SUCCESS"
    fi

    init_environment
    process_groups
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    trap cleanup EXIT
    main "$@"
fi
