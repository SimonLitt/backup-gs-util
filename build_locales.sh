#!/usr/bin/env bash
set -uo pipefail

# --- Configuration ---
# Domain name must match export TEXTDOMAIN="..." in your main script
DOMAIN="backup-gs-util"
LOCALE_DIR="locale"
SRC="./src"

# Check if msgfmt utility is installed (from gettext package)
if ! command -v msgfmt &>/dev/null; then
    echo "Error: 'msgfmt' utility not found." >&2
    echo "Install the gettext package (e.g., sudo apt install gettext)." >&2
    exit 1
fi

cd "$SRC"
# Enable nullglob so the loop works correctly even if there are no .po files
shopt -s nullglob
po_files=( *.po )

if (( ${#po_files[@]} == 0 )); then
    echo "No *.po files found in the current directory."
    exit 0
fi

compiled_count=0

for po_file in "${po_files[@]}"; do
    # Skip the draft file messages.po to avoid compiling it
    if [[ "$po_file" == "messages.po" ]]; then
        continue
    fi

    # Extract language code from filename (e.g., ru.po -> ru)
    lang="${po_file%.po}"
    target_dir="${LOCALE_DIR}/${lang}/LC_MESSAGES"
    target_mo="${target_dir}/${DOMAIN}.mo"

    mkdir -p "$target_dir"

    echo -n "Compiling ${po_file} -> ${target_mo}: "
    # --check validates format specifiers (%s, %d)
    # --statistics outputs counts of translated and untranslated strings
    msgfmt --check --statistics "$po_file" -o "$target_mo"

    ((compiled_count++))
done

echo "Done! Languages compiled: ${compiled_count}."
