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

# This file is sourced by install.sh and uninstall.sh.  It deliberately contains
# only validation and lookup helpers; the manifest itself is written beside the
# installed executable as `.khoros-install-manifest`.

# shellcheck disable=SC2034
khoros_install_manifest_header='# mikrokhoros-install-manifest-v1'
# The v1 text grammar is intentionally small and identical to the PowerShell
# installer: UTF-8 text with an optional BOM accepted only before the first line;
# empty lines are allowed; every non-empty record uses exactly one ASCII space
# between fields and has no leading or trailing whitespace. CRLF and LF line
# endings are both accepted. Keywords and executable names are case-sensitive.
# Keeping this grammar strict prevents visually similar ownership records from
# being interpreted differently by the two platform installers.
khoros_install_manifest_bom=$(printf '\357\273\277')
khoros_install_manifest_cr=$(printf '\r')

# Run the pattern checks in a C-locale subshell. POSIX bracket expressions are
# otherwise allowed to follow LC_COLLATE; in a UTF-8 locale some shells can
# treat non-ASCII letters as members of an ASCII range such as A-Z.
khoros_install_manifest_valid_bundle_name() (
  LC_ALL=C
  export LC_ALL
  _khoros_manifest_bundle_name=$1
  case "$_khoros_manifest_bundle_name" in
    [A-Za-z0-9]*[.]bundle) ;;
    *) return 1 ;;
  esac
  case "$_khoros_manifest_bundle_name" in
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
)

khoros_install_manifest_valid_executable_name() {
  case "$1" in
    khoros|khoros.exe) ;;
    *) return 1 ;;
  esac
}

khoros_install_manifest_validate() {
  _khoros_manifest_path=$1
  [ -f "$_khoros_manifest_path" ] || return 1
  [ ! -L "$_khoros_manifest_path" ] || return 1

  # Accept CR only as the first byte of a CRLF pair. A final bare CR would be
  # indistinguishable from a line ending to `read`, so reject it explicitly.
  _khoros_manifest_last_byte=$(tail -c 1 "$_khoros_manifest_path")
  [ "$_khoros_manifest_last_byte" != "$khoros_install_manifest_cr" ] || return 1

  _khoros_manifest_header_seen=0
  _khoros_manifest_executable_seen=0
  _khoros_manifest_seen_names=''
  _khoros_manifest_line_number=0
  while IFS= read -r _khoros_manifest_line || [ -n "$_khoros_manifest_line" ]; do
    _khoros_manifest_line_number=$((_khoros_manifest_line_number + 1))

    # Shell `read` removes LF but leaves the CR from a CRLF file. Remove only
    # that line-ending byte; a CR in a field remains invalid below.
    case "$_khoros_manifest_line" in
      *"$khoros_install_manifest_cr")
        _khoros_manifest_line=${_khoros_manifest_line%"$khoros_install_manifest_cr"}
        ;;
    esac

    # A BOM is a file prefix, never record-level whitespace. Accept one only
    # on the first line so a later embedded BOM cannot hide an invalid record.
    if [ "$_khoros_manifest_line_number" -eq 1 ]; then
      case "$_khoros_manifest_line" in
        "$khoros_install_manifest_bom"*)
          _khoros_manifest_line=${_khoros_manifest_line#"$khoros_install_manifest_bom"}
          ;;
      esac
    fi

    case "$_khoros_manifest_line" in
      '')
        ;;
      '# mikrokhoros-install-manifest-v1')
        [ "$_khoros_manifest_header_seen" -eq 0 ] || return 1
        _khoros_manifest_header_seen=1
        ;;
      'executable khoros' | 'executable khoros.exe')
        [ "$_khoros_manifest_executable_seen" -eq 0 ] || return 1
        _khoros_manifest_executable_seen=1
        ;;
      'bundle '*)
        _khoros_manifest_name=${_khoros_manifest_line#bundle }
        khoros_install_manifest_valid_bundle_name "$_khoros_manifest_name" || return 1
        case " $_khoros_manifest_seen_names " in
          *" $_khoros_manifest_name "*) return 1 ;;
        esac
        _khoros_manifest_seen_names="$_khoros_manifest_seen_names $_khoros_manifest_name"
        ;;
      *)
        return 1
        ;;
    esac
  done < "$_khoros_manifest_path"

  [ "$_khoros_manifest_header_seen" -eq 1 ] || return 1
  [ "$_khoros_manifest_executable_seen" -eq 1 ] || return 1
}

khoros_install_manifest_owns_bundle() {
  _khoros_manifest_path=$1
  _khoros_manifest_wanted_name=$2
  [ "$_khoros_manifest_wanted_name" = 'khoros' ] ||
    khoros_install_manifest_valid_bundle_name "$_khoros_manifest_wanted_name" || return 1

  while IFS=' ' read -r _khoros_manifest_kind _khoros_manifest_name _khoros_manifest_extra; do
    _khoros_manifest_name=${_khoros_manifest_name%"$khoros_install_manifest_cr"}
    if [ "$_khoros_manifest_kind" = 'bundle' ] \
      && [ "$_khoros_manifest_name" = "$_khoros_manifest_wanted_name" ] \
      && [ -z "${_khoros_manifest_extra:-}" ]; then
      return 0
    fi
  done < "$_khoros_manifest_path"
  return 1
}

khoros_install_manifest_has_entry() {
  _khoros_manifest_path=$1
  _khoros_manifest_wanted_kind=$2
  _khoros_manifest_wanted_name=$3

  while IFS=' ' read -r _khoros_manifest_kind _khoros_manifest_name _khoros_manifest_extra; do
    _khoros_manifest_name=${_khoros_manifest_name%"$khoros_install_manifest_cr"}
    if [ "$_khoros_manifest_kind" = "$_khoros_manifest_wanted_kind" ] \
      && [ "$_khoros_manifest_name" = "$_khoros_manifest_wanted_name" ] \
      && [ -z "${_khoros_manifest_extra:-}" ]; then
      return 0
    fi
  done < "$_khoros_manifest_path"
  return 1
}
