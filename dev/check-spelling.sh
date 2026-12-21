#!/bin/sh
# Copyright (C) 2026 Blaine Mooers
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Check the spelling in the README, the manual, and the comments and
# documentation strings of the package files.
#
# The words of the field, such as folgezettel, are in dev/spelling-words.txt.
# Add a correct word there, one to a line, when this script reports it.

cd "$(dirname "$0")/.." || exit 2
LC_ALL=en_US.UTF-8
export LC_ALL
status=0

if ! command -v aspell >/dev/null 2>&1; then
    echo "ERROR: aspell not found."
    echo "  macOS: brew install aspell"
    echo "  Debian/Ubuntu: sudo apt-get install aspell aspell-en"
    exit 2
fi

# spell NAME ASPELL_MODE: report the unknown words on standard input.
spell() {
    unknown=$(aspell --mode="$2" --lang=en_US --ignore=2 list |
                  sort -u | grep -vixF -f dev/spelling-words.txt)
    if [ -n "$unknown" ]; then
        echo "$1:"
        echo "$unknown" | sed 's/^/  /'
        status=1
    fi
}

# Print the comments and the documentation strings of a Lisp file. A
# documentation string starts on a line of its own. Names in quotes, names
# in capitals, and names with a hyphen are code and not words.
lisp_prose() {
    awk '/^ *;/ { print; next }
         /^ +"/ { inside = 1 }
         inside { print }
         inside && /[^\\]"\)*$/ { inside = 0 }' "$1" |
        sed -E "s/\`[^']*'//g; s/[A-Za-z0-9_]+(-[A-Za-z0-9_-]+)+//g; s/https?:[^ ]*//g
                s/[A-Z]{2,}[A-Za-z]*//g; s/\\\\[a-z]+//g"
}

spell README.md markdown <README.md
spell autoslip-roam.texi texinfo <autoslip-roam.texi
for file in autoslip-*.el; do
    lisp_prose "$file" | spell "$file" none
done

if command -v codespell >/dev/null 2>&1; then
    codespell README.md autoslip-roam.texi Makefile autoslip-*.el test-*.el dev ||
        status=1
else
    echo "codespell was not found, so only aspell ran."
fi

[ "$status" -eq 0 ] && echo "No misspelled words were found."
exit "$status"
