#!/bin/sh
# Copyright © 2026 mikrokhoros contributors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -eu

project_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$project_root"

add_header() {
  file=$1
  marker=$2
  keep_first=$3
  header=$(sed -n '1,24p' "$file")
  if printf '%s\n' "$header" | grep -Fq "$marker Copyright © 2026 mikrokhoros contributors." \
    && printf '%s\n' "$header" | grep -Fq "$marker Licensed under the Apache License, Version 2.0 (the \"License\");" \
    && printf '%s\n' "$header" | grep -Fq "$marker   https://www.apache.org/licenses/LICENSE-2.0" \
    && printf '%s\n' "$header" | grep -Fq "$marker limitations under the License."
  then
    return
  fi
  temporary=$(mktemp "${TMPDIR:-/tmp}/mikrokhoros-license.XXXXXX")
  body=$(mktemp "${TMPDIR:-/tmp}/mikrokhoros-license-body.XXXXXX")
  trap 'rm -f "$temporary" "$body"' EXIT HUP INT TERM

  if printf '%s\n' "$header" | grep -Fq "$marker Copyright © 2026 mikrokhoros contributors."; then
    if [ "$keep_first" = true ]; then
      sed -n '1p' "$file" >"$body"
      sed '1d' "$file" | awk -v prefix="$marker" '
        BEGIN { stripping = 1 }
        stripping && index($0, prefix) == 1 { next }
        stripping && length($0) == 0 { next }
        { stripping = 0; print }
      ' >>"$body"
    else
      awk -v prefix="$marker" '
        BEGIN { stripping = 1 }
        stripping && index($0, prefix) == 1 { next }
        stripping && length($0) == 0 { next }
        { stripping = 0; print }
      ' "$file" >"$body"
    fi
  else
    cp "$file" "$body"
  fi

  if [ "$keep_first" = true ]; then
    sed -n '1p' "$body" >"$temporary"
  fi
  awk -v prefix="$marker" '{
    if (length($0) == 0) {
      print prefix
    } else {
      print prefix " " $0
    }
  }' scripts/license-header.txt >>"$temporary"
  printf '\n' >>"$temporary"
  if [ "$keep_first" = true ]; then
    sed '1d' "$body" | awk 'NR == 1 && length($0) == 0 { next } { print }' >>"$temporary"
  else
    sed -n '1,$p' "$body" >>"$temporary"
  fi
  mv "$temporary" "$file"
  rm -f "$body"
  trap - EXIT HUP INT TERM
}

find Sources Tests -type f -name '*.swift' -print | while IFS= read -r file; do
  add_header "$file" '//' false
done
add_header Package.swift '//' true
add_header Makefile '#' false
for file in scripts/*.sh; do
  add_header "$file" '#' true
  chmod +x "$file"
done
for file in scripts/*.ps1; do
  add_header "$file" '#' true
done
for file in scripts/*.py; do
  add_header "$file" '#' true
  chmod +x "$file"
done
