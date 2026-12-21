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

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('khoros fixture ' + [guid]::NewGuid().ToString('N'))
$build = Join-Path $root 'swift output'
$env:KHOROS_INSTALL_ROOT = Join-Path $root 'install here'
$env:MIKROKHOROS_HOME = Join-Path $root 'product data'
$env:SWIFT_BUILD_FLAGS = ''
$bin = Join-Path $env:KHOROS_INSTALL_ROOT 'bin'
$installer = Join-Path $PSScriptRoot '../scripts/install.ps1'
$uninstaller = Join-Path $PSScriptRoot '../scripts/uninstall.ps1'
$name = 'MikroKhoros_MikroKhorosWeb.bundle'
$payload = Join-Path $build 'MikroKhoros_MikroKhorosWeb.resources'
$legacy = Join-Path $build $name
$app = Join-Path $build 'khoros.exe'
$installed = Join-Path $bin $name
$manifest = Join-Path $bin '.khoros-install-manifest'
$index = Join-Path $installed 'index.html'
$external = Join-Path $bin 'external.bundle'
$installedExe = Join-Path $bin 'khoros.exe'

# The separate native lifecycle test uses SwiftPM and the actual binary.
# Here only the release directory and executable are fixture inputs.
function Invoke-FixtureSwiftBuild {
  if ($args[0] -cne 'build') { throw 'Unexpected build command' }
  if ($args -ccontains '--show-bin-path') { Write-Output $build }
  $global:LASTEXITCODE = 0
}
Set-Alias -Name swift -Value Invoke-FixtureSwiftBuild -Scope Local

try {
  New-Item -ItemType Directory -Path $payload, $external, $env:MIKROKHOROS_HOME | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $build 'unrelated.resources') | Out-Null
  Set-Content -LiteralPath (Join-Path $payload 'index.html') -Value 'original' -NoNewline
  Set-Content -LiteralPath $app -Value 'v1' -NoNewline
  & $installer | Out-Null
  if ((Get-Content -Raw -LiteralPath $index) -cne 'original' -or
      (Get-Content -LiteralPath $manifest) -cnotcontains "bundle $name" -or
      (Test-Path -LiteralPath (Join-Path $bin 'unrelated.resources'))) {
    throw 'The installer did not stage the exact Web payload under its portable name'
  }
  Set-Content -LiteralPath $app -Value 'v2' -NoNewline
  Set-Content -LiteralPath (Join-Path $payload 'index.html') -Value 'updated' -NoNewline
  New-Item -ItemType Directory -Path $legacy | Out-Null
  $rejected = $false
  try { & $installer | Out-Null } catch {
    if ($_.Exception.Message -notlike '*two resource bundles*') { throw }
    $rejected = $true
  }
  if (-not $rejected -or (Get-Content -Raw -LiteralPath $index) -cne 'original' -or
      (Get-Content -Raw -LiteralPath $installedExe) -cne 'v1') {
    throw 'An ambiguous build changed the existing installation'
  }
  Remove-Item -LiteralPath $legacy
  & $installer | Out-Null
  if ((Get-Content -Raw -LiteralPath $index) -cne 'updated') { throw 'Upgrade failed' }
  Move-Item -LiteralPath $payload -Destination $legacy
  & $installer | Out-Null
  & $uninstaller | Out-Null
  if ((Test-Path -LiteralPath $installed) -or (Test-Path -LiteralPath $manifest) -or
      (Test-Path -LiteralPath $installedExe) -or -not (Test-Path -LiteralPath $external) -or
      -not (Test-Path -LiteralPath $env:MIKROKHOROS_HOME)) {
    throw 'Uninstall did not preserve the ownership boundary'
  }
  Move-Item -LiteralPath $legacy -Destination $payload
  New-Item -ItemType Directory -Path $installed | Out-Null
  Set-Content -LiteralPath $index -Value 'unowned' -NoNewline
  $rejected = $false
  try { & $installer | Out-Null } catch {
    if ($_.Exception.Message -notlike '*without an ownership manifest*') { throw }
    $rejected = $true
  }
  if (-not $rejected -or (Get-Content -Raw -LiteralPath $index) -cne 'unowned') {
    throw 'The installer overwrote an unowned Web destination'
  }
  Write-Output 'PowerShell resource installation, collision, upgrade, uninstall and ownership checks passed.'
} finally {
  if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
