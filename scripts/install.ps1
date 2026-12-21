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

$projectRoot = Split-Path -Parent $PSScriptRoot
$installRoot = if ([string]::IsNullOrWhiteSpace($env:KHOROS_INSTALL_ROOT)) {
  Join-Path $env:LOCALAPPDATA 'mikrokhoros'
} else {
  $env:KHOROS_INSTALL_ROOT
}
$installDirectory = Join-Path $installRoot 'bin'
$manifestPath = Join-Path $installDirectory '.khoros-install-manifest'

function Fail([string] $Message) {
  throw "khoros install: $Message"
}

function Assert-BundleName([string] $Name) {
  if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.bundle$') {
    Fail "unsafe resource bundle name '$Name'"
  }
}

function Assert-ExecutableName([string] $Name) {
  if ($Name -cne 'khoros' -and $Name -cne 'khoros.exe') {
    Fail "manifest executable must be khoros or khoros.exe"
  }
}

function Get-PathItem([string] $Path) {
  return Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

function Test-PathEntry([string] $Path) {
  return $null -ne (Get-PathItem $Path)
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
      Assert-ExecutableName $executableName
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

function Test-OwnsBundle($Entries, [string] $Name) {
  foreach ($entry in @($Entries)) {
    if ($entry.Kind -eq 'bundle' -and $entry.Name -ceq $Name) {
      return $true
    }
  }
  return $false
}

function Test-HasBundle($Entries, [string] $Name) {
  return Test-OwnsBundle $Entries $Name
}

function Move-ToRollback([string] $Name, [string] $InstallDirectory, [string] $RollbackDirectory, $BackupNames) {
  $destination = Join-Path $InstallDirectory $Name
  if (Test-PathEntry $destination) {
    Move-Item -LiteralPath $destination -Destination (Join-Path $RollbackDirectory $Name)
    [void]$BackupNames.Add($Name)
  }
}

function Assert-InstallDirectory([string] $Path) {
  $item = Get-PathItem $Path
  if ($null -ne $item -and
    ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    Fail 'installation bin directory must not be a reparse point'
  }
}

function Assert-ExistingExecutable([string] $Path) {
  $item = Get-PathItem $Path
  if ($null -ne $item -and ($item.PSIsContainer -or
    ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
    Fail 'refusing to replace a non-regular executable target'
  }
}

function Assert-ExistingBundle([string] $Path, [string] $Name) {
  $item = Get-PathItem $Path
  if ($null -eq $item) {
    return
  }
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or
    -not $item.PSIsContainer) {
    Fail "refusing to replace a non-directory resource bundle $Name"
  }
}

function Assert-BundleContents([string] $Path, [string] $Name) {
  # Do not let Copy-Item preserve a symbolic link, junction, or other
  # reparse-point anywhere below an owned resource bundle. The bundle is copied
  # as a closed installation tree; a nested link could otherwise resolve
  # outside the staged payload at runtime.
  foreach ($child in @(Get-ChildItem -LiteralPath $Path -Recurse -Force)) {
    if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      Fail "release build produced a reparse-point inside resource bundle $Name"
    }
  }
}

Push-Location $projectRoot
try {
  $buildFlags = @()
  if (-not [string]::IsNullOrWhiteSpace($env:SWIFT_BUILD_FLAGS)) {
    $buildFlags = $env:SWIFT_BUILD_FLAGS -split '\s+' | Where-Object { $_.Length -gt 0 }
  }
  & swift build -c release @buildFlags
  if ($LASTEXITCODE -ne 0) {
    Fail 'SwiftPM release build failed'
  }
  $releaseOutput = @(& swift build -c release @buildFlags --show-bin-path | Select-Object -Last 1)
  if ($LASTEXITCODE -ne 0) {
    Fail 'SwiftPM did not report a release directory'
  }
  if ($releaseOutput.Count -eq 0) {
    Fail 'SwiftPM did not report a release directory'
  }
  $releaseDirectory = ([string]$releaseOutput[-1]).Trim()
} finally {
  Pop-Location
}

if ([string]::IsNullOrWhiteSpace($releaseDirectory)) {
  Fail 'SwiftPM did not report a release directory'
}
$releaseDirectory = [System.IO.Path]::GetFullPath($releaseDirectory)
$releaseBinary = Join-Path $releaseDirectory 'khoros.exe'
$releaseBinaryItem = Get-PathItem $releaseBinary
if ($null -eq $releaseBinaryItem -or $releaseBinaryItem.PSIsContainer -or
  ($releaseBinaryItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
  Fail 'release build did not produce khoros.exe'
}

Assert-InstallDirectory $installDirectory
$oldManifestPresent = Test-PathEntry $manifestPath
$oldEntries = @()
if ($oldManifestPresent) {
  $oldEntries = @(Read-InstallManifest $manifestPath)
}

New-Item -ItemType Directory -Force -Path $installDirectory | Out-Null
Assert-InstallDirectory $installDirectory
Assert-ExistingExecutable (Join-Path $installDirectory 'khoros.exe')
$transactionDirectory = Join-Path $installDirectory ('.khoros-stage-{0}' -f [Guid]::NewGuid().ToString('N'))
$rollbackDirectory = Join-Path $transactionDirectory 'rollback'
$payloadDirectory = Join-Path $transactionDirectory 'payload'
New-Item -ItemType Directory -Path $rollbackDirectory, $payloadDirectory | Out-Null

try {
  $manifestLines = New-Object 'System.Collections.Generic.List[string]'
  [void]$manifestLines.Add('# mikrokhoros-install-manifest-v1')
  [void]$manifestLines.Add('executable khoros.exe')
  Copy-Item -LiteralPath $releaseBinary -Destination (Join-Path $payloadDirectory 'khoros.exe') -Force

  # SwiftPM may emit .resources on Windows. Only the known Web payload
  # has a portable alias. Keep ownership checks on its installed name.
  $webResources = 'MikroKhoros_MikroKhorosWeb.resources'
  $webBundle = 'MikroKhoros_MikroKhorosWeb.bundle'
  $destinations = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  $resourceBundles = @(
    foreach ($source in (Get-ChildItem -LiteralPath $releaseDirectory -Directory | Sort-Object Name)) {
      if ($source.Name -ceq $webResources) {
        $name = $webBundle
      } elseif ($source.Name -clike '*.bundle') {
        $name = $source.Name
      } else {
        continue
      }
      if (-not $destinations.Add($name)) {
        Fail "release build produced two resource bundles for $name"
      }
      [pscustomobject]@{ Name = $name; FullName = $source.FullName; Attributes = $source.Attributes }
    }
  )
  if ($resourceBundles.Count -eq 0) {
    Fail 'release build produced no runtime resource bundles'
  }
  foreach ($resourceBundle in $resourceBundles) {
    Assert-BundleName $resourceBundle.Name
    if (($resourceBundle.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      Fail "release build produced a reparse-point resource bundle $($resourceBundle.Name)"
    }
    Assert-BundleContents $resourceBundle.FullName $resourceBundle.Name
    Copy-Item -LiteralPath $resourceBundle.FullName -Destination (Join-Path $payloadDirectory $resourceBundle.Name) -Recurse -Force
    [void]$manifestLines.Add("bundle $($resourceBundle.Name)")
  }
  $stagedManifestPath = Join-Path $payloadDirectory '.khoros-install-manifest'
  [System.IO.File]::WriteAllLines(
    $stagedManifestPath,
    $manifestLines.ToArray(),
    (New-Object System.Text.UTF8Encoding($false)))
  $newEntries = @(Read-InstallManifest $stagedManifestPath)

  foreach ($resourceBundle in $resourceBundles) {
    $destination = Join-Path $installDirectory $resourceBundle.Name
    if (Test-PathEntry $destination) {
      if (-not $oldManifestPresent) {
        Fail "refusing to replace existing resource bundle $($resourceBundle.Name) without an ownership manifest; move it aside after verifying ownership, then rerun the installer"
      }
      if (-not (Test-OwnsBundle $oldEntries $resourceBundle.Name)) {
        Fail "refusing to replace unowned resource bundle $($resourceBundle.Name); remove it only after verifying ownership, then rerun the installer"
      }
      Assert-ExistingBundle $destination $resourceBundle.Name
    }
  }
  if ($oldManifestPresent) {
    foreach ($oldEntry in @($oldEntries)) {
      if ($oldEntry.Kind -eq 'bundle') {
        Assert-ExistingBundle (Join-Path $installDirectory $oldEntry.Name) $oldEntry.Name
      }
    }
  }

  $backupNames = New-Object 'System.Collections.Generic.List[string]'
  $installedNames = New-Object 'System.Collections.Generic.List[string]'
  $transactionStarted = $false
  $previousManifestBackedUp = $false
  try {
    $transactionStarted = $true
    Move-ToRollback 'khoros.exe' $installDirectory $rollbackDirectory $backupNames
    foreach ($resourceBundle in $resourceBundles) {
      Move-ToRollback $resourceBundle.Name $installDirectory $rollbackDirectory $backupNames
    }
    if ($oldManifestPresent) {
      foreach ($oldEntry in @($oldEntries)) {
        if ($oldEntry.Kind -eq 'bundle' -and -not (Test-HasBundle $newEntries $oldEntry.Name)) {
          Move-ToRollback $oldEntry.Name $installDirectory $rollbackDirectory $backupNames
        }
      }
    }

    Move-Item -LiteralPath (Join-Path $payloadDirectory 'khoros.exe') -Destination (Join-Path $installDirectory 'khoros.exe')
    [void]$installedNames.Add('khoros.exe')
    foreach ($resourceBundle in $resourceBundles) {
      Move-Item -LiteralPath (Join-Path $payloadDirectory $resourceBundle.Name) -Destination (Join-Path $installDirectory $resourceBundle.Name)
      [void]$installedNames.Add($resourceBundle.Name)
    }

    if ($oldManifestPresent) {
      Move-Item -LiteralPath $manifestPath -Destination (Join-Path $rollbackDirectory 'previous-manifest')
      $previousManifestBackedUp = $true
    }
    Move-Item -LiteralPath $stagedManifestPath -Destination $manifestPath
    $transactionStarted = $false
  } catch {
    if ($transactionStarted) {
      foreach ($name in @($installedNames)) {
        $installedPath = Join-Path $installDirectory $name
        if (Test-PathEntry $installedPath) {
          Remove-Item -LiteralPath $installedPath -Recurse -Force
        }
      }
      if ($previousManifestBackedUp) {
        if (Test-PathEntry $manifestPath) {
          Remove-Item -LiteralPath $manifestPath -Force
        }
        Move-Item -LiteralPath (Join-Path $rollbackDirectory 'previous-manifest') -Destination $manifestPath
      }
      foreach ($name in @($backupNames)) {
        $backupPath = Join-Path $rollbackDirectory $name
        if (Test-PathEntry $backupPath) {
          Move-Item -LiteralPath $backupPath -Destination (Join-Path $installDirectory $name)
        }
      }
    }
    throw
  } finally {
    if (Test-PathEntry $transactionDirectory) {
      Remove-Item -LiteralPath $transactionDirectory -Recurse -Force
    }
  }
} catch {
  if (Test-PathEntry $transactionDirectory) {
    Remove-Item -LiteralPath $transactionDirectory -Recurse -Force
  }
  throw
}

Write-Output "installed khoros.exe at $(Join-Path $installDirectory 'khoros.exe')"
Write-Output "installed $($resourceBundles.Count) runtime resource bundle(s)"
Write-Output 'the ownership manifest is .khoros-install-manifest; unrelated files in the bin directory were preserved'
