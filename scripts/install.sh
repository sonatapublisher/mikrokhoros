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
manifest_path="$install_directory/.khoros-install-manifest"

# The manifest helpers reject paths and entries before they can reach a file
# operation.  The installed manifest is the uninstall authority; arbitrary
# `.bundle` directories beside khoros are never inferred or removed.
. "$project_root/scripts/khoros-install-manifest.sh"

die() {
  printf 'khoros install: %s\n' "$1" >&2
  exit 1
}

transaction_directory=''
rollback_directory=''
backup_names=''
installed_names=''
transaction_started=0
manifest_backup_present=0

rollback_install() {
  rollback_status=0
  set +e

  if [ "$transaction_started" -eq 1 ]; then
    if [ -f "$installed_names" ]; then
      while IFS= read -r rollback_name; do
        [ -n "$rollback_name" ] || continue
        rollback_target="$install_directory/$rollback_name"
        if [ -e "$rollback_target" ] || [ -L "$rollback_target" ]; then
          rm -rf "$rollback_target" || rollback_status=1
        fi
      done < "$installed_names"
    fi

    if [ "$manifest_backup_present" -eq 1 ]; then
      if [ -e "$manifest_path" ] || [ -L "$manifest_path" ]; then
        rm -rf "$manifest_path" || rollback_status=1
      fi
      mv "$rollback_directory/previous-manifest" "$manifest_path" || rollback_status=1
    fi

    if [ -f "$backup_names" ]; then
      while IFS= read -r rollback_name; do
        [ -n "$rollback_name" ] || continue
        mv "$rollback_directory/$rollback_name" "$install_directory/$rollback_name" \
          || rollback_status=1
      done < "$backup_names"
    fi
  fi

  set -e
  return "$rollback_status"
}

cleanup() {
  cleanup_status=$?
  if [ "$cleanup_status" -ne 0 ]; then
    rollback_install || cleanup_status=1
  fi
  if [ -n "$transaction_directory" ] && [ -d "$transaction_directory" ]; then
    rm -rf "$transaction_directory" || cleanup_status=1
  fi
  exit "$cleanup_status"
}

trap cleanup EXIT

cd "$project_root"
if [ -n "${SWIFT_BUILD_FLAGS:-}" ]; then
  # The value is intentionally word-split so callers can provide multiple SwiftPM flags.
  # shellcheck disable=SC2086
  swift build -c release $SWIFT_BUILD_FLAGS
  # shellcheck disable=SC2086
  binary_directory=$(swift build -c release $SWIFT_BUILD_FLAGS --show-bin-path)
else
  swift build -c release
  binary_directory=$(swift build -c release --show-bin-path)
fi

[ -f "$binary_directory/khoros" ] || die "release build did not produce khoros"
[ ! -L "$binary_directory/khoros" ] || die "release build produced a symlinked khoros"
[ -x "$binary_directory/khoros" ] || die "release build produced a non-executable khoros"

old_manifest_present=0
if [ -e "$manifest_path" ] || [ -L "$manifest_path" ]; then
  [ -f "$manifest_path" ] && [ ! -L "$manifest_path" ] \
    || die "existing install manifest is not a regular file"
  khoros_install_manifest_validate "$manifest_path" \
    || die "existing install manifest is invalid; refusing to alter installed files"
  old_manifest_present=1
fi

mkdir -p "$install_directory"

# The destination directory is part of the selected installation root. Do not
# follow a replacement symlink supplied by another actor when moving owned
# entries or the manifest.
[ ! -L "$install_directory" ] \
  || die "installation bin directory must not be a symlink"

# A manifest authorizes replacement of the installed regular executable and
# resource directories, not a directory at the executable path, a symlinked
# bundle, or an arbitrary file that happens to have a `.bundle` suffix. Refuse
# these states before moving anything so a failed upgrade cannot consume user
# data or redirect writes outside the selected install root.
if [ -e "$install_directory/khoros" ] || [ -L "$install_directory/khoros" ]; then
  [ -f "$install_directory/khoros" ] && [ ! -L "$install_directory/khoros" ] \
    || die "refusing to replace non-regular executable target"
fi

# Stage the executable, every SwiftPM runtime bundle, and their ownership
# manifest on the same filesystem as the destination.  A failed build or copy
# therefore leaves the previous installation untouched.
transaction_directory=$(mktemp -d "$install_directory/.khoros-stage.XXXXXX")
rollback_directory="$transaction_directory/rollback"
payload_directory="$transaction_directory/payload"
mkdir -p "$rollback_directory" "$payload_directory"
backup_names="$rollback_directory/names"
installed_names="$transaction_directory/installed-names"
: > "$backup_names"
: > "$installed_names"

install -m 755 "$binary_directory/khoros" "$payload_directory/khoros"
printf '%s\n' "$khoros_install_manifest_header" > "$payload_directory/.khoros-install-manifest"
printf 'executable khoros\n' >> "$payload_directory/.khoros-install-manifest"

# SwiftPM keeps package resources in sibling bundles next to the executable.
# Install every built bundle beside `khoros` so `Bundle.module` works for the
# Web target and any dependency target that ships runtime resources.
resource_bundle_count=0

validate_resource_bundle_contents() {
  resource_bundle_path=$1
  # SwiftPM resource bundles are copied as owned installation trees. Reject
  # links anywhere below the bundle root so `cp -R` cannot preserve a path that
  # resolves outside the staged payload. `-P` is explicit because following a
  # link here would turn validation into a check of the link target instead of
  # the tree being installed.
  nested_link=$(find -P "$resource_bundle_path" -type l -print -quit)
  [ -z "$nested_link" ] \
    || die "release build produced a symlink inside resource bundle $(basename "$resource_bundle_path")"
}

# Linux SwiftPM emits the Web payload as .resources. Stage that exact
# directory under its portable .bundle name to keep the v1 ownership
# manifest and existing installers compatible.
for resource_bundle in "$binary_directory"/*.bundle \
  "$binary_directory/MikroKhoros_MikroKhorosWeb.resources"; do
  [ -d "$resource_bundle" ] || continue
  [ ! -L "$resource_bundle" ] \
    || die "release build produced a symlinked resource bundle"
  bundle_name=$(basename "$resource_bundle")
  if [ "$bundle_name" = 'MikroKhoros_MikroKhorosWeb.resources' ]; then
    bundle_name='MikroKhoros_MikroKhorosWeb.bundle'
    [ ! -e "$payload_directory/$bundle_name" ] \
      || die "release build produced two Web resource bundles"
  fi
  khoros_install_manifest_valid_bundle_name "$bundle_name" \
    || die "release build produced an unsafe resource bundle name"
  validate_resource_bundle_contents "$resource_bundle"
  cp -R "$resource_bundle" "$payload_directory/$bundle_name"
  printf 'bundle %s\n' "$bundle_name" >> "$payload_directory/.khoros-install-manifest"
  resource_bundle_count=$((resource_bundle_count + 1))
done

[ "$resource_bundle_count" -gt 0 ] || die "release build produced no runtime resource bundles"
khoros_install_manifest_validate "$payload_directory/.khoros-install-manifest" \
  || die "staged install manifest is invalid"

# A pre-manifest install has no evidence of ownership for any adjacent bundle.
# Refuse to overwrite even a same-named current bundle: an old SwiftPM bundle
# may belong to another product or a user-managed installation. A v1 manifest
# is the only authority that permits replacement of an existing bundle.
while IFS=' ' read -r entry_kind entry_name entry_extra; do
  entry_name=${entry_name%"$khoros_install_manifest_cr"}
  case "$entry_kind" in
    executable)
      [ "$entry_name" = 'khoros' ] && [ -z "${entry_extra:-}" ] \
        || die "staged install manifest contains an invalid executable entry"
      ;;
    bundle)
      [ -z "${entry_extra:-}" ] || die "staged install manifest contains an invalid bundle entry"
      destination="$install_directory/$entry_name"
      if [ -e "$destination" ] || [ -L "$destination" ]; then
        if [ "$old_manifest_present" -eq 0 ]; then
          die "refusing to replace existing resource bundle $entry_name without an ownership manifest; move it aside after verifying ownership, then rerun the installer"
        fi
        if ! khoros_install_manifest_owns_bundle "$manifest_path" "$entry_name"; then
          die "refusing to replace unowned resource bundle $entry_name; remove it only after verifying ownership, then rerun the installer"
        fi
      fi
      if [ -e "$destination" ] || [ -L "$destination" ]; then
        [ -d "$destination" ] && [ ! -L "$destination" ] \
          || die "refusing to replace non-directory resource bundle $entry_name"
      fi
      ;;
  esac
done < "$payload_directory/.khoros-install-manifest"

# Validate stale owned bundles too. A tampered manifest may name a target that
# is no longer a directory; fail before any existing entry is moved to rollback.
if [ "$old_manifest_present" -eq 1 ]; then
  while IFS=' ' read -r entry_kind entry_name entry_extra; do
    entry_name=${entry_name%"$khoros_install_manifest_cr"}
    [ "$entry_kind" = 'bundle' ] || continue
    destination="$install_directory/$entry_name"
    if [ -e "$destination" ] || [ -L "$destination" ]; then
      [ -d "$destination" ] && [ ! -L "$destination" ] \
        || die "refusing to replace non-directory resource bundle $entry_name"
    fi
  done < "$manifest_path"
fi

backup_destination() {
  backup_name=$1
  backup_destination_path="$install_directory/$backup_name"
  if [ -e "$backup_destination_path" ] || [ -L "$backup_destination_path" ]; then
    mv "$backup_destination_path" "$rollback_directory/$backup_name"
    printf '%s\n' "$backup_name" >> "$backup_names"
  fi
}

transaction_started=1
backup_destination khoros
while IFS=' ' read -r entry_kind entry_name entry_extra; do
  entry_name=${entry_name%"$khoros_install_manifest_cr"}
  [ "$entry_kind" = 'bundle' ] || continue
  backup_destination "$entry_name"
done < "$payload_directory/.khoros-install-manifest"

# Remove stale bundles only when the prior manifest explicitly owned them. They
# are first moved into the rollback directory so an interrupted replacement can
# restore the complete previous install.
if [ "$old_manifest_present" -eq 1 ]; then
  while IFS=' ' read -r entry_kind entry_name entry_extra; do
    entry_name=${entry_name%"$khoros_install_manifest_cr"}
    [ "$entry_kind" = 'bundle' ] || continue
    [ -z "${entry_extra:-}" ] || die "existing install manifest contains an invalid bundle entry"
    if ! khoros_install_manifest_has_entry \
      "$payload_directory/.khoros-install-manifest" bundle "$entry_name"; then
      backup_destination "$entry_name"
    fi
  done < "$manifest_path"
fi

while IFS=' ' read -r entry_kind entry_name entry_extra; do
  entry_name=${entry_name%"$khoros_install_manifest_cr"}
  case "$entry_kind" in
    executable|bundle)
      [ -z "${entry_extra:-}" ] || die "staged install manifest contains an invalid entry"
      mv "$payload_directory/$entry_name" "$install_directory/$entry_name"
      printf '%s\n' "$entry_name" >> "$installed_names"
      ;;
  esac
done < "$payload_directory/.khoros-install-manifest"

if [ "$old_manifest_present" -eq 1 ]; then
  mv "$manifest_path" "$rollback_directory/previous-manifest"
  manifest_backup_present=1
fi
mv "$payload_directory/.khoros-install-manifest" "$manifest_path"
transaction_started=0

printf 'installed khoros at %s\n' "$install_directory/khoros"
printf 'installed %s runtime resource bundle%s\n' "$resource_bundle_count" \
  "$( [ "$resource_bundle_count" -eq 1 ] || printf 's' )"
case ":${PATH:-}:" in
  *:"$install_directory":*) ;;
  *) printf 'add %s to PATH to run khoros from any terminal\n' "$install_directory" ;;
esac
