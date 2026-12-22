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
install_root=${KHOROS_INSTALL_ROOT:-"$HOME/.local"}
install_directory="$install_root/bin"
binary="$install_directory/khoros"
manifest_path="$install_directory/.khoros-install-manifest"

. "$project_root/scripts/khoros-install-manifest.sh"

die() {
  printf 'khoros uninstall: %s\n' "$1" >&2
  exit 1
}

[ ! -L "$install_directory" ] \
  || die "installation bin directory must not be a symlink"

remove_owned_target() {
  owned_kind=$1
  owned_name=$2
  owned_target="$install_directory/$owned_name"

  case "$owned_kind" in
    executable)
      if [ -L "$owned_target" ] || [ -f "$owned_target" ]; then
        rm -f "$owned_target"
        printf 'removed %s\n' "$owned_target"
      elif [ -e "$owned_target" ]; then
        die "refusing to remove non-file executable target $owned_name"
      fi
      ;;
    bundle)
      khoros_install_manifest_valid_bundle_name "$owned_name" \
        || die "manifest contains an unsafe resource bundle name"
      if [ -L "$owned_target" ]; then
        rm -f "$owned_target"
        printf 'removed %s\n' "$owned_target"
      elif [ -d "$owned_target" ]; then
        rm -rf "$owned_target"
        printf 'removed %s\n' "$owned_target"
      elif [ -e "$owned_target" ]; then
        # A bundle name claimed by the manifest must still be a directory (or
        # symlink to one). Preserve a replacement file rather than deleting it.
        die "refusing to remove non-directory resource bundle $owned_name"
      fi
      ;;
    *)
      die "manifest contains an unknown entry kind"
      ;;
  esac
}

if [ -e "$manifest_path" ] || [ -L "$manifest_path" ]; then
  if [ ! -f "$manifest_path" ] || [ -L "$manifest_path" ]; then
    die "install manifest is not a regular file"
  fi
  khoros_install_manifest_validate "$manifest_path" \
    || die "install manifest is invalid; no installed files were removed"

  # Validate every owned target before removing any of them. This keeps a
  # tampered executable/bundle from causing a partially destructive uninstall.
  while IFS=' ' read -r entry_kind entry_name entry_extra; do
    entry_name=${entry_name%"$khoros_install_manifest_cr"}
    case "$entry_kind" in
      executable)
        [ -z "${entry_extra:-}" ] || die "install manifest contains an invalid entry"
        target="$install_directory/$entry_name"
        if [ -e "$target" ] || [ -L "$target" ]; then
          [ -f "$target" ] || [ -L "$target" ] \
            || die "refusing to remove non-file executable target $entry_name"
        fi
        ;;
      bundle)
        [ -z "${entry_extra:-}" ] || die "install manifest contains an invalid entry"
        target="$install_directory/$entry_name"
        if [ -e "$target" ] || [ -L "$target" ]; then
          [ -d "$target" ] || [ -L "$target" ] \
            || die "refusing to remove non-directory resource bundle $entry_name"
        fi
        ;;
    esac
  done < "$manifest_path"

  while IFS=' ' read -r entry_kind entry_name entry_extra; do
    entry_name=${entry_name%"$khoros_install_manifest_cr"}
    case "$entry_kind" in
      executable|bundle)
        [ -z "${entry_extra:-}" ] || die "install manifest contains an invalid entry"
        remove_owned_target "$entry_kind" "$entry_name"
        ;;
    esac
  done < "$manifest_path"

  rm -f "$manifest_path"
  printf 'removed %s\n' "$manifest_path"
else
  # Before v1 ownership manifests, the installer placed only the executable.
  # Remove that legacy executable when it is a regular file or symlink, but do
  # not guess at ownership of any adjacent `.bundle` directory.
  if [ -L "$binary" ] || [ -f "$binary" ]; then
    rm -f "$binary"
    printf 'removed %s\n' "$binary"
    printf 'legacy install had no resource manifest; adjacent bundles were preserved\n'
  elif [ -e "$binary" ]; then
    die "refusing to remove non-file legacy executable target"
  else
    printf 'khoros is not installed at %s\n' "$binary"
  fi
fi
printf 'user data under %s was preserved\n' "${MIKROKHOROS_HOME:-$HOME/.mikrokhoros}"
