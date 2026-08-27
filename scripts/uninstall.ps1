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

$installRoot = if ([string]::IsNullOrWhiteSpace($env:KHOROS_INSTALL_ROOT)) {
  Join-Path $env:LOCALAPPDATA 'mikrokhoros'
} else {
  $env:KHOROS_INSTALL_ROOT
}
$installDirectory = Join-Path $installRoot 'bin'
$binaryPath = Join-Path $installDirectory 'khoros.exe'
$manifestPath = Join-Path $installDirectory '.khoros-install-manifest'
$productRoot = if ([string]::IsNullOrWhiteSpace($env:MIKROKHOROS_HOME)) {
  Join-Path $env:USERPROFILE '.mikrokhoros'
} else {
  $env:MIKROKHOROS_HOME
}

function Fail([string] $Message) {
  throw "khoros uninstall: $Message"
}

function Get-PathItem([string] $Path) {
  return Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

function Test-PathEntry([string] $Path) {
  return $null -ne (Get-PathItem $Path)
}

function Assert-InstallDirectory([string] $Path) {
  $item = Get-PathItem $Path
  if ($null -ne $item -and
    ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    Fail 'installation bin directory must not be a reparse point'
  }
}

function Assert-BundleName([string] $Name) {
  if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.bundle$') {
    Fail 'install manifest contains an unsafe resource bundle name'
  }
}

function Read-InstallManifest([string] $Path) {
  # Keep this parser in lockstep with scripts/khoros-install-manifest.sh:
  # UTF-8 text with an optional BOM only at the file prefix, empty lines only,
  # exactly one ASCII space between fields, no surrounding whitespace, and
  # ordinal case.
  $manifestItem = Get-PathItem $Path
  if ($null -eq $manifestItem -or $manifestItem.PSIsContainer) {
    Fail 'install manifest is not a regular file'
  }
  if (($manifestItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    Fail 'install manifest must not be a reparse point'
  }

  $headerSeen = $false
  $executableSeen = $false
  $seenBundles = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
  $entries = New-Object 'System.Collections.Generic.List[object]'
  $lineNumber = 0
  try {
    $manifestBytes = [System.IO.File]::ReadAllBytes($Path)
  } catch {
    Fail 'install manifest could not be read'
  }
  for ($index = 0; $index -lt $manifestBytes.Length; $index++) {
    if ($manifestBytes[$index] -eq 0x0D -and
      ($index + 1 -ge $manifestBytes.Length -or $manifestBytes[$index + 1] -ne 0x0A)) {
      Fail 'install manifest must use LF or CRLF line endings'
    }
  }
  try {
    $manifestLines = [System.IO.File]::ReadAllLines(
      $Path,
      [System.Text.UTF8Encoding]::new($false, $true))
  } catch {
    Fail 'install manifest must be valid UTF-8 text'
  }
  foreach ($rawLine in $manifestLines) {
    $lineNumber++
    $line = $rawLine
    if ($lineNumber -eq 1 -and $line.Length -gt 0 -and
      $line[0] -ceq [char]0xFEFF) {
      $line = $line.Substring(1)
    }
    if ($line.Length -eq 0) {
      continue
    }
    if ($line -ceq '# mikrokhoros-install-manifest-v1') {
      if ($headerSeen) {
        Fail 'install manifest has a duplicate header'
      }
      $headerSeen = $true
      continue
    }
    if ($line -ceq 'executable khoros' -or $line -ceq 'executable khoros.exe') {
      if ($executableSeen) {
        Fail 'install manifest has a duplicate executable entry'
      }
      $executableName = $line.Substring('executable '.Length)
      if ($executableName -cne 'khoros' -and $executableName -cne 'khoros.exe') {
        Fail "manifest executable must be khoros or khoros.exe"
      }
      [void]$entries.Add([pscustomobject]@{ Kind = 'executable'; Name = $executableName })
      $executableSeen = $true
      continue
    }
    if ($line.StartsWith('bundle ', [System.StringComparison]::Ordinal)) {
      $bundleName = $line.Substring('bundle '.Length)
      Assert-BundleName $bundleName
      if (-not $seenBundles.Add($bundleName)) {
        Fail "install manifest repeats resource bundle '$bundleName'"
      }
      [void]$entries.Add([pscustomobject]@{ Kind = 'bundle'; Name = $bundleName })
      continue
    }
    Fail 'install manifest has an unknown entry'
  }
  if (-not $headerSeen -or -not $executableSeen) {
    Fail 'install manifest is incomplete'
  }
  return $entries.ToArray()
}

function Remove-ManifestEntry($Entry) {
  $target = Join-Path $installDirectory $Entry.Name
  $item = Get-PathItem $target
  if ($null -eq $item) {
    return
  }
  if ($Entry.Kind -eq 'executable') {
    if ($item.PSIsContainer -and
      ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
      Fail 'refusing to remove a directory at the executable path'
    }
    Remove-Item -LiteralPath $target -Force
    Write-Output "removed $target"
    return
  }
  if ($Entry.Kind -eq 'bundle') {
    Assert-BundleName $Entry.Name
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      Remove-Item -LiteralPath $target -Force
      Write-Output "removed $target"
      return
    }
    if ($item.PSIsContainer) {
      Remove-Item -LiteralPath $target -Recurse -Force
      Write-Output "removed $target"
      return
    }
    Fail "refusing to remove a non-directory resource bundle $($Entry.Name)"
  }
  Fail 'install manifest contains an unknown entry kind'
}

Assert-InstallDirectory $installDirectory
if (Test-PathEntry $manifestPath) {
  $entries = @(Read-InstallManifest $manifestPath)

  # Validate every owned target before removing any of them. This keeps a
  # tampered executable/bundle from causing a partially destructive uninstall.
  foreach ($entry in $entries) {
    $target = Join-Path $installDirectory $entry.Name
    $item = Get-PathItem $target
    if ($null -eq $item) {
      continue
    }
    if ($entry.Kind -eq 'executable') {
      if ($item.PSIsContainer -and
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        Fail 'refusing to remove a directory at the executable path'
      }
    } elseif ($entry.Kind -eq 'bundle') {
      if (-not $item.PSIsContainer -and
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        Fail "refusing to remove a non-directory resource bundle $($entry.Name)"
      }
    }
  }
  foreach ($entry in $entries) {
    Remove-ManifestEntry $entry
  }
  Remove-Item -LiteralPath $manifestPath -Force
  Write-Output "removed $manifestPath"
} else {
  # Before v1 ownership manifests, the installer placed only the executable.
  # Remove that legacy executable when it is a file or reparse point, but do
  # not infer ownership of any adjacent `.bundle` directory.
  $legacyItem = Get-PathItem $binaryPath
  if ($null -eq $legacyItem) {
    Write-Output "khoros is not installed at $binaryPath"
  } elseif ($legacyItem.PSIsContainer -and
    ($legacyItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
    Fail 'refusing to remove a directory at the legacy executable path'
  } else {
    Remove-Item -LiteralPath $binaryPath -Force
    Write-Output "removed $binaryPath"
    Write-Output 'legacy install had no resource manifest; adjacent bundles were preserved'
  }
}
Write-Output "user data under $productRoot was preserved"
