#!/bin/bash

# Translation extraction script for shell scripts using gettext
# Usage: ./extract_translations.sh <script_file> [po_file]

SCRIPT_FILE="${1:-src/backup-gs-util.sh}"
PO_FILE="${2:-po/backup-gs-util.pot}"

# ==============================================================================
# Configuration - customize these values
# ==============================================================================
PACKAGE_NAME="backup-gs-util"
PACKAGE_VERSION="1.0"
COPYRIGHT_HOLDER="THE ${PACKAGE_NAME}'S COPYRIGHT HOLDER"
FIRST_AUTHOR="Simon Litt <coding@1itt.net>"
LAST_TRANSLATOR="$FIRST_AUTHOR"
COPYRIGHT_YEAR="2026"
CURRENT_DATE=$(date -u +"%Y-%m-%dT%H:%M:%S+00:00")

# ==============================================================================
# Checks
# ==============================================================================
if [ ! -f "$SCRIPT_FILE" ]; then
    echo "Error: File $SCRIPT_FILE not found"
    exit 1
fi

# Create temporary files
TEMP_POT=$(mktemp /tmp/messages.XXXXXX.pot)
TEMP_MERGED=$(mktemp /tmp/messages.XXXXXX.merged)

# ==============================================================================
# Extract strings WITHOUT the default header
# ==============================================================================
xgettext --language=Shell \
         --keyword=_ \
         --keyword=_e \
         --keyword=_n:1,2 \
         --keyword=_ne:1,2,3 \
         --from-code=UTF-8 \
         --add-comments=TRANSLATORS \
         --omit-header \
         -o "$TEMP_POT" \
         "$SCRIPT_FILE"

if [ $? -ne 0 ]; then
    echo "Error during string extraction"
    rm -f "$TEMP_POT" "$TEMP_MERGED"
    exit 1
fi

# ==============================================================================
# Header generation function (used ONLY on initial creation)
# ==============================================================================
create_custom_header() {
    cat << EOF
# LANGUAGE translations for ${PACKAGE_NAME} package.
# Copyright (C) ${COPYRIGHT_YEAR} ${COPYRIGHT_HOLDER}
# This file is distributed under the same license as the ${PACKAGE_NAME} package.
# ${FIRST_AUTHOR}, ${COPYRIGHT_YEAR}.
#
#, fuzzy
msgid ""
msgstr ""
"Project-Id-Version: ${PACKAGE_NAME} ${PACKAGE_VERSION}\\n"
"Report-Msgid-Bugs-To: \\n"
"POT-Creation-Date: ${CURRENT_DATE}\\n"
"PO-Revision-Date: YEAR-MO-DA HO:MI+ZONE\\n"
"Last-Translator: ${LAST_TRANSLATOR}\\n"
"Language-Team: LANGUAGE <LL@li.org>\n"
"Language: LL\n"
"MIME-Version: 1.0\\n"
"Content-Type: text/plain; charset=UTF-8\\n"
"Content-Transfer-Encoding: 8bit\\n"

EOF
}

# ==============================================================================
# Process PO file
# ==============================================================================
if [ -f "$PO_FILE" ]; then
    echo "Updating existing PO file: $PO_FILE"

    # Backup existing PO file
    cp "$PO_FILE" "${PO_FILE}.bak"

    # Merge existing translations with newly extracted strings
    msgmerge --no-wrap --sort-output -o "$TEMP_MERGED" "$PO_FILE" "$TEMP_POT"

    if [ $? -ne 0 ]; then
        echo "✗ Error merging PO file"
        mv "${PO_FILE}.bak" "$PO_FILE"
        rm -f "$TEMP_POT" "$TEMP_MERGED"
        exit 1
    fi

    # Refresh only the POT-Creation-Date field in the header.
    # Every other header field and every comment from the existing PO
    # is left intact (msgmerge preserved them in $TEMP_MERGED).
    awk -v date="$CURRENT_DATE" '
        /^"POT-Creation-Date: / {
            print "\"POT-Creation-Date: " date "\\n\""
            next
        }
        { print }
    ' "$TEMP_MERGED" > "$PO_FILE"

    rm -f "$TEMP_MERGED"
    echo "✓ PO file successfully updated (header and comments preserved)"
    echo "  Backup saved: ${PO_FILE}.bak"
else
    echo "Creating new PO file: $PO_FILE"

    # Custom header is used ONLY when creating a brand-new PO file.
    create_custom_header > "$PO_FILE"
    cat "$TEMP_POT" >> "$PO_FILE"

    echo "✓ New PO file created"
fi

# ==============================================================================
# Cleanup and Statistics
# ==============================================================================
rm -f "$TEMP_POT"

echo ""
echo "Statistics:"
awk '
/^msgid ""$/ { skip=1; next }
skip && /^msgstr ""$/ { next }
skip && /^"/ { next }
skip && /^$/ { skip=0; next }
!skip {
    if (/^msgid "/) total++
    if (/^#, fuzzy/) fuzzy++
    if (/^msgstr "[^"]/) translated++
}
END {
    printf "  Total strings: %d\n", total
    printf "  Translated: %d\n", translated
    printf "  Fuzzy: %d\n", fuzzy
    printf "  Untranslated: %d\n", total - translated - fuzzy
}
' "$PO_FILE"

echo ""
echo "Done!"
