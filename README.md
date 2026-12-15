# backup-gs-util

Automatic backup script for cron and manual execution.

This utility provides a robust way to manage backups of specified groups using `rsync` and `tar`. It supports dry-run modes, detailed logging, ACL preservation, and configuration checks.

## Features

- **Group-based backups**: Configure and backup specific groups of files/directories.
- **Dry-run mode**: Simulate backups without making any changes.
- **Logging**: Flexible logging levels (`debug`, `info`, `warn`, `error`) with support for file output and log rotation.
- **ACL & xattr support**: Preserve POSIX ACLs and extended attributes (requires compatible filesystems like ext4/xfs/btrfs).
- **Concurrency protection**: Uses lock files to prevent parallel execution issues.
- **Configuration validation**: Check config file correctness before running backups.
- **Cron-friendly**: Quiet mode and file logging options designed for automated tasks.

## Requirements

- Bash
- `rsync`
- `tar`
- GNU coreutils

## Installation

1. Clone the repository or download the script:
```bash
    git clone https://github.com/yourusername/backup-gs-util.git
    cd backup-gs-util
```

2. Make the script executable:
```bash
    chmod +x backup-gs-util.sh
```

3. (Optional) Move to a directory in your PATH:
```bash
    sudo mv backup-gs-util.sh /usr/local/bin/backup-gs-util
```

4. Create and set up the configuration file. Its expected location depends on how the script is installed and run:
   * **Installed in a `bin/` directory** (e.g., `/usr/local/bin` or `~/.local/bin`):
     * When run as **root**: `/etc/backup-gs-util/backup-gs-util.conf`
     * When run as a **regular user**: `~/.config/backup-gs-util/backup-gs-util.conf` (or `$XDG_CONFIG_HOME/backup-gs-util/backup-gs-util.conf` if set)
   * **Run from any other directory** (e.g., directly from the cloned repository): in the same directory as the script, named `<script_name>.conf` (e.g., `backup-gs-util.conf`).


## Usage

Script execution:
```bash
    ./backup-gs-util.sh [OPTIONS]
```

### Options

| Option | Description |
| :--- | :--- |
| `-g, --group=<name\|index>` | Select a backup group by name or numeric index (as shown by `--list-groups`). Can be specified multiple times. Default: all available groups. |
| `--list-groups` | Display list of configured groups. Incompatible with `--check-config`. |
| `-n, --dry-run` | Show what would be done without side effects. Incompatible with `--check-config`. |
| `--acls=<on\|off>` | Save POSIX ACL and extended attributes. Default: `on`. |
| `-l, --log-level=<level>` | Minimum importance level: `debug`, `info`, `warn`, `error` (default: `warn`). |
| `-v, --verbose` | Enable verbose output (progress/file list for `rsync`/`tar`). Incompatible with `--quiet`. |
| `-q, --quiet` | Disable intermediate logs. Only final message on error/warning. Incompatible with `--check-config`. |
| `--log-file=<path>` | Write logs to specified file. Ignores color settings. Incompatible with `--check-config`. |
| `--no-color` | Disable colored output. Default depends on `NO_COLOR` env var. |
| `--lock-file=<path>` | Override lock file path. Default: `/run/backup-gs-util.lock` (root) or `$XDG_STATE_HOME/...` (non-root). |
| `-t, --check-config` | Check configuration file correctness and exit. Incompatible with `--dry-run`, `--list-groups`, `--log-file`, `--quiet`. |
| `-h, --help` | Show help and exit. |


## Configuration

The configuration file uses an INI-like format consisting of a `[global]` section and one or more `[group:<name>]` sections.

### Syntax Rules

* **Comments:** Lines starting with `#` or `;` are ignored. Inline comments are supported on section headers.
* **Key-value pairs:** Written as `key = value`. Leading and trailing whitespace around keys and values is trimmed.
* **Quotes:** Symmetric surrounding quotes on values (e.g., `"/mnt/bk_377/"`) are automatically stripped.
* **Repeatable keys:** Keys such as `mount_point`, `exclude`, and `item` can be specified multiple times to define lists.
* **Booleans:** Options like `enabled`, `sparse`, and `hard_links` accept `1`/`0`, `true`/`false`, or `yes`/`no` (case-insensitive).

---

### `[global]` Section

Defines global settings applied across all backup groups.

| Key | Type | Required | Description |
| :--- | :--- | :--- | :--- |
| `mount_point` | Path (repeatable) | TODO | Target mount point(s) checked before running backups. TODO: specify exact verification behavior. |
| `exclude` | Pattern (repeatable) | No | Global exclude patterns passed to `rsync`/`tar` and merged with group-level excludes. |

---

### `[group:<name>]` / `[group]` Section

Defines a backup group. Specifying `<name>` is optional, though recommended for easier selection via `-g, --group`. If omitted (`[group]`), an automatic name containing the group's sequential numeric index is generated. You can target any group by its name or by its numeric index (see `--list-groups`).

| Key | Type | Required | Description |
| :--- | :--- | :--- | :--- |
| `enabled` | Boolean | No | Whether the group is active. Disabled groups (`0`, `false`, `no`) are skipped. Default: `true` (TODO: verify default). |
| `dest` | Path | Yes | Destination directory where backups for this group are stored. |
| `item` | Path (repeatable) | Yes | Source file(s) or directory(ies) to back up. |
| `dir_rule` | String | TODO | Backup rule applied to directories (e.g., `dir_sync_update`, `dir_sync_delete`, `dir_archive_overwrite`). TODO: list all supported rules and default value. |
| `file_rule` | String | TODO | Backup rule applied to individual files (e.g., `file_error_msg`). TODO: list all supported rules and default value. |
| `sparse` | Boolean | No | Handle sparse files efficiently (`rsync -S` / `tar -S`). Default: `false` (TODO: verify default). |
| `hard_links` | Boolean | No | Preserve hard links (`rsync -H`). Default: `false` (TODO: verify default). |
| `exclude` | Pattern (repeatable) | No | Group-specific exclude patterns merged with `[global]` excludes. |

---

### Example Configuration

```ini
# Global settings
[global]
mount_point = /mnt/bk
mount_point = "/mnt/bk_377/"
exclude = *.tmp
exclude = *.swp
exclude = cache/

[group:Personal Photos]
enabled = 1
dest = /mnt/bk/data
dir_rule = dir_sync_update
file_rule = file_error_msg
item = /home/my/photo

[group:Main Data (with delete)]
enabled = true
dest = /mnt/bk/data
dir_rule = dir_sync_delete
file_rule = file_error_msg
sparse = 1
hard_links = 1
item = /home/dds/store
item = /home/my/doc
item = /home/dds/lib

[group:Config Archive]
dest = /mnt/bk/data
dir_rule = dir_archive_overwrite
item = /home/dds/conf
item = /home/dds/web
exclude = .git/
exclude = *.bak

[group:Disabled Group]
enabled = no
dest = /mnt/bk/disabled
item = /tmp/nothing
```
## Configuration

The configuration file uses an INI-like format consisting of a `[global]` section and one or more `[group:<name>]` sections.

### Syntax Rules

* **Comments:** Lines starting with `#` or `;` are ignored. Inline comments are supported on section headers.
* **Key-value pairs:** Written as `key = value`. Leading and trailing whitespace around keys and values is trimmed.
* **Quotes:** Symmetric surrounding quotes on values (e.g., `"/mnt/bk_dir/"`) are automatically stripped.
* **Repeatable keys:** Keys such as `mount_point`, `exclude`, and `item` can be specified multiple times to define lists.
* **Booleans:** Options like `enabled`, `sparse`, and `hard_links` accept `1`/`0`, `true`/`false`, or `yes`/`no` (case-insensitive).

---

### `[global]` Section

Defines global settings applied across all backup groups.

| Key | Type | Required | Description |
| :--- | :--- | :--- | :--- |
| `mount_point` | Path (repeatable) | No | Target mount point(s) mounted before running backups. If the script has mounted this/these mount point(s), it will unmount them before finishing. |
| `exclude` | Pattern (repeatable) | No | Global exclude patterns passed to `rsync`/`tar` and merged with group-level excludes. |

---

### `[group:<name>]` Section

Defines a backup group. The `<name>` part is used to identify the group (e.g., via `-g, --group=<name>` or `--list-groups`).

> **Note:** At least one of `dir_rule` or `file_rule` must be specified (both can be set simultaneously). They define how each `item` is processed depending on whether it is a directory or a single file.

| Key | Type | Required | Description |
| :--- | :--- | :--- | :--- |
| `enabled` | Boolean | No | Whether the group is active. Disabled groups (`0`, `false`, `no`) are skipped. Default: `true`. |
| `dest` | Path | Yes | Destination directory where backups for this group are stored. |
| `item` | Path (repeatable) | Yes | Source file(s) or directory(ies) to back up. |
| `dir_rule` | String | Conditional\* | Backup rule applied when an `item` is a directory. Supported values: `dir_sync_delete`, `dir_sync_update`, `dir_archive_overwrite`, `dir_archive_dated` (see [Directory Rules](#directory-rules)). |
| `file_rule` | String | Conditional\* | Backup rule applied when an `item` is a single file. Supported values: `file_copy_overwrite`, `file_copy_duplicate`, `file_archive_overwrite`, `file_archive_dated` (see [File Rules](#file-rules)). |
| `sparse` | Boolean | No | Handle sparse files efficiently (`rsync -S` / `tar --sparse`). Default: `false`. |
| `hard_links` | Boolean | No | Preserve hard links (`rsync -H`). Default: `false`. |
| `exclude` | Pattern (repeatable) | No | Group-specific exclude patterns merged with `[global]` excludes. |

_\* At least one of `dir_rule` or `file_rule` is required per group._

#### Directory Rules (`dir_rule`)

* `dir_sync_delete` — Recursive copy/overwrite with removal of files missing in the source.
* `dir_sync_update` — Recursive copy/update of modified and new files only (no deletion).
* `dir_archive_overwrite` — Atomically pack the directory into an archive, overwriting the previous archive with the exact same name.
* `dir_archive_dated` — Atomically pack the directory into a new archive with the current date and time in the filename (without overwriting existing archives).

#### File Rules (`file_rule`)

* `file_copy_overwrite` — Copy the file, overwriting the existing copy at the destination.
* `file_copy_duplicate` — Copy the file, creating a dated duplicate if the file has changed.
* `file_archive_overwrite` — Pack all single files in the group into one shared archive, overwriting the previous archive.
* `file_archive_dated` — Pack all single files in the group into one shared archive with the current date and time in the filename.


---

### Example Configuration

```ini
# Global settings
[global]
mount_point = /mnt/bk
mount_point = "/mnt/bk_daily/"
exclude = *.tmp
exclude = *.swp
exclude = cache/

[group:Personal Photos]
enabled = 1
dest = /mnt/bk/data
dir_rule = dir_sync_update
file_rule = file_error_msg
item = /home/my/photo

[group:Main Data (with delete)]
enabled = true
dest = /mnt/bk/data
dir_rule = dir_sync_delete
file_rule = file_error_msg
sparse = 1
hard_links = 1
item = /home/common/store
item = /home/my/doc
item = /home/common/lib

[group:Config Archive]
dest = /mnt/bk/data
dir_rule = dir_archive_overwrite
item = /home/my/web_dev
exclude = .git/
exclude = *.bak

[group:Disabled Group]
enabled = no
dest = /mnt/bk/disabled
item = /tmp/nothing
```


## License
Copyright (C) 2026 Simon Litt <coding@1itt.net>
This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, version 3 of the License.
See [GNU GPL v3](https://www.gnu.org/licenses/gpl-3.0.html?spm=a2ty_o01.29997173.0.0.7a62c921BDESbA)
 for more details.
