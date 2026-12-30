#!/bin/bash
#
# number.sh: prefix each sentence line of a file with a running number.
# Usage: number.sh -n NUMBER -i INPUT -o OUTPUT
#
# Blank lines and "#" comment lines (such as "# Chapter 3") pass through
# unnumbered and do not advance the count.

usage() {
  echo "Usage: $0 -n NUMBER -i INPUT -o OUTPUT" >&2
  exit 1
}

number=""
input=""
output=""

while [ $# -gt 0 ]; do
  case "$1" in
    -n|--number) [ $# -ge 2 ] || usage; number="$2"; shift 2 ;;
    -i|--input)  [ $# -ge 2 ] || usage; input="$2";  shift 2 ;;
    -o|--output) [ $# -ge 2 ] || usage; output="$2"; shift 2 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [ -z "$number" ] || [ -z "$input" ] || [ -z "$output" ]; then
  usage
fi

case "$number" in
  *[!0-9]*)
    echo "NUMBER must be a non-negative integer: $number" >&2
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

awk -v n="$number" '
  /^[[:space:]]*(#|$)/ { print; next }
  { printf "%d. %s\n", n++, $0 }
' "$input" > "$output"
