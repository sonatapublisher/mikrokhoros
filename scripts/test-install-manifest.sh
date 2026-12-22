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

# Packaging-only regression coverage. The fake SwiftPM command below is confined
# to a temporary release directory, so this test never builds, installs, or
# removes the user's executable or product data.
set -eu

project_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_root=$(mktemp -d "${TMPDIR:-/tmp}/mikrokhoros-install.XXXXXX")
trap 'rm -R -- "$test_root"' EXIT HUP INT TERM

. "$project_root/scripts/khoros-install-manifest.sh"

fail() {
  printf 'install manifest test: %s\n' "$1" >&2
  exit 1
}

assert_file() {
  [ -f "$1" ] || fail "expected regular file: $1"
}

assert_directory() {
  [ -d "$1" ] || fail "expected directory: $1"
}

assert_absent() {
  if [ -e "$1" ] || [ -L "$1" ]; then
    fail "expected path to be absent: $1"
  fi
}

assert_rejected() {
  if "$@"; then
    fail "expected command to reject input: $*"
  fi
}

manifest_fixture="$test_root/manifest"
printf '%s\n' \
  '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle KhorosWeb.bundle' > "$manifest_fixture"
khoros_install_manifest_validate "$manifest_fixture" \
  || fail 'valid manifest was rejected'

# The POSIX parser accepts the same interoperability details as the
# PowerShell parser: one optional UTF-8 BOM at the file prefix, either LF or
# CRLF line endings, and empty lines. The record grammar itself remains exact.
printf '\357\273\277# mikrokhoros-install-manifest-v1\r\n\r\nexecutable khoros\r\nbundle KhorosWeb.bundle\r\n' \
  > "$test_root/bom-crlf"
khoros_install_manifest_validate "$test_root/bom-crlf" \
  || fail 'BOM/CRLF manifest was rejected'

for invalid_manifest in leading-space trailing-space repeated-space tab keyword-case executable-case; do
  case "$invalid_manifest" in
    leading-space)
      printf '%s\n' ' # mikrokhoros-install-manifest-v1' 'executable khoros' \
        'bundle KhorosWeb.bundle' > "$test_root/$invalid_manifest"
      ;;
    trailing-space)
      printf '%s\n' '# mikrokhoros-install-manifest-v1 ' 'executable khoros' \
        'bundle KhorosWeb.bundle' > "$test_root/$invalid_manifest"
      ;;
    repeated-space)
      printf '%s\n' '# mikrokhoros-install-manifest-v1' 'executable  khoros' \
        'bundle KhorosWeb.bundle' > "$test_root/$invalid_manifest"
      ;;
    tab)
      printf '%s\n' '# mikrokhoros-install-manifest-v1' 'executable khoros' \
        'bundle\tKhorosWeb.bundle' > "$test_root/$invalid_manifest"
      ;;
    keyword-case)
      printf '%s\n' '# mikrokhoros-install-manifest-v1' 'Bundle KhorosWeb.bundle' \
        'executable khoros' > "$test_root/$invalid_manifest"
      ;;
    executable-case)
      printf '%s\n' '# mikrokhoros-install-manifest-v1' 'executable KHOROS' \
        'bundle KhorosWeb.bundle' > "$test_root/$invalid_manifest"
      ;;
  esac
  assert_rejected khoros_install_manifest_validate "$test_root/$invalid_manifest"
done

printf '%s\n' '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle KhorosWeb.bundle' > "$test_root/embedded-bom"
printf '\357\273\277' >> "$test_root/embedded-bom"
printf '%s\n' 'bundle Other.bundle' >> "$test_root/embedded-bom"
assert_rejected khoros_install_manifest_validate "$test_root/embedded-bom"

printf '%s\n' \
  '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle ../escape.bundle' > "$test_root/traversal"
assert_rejected khoros_install_manifest_validate "$test_root/traversal"

printf '%s\n' \
  '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle KhorosWebXbundle' > "$test_root/missing-dot"
assert_rejected khoros_install_manifest_validate "$test_root/missing-dot"

printf '%s\n' \
  '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle KhorosWeb.BUNDLE' > "$test_root/suffix-case"
assert_rejected khoros_install_manifest_validate "$test_root/suffix-case"

# Bracket expressions in some POSIX shells follow the active collation locale.
# Exercise the validator through an available UTF-8 locale so a non-ASCII
# letter cannot be accepted as part of an ASCII bundle name. Minimal systems
# without a UTF-8 locale retain the C-locale coverage above and skip this
# environment-specific assertion.
utf8_locale=$(LC_ALL=C locale -a 2>/dev/null \
  | LC_ALL=C awk '/([.]UTF-8|[.]utf8)$/ { print; exit }')
if [ -n "$utf8_locale" ]; then
  printf '%s\n' \
    '# mikrokhoros-install-manifest-v1' \
    'executable khoros' > "$test_root/non-ascii"
  printf 'bundle \303\251.bundle\n' >> "$test_root/non-ascii"
  # shellcheck disable=SC2016 # $1/$2 belong to the child shell below.
  assert_rejected env LC_ALL="$utf8_locale" /bin/sh -c '
    . "$1"
    khoros_install_manifest_validate "$2"
  ' sh "$project_root/scripts/khoros-install-manifest.sh" "$test_root/non-ascii"
fi

printf '# mikrokhoros-install-manifest-v1\rexecutable khoros\rbundle KhorosWeb.bundle\r' \
  > "$test_root/bare-cr"
assert_rejected khoros_install_manifest_validate "$test_root/bare-cr"

printf '%s\n' \
  '# mikrokhoros-install-manifest-v1' \
  'executable khoros' \
  'bundle KhorosWeb.bundle' \
  'bundle KhorosWeb.bundle' > "$test_root/duplicate"
assert_rejected khoros_install_manifest_validate "$test_root/duplicate"

ln -s "$manifest_fixture" "$test_root/manifest-link"
assert_rejected khoros_install_manifest_validate "$test_root/manifest-link"

# Exercise the POSIX installer against a fake release payload. The installer
# still performs its real staging, ownership, collision, and rollback-path
# checks; only the SwiftPM build command is substituted.
fake_release="$test_root/release"
fake_bin="$test_root/fake-bin"
install_root="$test_root/install"
mkdir -p "$fake_release/KhorosWeb.bundle" "$fake_release/Other.bundle" "$fake_bin"
printf '#!/bin/sh\nexit 0\n' > "$fake_release/khoros"
chmod 755 "$fake_release/khoros"
printf 'web asset\n' > "$fake_release/KhorosWeb.bundle/index.html"
printf 'other asset\n' > "$fake_release/Other.bundle/data.txt"
printf '%s\n' \
  '#!/bin/sh' \
  'for argument in "$@"; do' \
  "  if [ \"\$argument\" = \"--show-bin-path\" ]; then" \
  "    printf \"%s\\\\n\" \"\$FAKE_RELEASE\"" \
  '    exit 0' \
  '  fi' \
  'done' \
  'exit 0' > "$fake_bin/swift"
chmod 755 "$fake_bin/swift"

PATH="$fake_bin:$PATH" FAKE_RELEASE="$fake_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/install.out"
install_directory="$install_root/bin"
manifest_path="$install_directory/.khoros-install-manifest"
assert_file "$install_directory/khoros"
assert_directory "$install_directory/KhorosWeb.bundle"
assert_directory "$install_directory/Other.bundle"
assert_file "$manifest_path"
khoros_install_manifest_validate "$manifest_path" \
  || fail 'installer wrote an invalid manifest'

# A Windows-authored CRLF manifest with a UTF-8 BOM remains consumable by the
# POSIX installer. This exercises the normalized entry names used by ownership
# replacement and stale-bundle cleanup, not just validation.
{
  printf '\357\273\277'
  while IFS= read -r manifest_line || [ -n "$manifest_line" ]; do
    printf '%s\r\n' "$manifest_line"
  done < "$manifest_path"
} > "$test_root/installed-crlf-manifest"
mv "$test_root/installed-crlf-manifest" "$manifest_path"
PATH="$fake_bin:$PATH" FAKE_RELEASE="$fake_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/crlf-reinstall.out"
khoros_install_manifest_validate "$manifest_path" \
  || fail 'installer did not consume its CRLF/BOM manifest'

# A resource bundle is an owned installation tree, not a link farm. Reject a
# nested link before the installer moves any existing executable or bundle.
ln -s "$test_root/outside-resource" \
  "$fake_release/KhorosWeb.bundle/nested-link"
assert_rejected env PATH="$fake_bin:$PATH" FAKE_RELEASE="$fake_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/nested-link.out" 2>&1
assert_file "$install_directory/khoros"
assert_directory "$install_directory/KhorosWeb.bundle"
assert_file "$manifest_path"
rm -f "$fake_release/KhorosWeb.bundle/nested-link"

# A manifest-free legacy installation provides no ownership evidence for an
# adjacent bundle, even when its name matches the current release. The
# installer must stop before moving the old executable or bundle and provide
# bounded, actionable guidance.
legacy_upgrade_root="$test_root/legacy-upgrade"
mkdir -p "$legacy_upgrade_root/bin/KhorosWeb.bundle"
printf 'legacy executable\n' > "$legacy_upgrade_root/bin/khoros"
printf 'legacy bundle\n' > "$legacy_upgrade_root/bin/KhorosWeb.bundle/index.html"
assert_rejected env PATH="$fake_bin:$PATH" FAKE_RELEASE="$fake_release" \
  KHOROS_INSTALL_ROOT="$legacy_upgrade_root" "$project_root/scripts/install.sh" \
  > "$test_root/legacy-upgrade.out" 2>&1
grep -Fq 'without an ownership manifest' "$test_root/legacy-upgrade.out" \
  || fail 'legacy bundle conflict did not provide ownership guidance'
grep -Fq 'legacy executable' "$legacy_upgrade_root/bin/khoros" \
  || fail 'legacy executable changed after rejected upgrade'
grep -Fq 'legacy bundle' "$legacy_upgrade_root/bin/KhorosWeb.bundle/index.html" \
  || fail 'legacy bundle changed after rejected upgrade'
assert_absent "$legacy_upgrade_root/bin/.khoros-install-manifest"

# Files outside the manifest are not part of the replacement or uninstall set.
printf 'keep me\n' > "$install_directory/unrelated.txt"
mkdir -p "$install_directory/Unrelated.bundle"
printf 'keep this bundle\n' > "$install_directory/Unrelated.bundle/asset"

# Replacing an owned set may update its bundles, but it must retain unrelated
# files and unmanifested bundles in the same directory.
PATH="$fake_bin:$PATH" FAKE_RELEASE="$fake_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/reinstall.out"
assert_file "$install_directory/unrelated.txt"
assert_file "$install_directory/Unrelated.bundle/asset"

KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/uninstall.sh" \
  > "$test_root/uninstall.out"
assert_absent "$install_directory/khoros"
assert_absent "$install_directory/KhorosWeb.bundle"
assert_absent "$install_directory/Other.bundle"
assert_absent "$manifest_path"
assert_file "$install_directory/unrelated.txt"
assert_file "$install_directory/Unrelated.bundle/asset"

# A Linux release can have no .bundle at all. Keep the v1 manifest
# portable and reject ambiguous outputs without replacing installed data.
linux_release="$test_root/linux-release"
linux_web=MikroKhoros_MikroKhorosWeb
mkdir -p "$linux_release/$linux_web.resources" "$linux_release/Unrelated.resources"
cp "$fake_release/khoros" "$linux_release/khoros"
printf 'linux web\n' > "$linux_release/$linux_web.resources/index.html"
PATH="$fake_bin:$PATH" FAKE_RELEASE="$linux_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/linux-install.out"
khoros_install_manifest_owns_bundle "$manifest_path" "$linux_web.bundle" \
  || fail 'the installed Linux Web bundle must have a v1 manifest entry'
assert_file "$install_directory/$linux_web.bundle/index.html"
assert_absent "$install_directory/Unrelated.resources"
mkdir "$linux_release/$linux_web.bundle"
assert_rejected env PATH="$fake_bin:$PATH" FAKE_RELEASE="$linux_release" \
  KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/install.sh" \
  > "$test_root/ambiguous-bundle.out" 2>&1
assert_file "$install_directory/$linux_web.bundle/index.html"
KHOROS_INSTALL_ROOT="$install_root" "$project_root/scripts/uninstall.sh" \
  > "$test_root/linux-uninstall.out"
assert_absent "$install_directory/$linux_web.bundle"

# A legacy installation has no ownership record. It is safe to remove the
# executable, but adjacent bundles remain for manual review.
legacy_root="$test_root/legacy"
mkdir -p "$legacy_root/bin/Legacy.bundle"
printf 'legacy\n' > "$legacy_root/bin/khoros"
printf 'legacy bundle\n' > "$legacy_root/bin/Legacy.bundle/asset"
KHOROS_INSTALL_ROOT="$legacy_root" "$project_root/scripts/uninstall.sh" \
  > "$test_root/legacy-uninstall.out"
assert_absent "$legacy_root/bin/khoros"
assert_file "$legacy_root/bin/Legacy.bundle/asset"

# A symlink manifest is never trusted as an ownership authority, and the
# uninstaller must leave the target executable untouched when it rejects one.
linked_root="$test_root/linked"
mkdir -p "$linked_root/bin"
printf 'owned\n' > "$linked_root/bin/khoros"
ln -s "$manifest_fixture" "$linked_root/bin/.khoros-install-manifest"
assert_rejected env KHOROS_INSTALL_ROOT="$linked_root" \
  "$project_root/scripts/uninstall.sh"
assert_file "$linked_root/bin/khoros"

printf 'install manifest tests passed\n'
