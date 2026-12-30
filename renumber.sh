#!/bin/bash
#
# renumber.sh: fix the numbering of a numbered sentence file after a
# placeholder line.
# Usage: renumber.sh FIX INPUT OUTPUT
#
# The line starting "XX. " becomes number FIX, and every numbered line after
# it counts up from there. Numbered lines before it are left as they are.

if [ $# -ne 3 ]; then
  echo "Usage: $0 FIX INPUT OUTPUT" >&2
  echo "       FIX is the number the XX line should have." >&2
  exit 1
fi

fix="$1"
input="$2"
output="$3"

case "$fix" in
  ''|*[!0-9]*)
    echo "FIX must be a non-negative integer: $fix" >&2
    exit 1
    ;;
esac

if [ ! -f "$input" ]; then
  echo "No such file: $input" >&2
  exit 1
fi

# The shell truncates OUTPUT before awk reads INPUT, so the two must differ.
if [ "$input" -ef "$output" ]; then
  echo "INPUT and OUTPUT must be different files" >&2
  exit 1
fi

awk -v fix="$fix" '
  /^XX\. /     { renum = 1; n = fix; sub(/^XX/, n++); print; next }
  /^[0-9]+\. / {
    if (renum) sub(/^[0-9]+/, n++)
    else n = $1 + 1
    print
    next
  }
  { print }
' "$input" > "$output"
