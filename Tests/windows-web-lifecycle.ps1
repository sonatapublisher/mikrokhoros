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

# PowerShell's ProcessStartInfo does not expose CREATE_NEW_PROCESS_GROUP,
# which is required for GenerateConsoleCtrlEvent to target only the
# Web process.  This small in-memory helper creates a real Windows
# process group and delivers Ctrl-Break to it; Ctrl-C is intentionally not
# used because Windows disables Ctrl-C delivery for a new process group.
# It is not part of the
# product or the shipped test harness.
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class KhorosWindowsProcess {
  private const uint CreateNewProcessGroup = 0x00000200;
  private const uint CreateUnicodeEnvironment = 0x00000400;
  private const uint CtrlBreakEvent = 1;
  private const uint WaitObject0 = 0x00000000;
  private const int StartfUseStdHandles = 0x00000100;
  private const uint GenericRead = 0x80000000;
  private const uint GenericWrite = 0x40000000;
  private const uint FileShareRead = 0x00000001;
  private const uint FileShareWrite = 0x00000002;
  private const uint CreateAlways = 2;
  private const uint OpenExisting = 3;
  private const uint FileAttributeNormal = 0x00000080;
  private static readonly IntPtr InvalidHandleValue = new IntPtr(-1);

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  private struct StartupInfo {
    public int cb;
    public string lpReserved;
    public string lpDesktop;
    public string lpTitle;
    public int dwX;
    public int dwY;
    public int dwXSize;
    public int dwYSize;
    public int dwXCountChars;
    public int dwYCountChars;
    public int dwFillAttribute;
    public int dwFlags;
    public short wShowWindow;
    public short cbReserved2;
    public IntPtr lpReserved2;
    public IntPtr hStdInput;
    public IntPtr hStdOutput;
    public IntPtr hStdError;
  }

  [StructLayout(LayoutKind.Sequential)]
  private struct SecurityAttributes {
    public int length;
    public IntPtr securityDescriptor;
    public int inheritHandle;
  }

  [StructLayout(LayoutKind.Sequential)]
  private struct ProcessInformation {
    public IntPtr hProcess;
    public IntPtr hThread;
    public uint processId;
    public uint threadId;
  }

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  private static extern bool CreateProcess(
    string applicationName,
    StringBuilder commandLine,
    IntPtr processAttributes,
    IntPtr threadAttributes,
    bool inheritHandles,
    uint creationFlags,
    IntPtr environment,
    string currentDirectory,
    ref StartupInfo startupInfo,
    out ProcessInformation processInformation);

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  private static extern IntPtr CreateFile(
    string name,
    uint desiredAccess,
    uint shareMode,
    ref SecurityAttributes securityAttributes,
    uint creationDisposition,
    uint flagsAndAttributes,
    IntPtr templateFile);

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool GenerateConsoleCtrlEvent(
    uint controlEvent,
    uint processGroupId);

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool AllocConsole();

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool GetExitCodeProcess(IntPtr process, out uint exitCode);

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool TerminateProcess(IntPtr process, uint exitCode);

  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool CloseHandle(IntPtr handle);

  public static Child Start(
    string applicationName,
    string commandLine,
    string outputPath) {
    // Hosted PowerShell can have no console at all.  Allocating one
    // gives both the runner and its child the shared console needed
    // by GenerateConsoleCtrlEvent; when a console already exists,
    // AllocConsole simply fails and the existing one is retained.
    AllocConsole();
    var startup = new StartupInfo {
      cb = Marshal.SizeOf(typeof(StartupInfo)),
      dwFlags = StartfUseStdHandles
    };
    var securityAttributes = new SecurityAttributes {
      length = Marshal.SizeOf(typeof(SecurityAttributes)),
      inheritHandle = 1
    };
    var outputHandle = CreateFile(
      outputPath,
      GenericWrite,
      FileShareRead | FileShareWrite,
      ref securityAttributes,
      CreateAlways,
      FileAttributeNormal,
      IntPtr.Zero);
    if (outputHandle == InvalidHandleValue) {
      throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateFile failed");
    }
    var inputHandle = CreateFile(
      "NUL",
      GenericRead,
      FileShareRead | FileShareWrite,
      ref securityAttributes,
      OpenExisting,
      FileAttributeNormal,
      IntPtr.Zero);
    if (inputHandle == InvalidHandleValue) {
      CloseHandle(outputHandle);
      throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateFile(NUL) failed");
    }
    startup.hStdInput = inputHandle;
    startup.hStdOutput = outputHandle;
    startup.hStdError = outputHandle;
    ProcessInformation process;
    var mutableCommandLine = new StringBuilder(commandLine);
    var flags = CreateNewProcessGroup | CreateUnicodeEnvironment;
    try {
      if (!CreateProcess(
        applicationName,
        mutableCommandLine,
        IntPtr.Zero,
        IntPtr.Zero,
        true,
        flags,
        IntPtr.Zero,
        null,
        ref startup,
        out process)) {
        throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcess failed");
      }
    } finally {
      CloseHandle(outputHandle);
      CloseHandle(inputHandle);
    }
    CloseHandle(process.hThread);
    return new Child(process.hProcess, process.processId);
  }

  public sealed class Child : IDisposable {
    private IntPtr process;
    public readonly uint ProcessId;

    internal Child(IntPtr process, uint processId) {
      this.process = process;
      ProcessId = processId;
    }

    public bool HasExited {
      get {
        return process == IntPtr.Zero
          || WaitForSingleObject(process, 0) == WaitObject0;
      }
    }

    public uint ExitCode {
      get {
        uint code;
        if (!GetExitCodeProcess(process, out code)) {
          throw new Win32Exception(Marshal.GetLastWin32Error(), "GetExitCodeProcess failed");
        }
        return code;
      }
    }

  public void SendCtrlBreak() {
    if (!GenerateConsoleCtrlEvent(CtrlBreakEvent, ProcessId)) {
      throw new Win32Exception(
        Marshal.GetLastWin32Error(),
        "GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT) failed");
      }
    }

    public bool Wait(int milliseconds) {
      return WaitForSingleObject(process, (uint)milliseconds) == WaitObject0;
    }

    public void Kill() {
      if (process != IntPtr.Zero) {
        TerminateProcess(process, 1);
      }
    }

    public void Dispose() {
      if (process != IntPtr.Zero) {
        CloseHandle(process);
        process = IntPtr.Zero;
      }
    }
  }
}
'@

$releaseBin = (swift build -c release --show-bin-path | Select-Object -Last 1).Trim()
$releaseBinary = Join-Path $releaseBin 'khoros.exe'
if (-not (Test-Path -LiteralPath $releaseBinary -PathType Leaf)) {
  throw "release binary not found at $releaseBinary"
}

$runRoot = Join-Path $env:RUNNER_TEMP ("mikrokhoros-windows-web-" + [Guid]::NewGuid().ToString('N'))
$productHome = Join-Path $runRoot 'product'
New-Item -ItemType Directory -Force -Path $productHome | Out-Null
$env:MIKROKHOROS_HOME = $productHome
& $releaseBinary init
if ($LASTEXITCODE -ne 0) {
  throw "isolated khoros init failed with exit code $LASTEXITCODE"
}

function Start-WebProcess([string] $Binary, [string[]] $Arguments, [string] $Log) {
  if (Test-Path -LiteralPath $Log) {
    Remove-Item -LiteralPath $Log -Force
  }
  $argumentText = $Arguments -join ' '
  $commandLine = '"{0}" {1}' -f $Binary, $argumentText
  return [KhorosWindowsProcess]::Start($Binary, $commandLine, $Log)
}

function Wait-WebLaunch($Child, [string] $Log, [int] $TimeoutSeconds = 15) {
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
  $output = ''
  do {
    if (Test-Path -LiteralPath $Log) {
      $output = [string](Get-Content -LiteralPath $Log -Raw -ErrorAction SilentlyContinue)
      if ($output -match 'web\.port_unavailable|web\.bind_failed|web\.port_releasing') {
        throw "khoros web failed to bind: $output"
      }
      $match = [regex]::Match(
        $output,
        'http://127\.0\.0\.1:(?<port>[0-9]+)/#token=(?<token>[A-Za-z0-9]+)')
      if ($output.Contains('web: ready') -and $match.Success) {
        return [pscustomobject]@{
          Port = [int]$match.Groups['port'].Value
          Token = $match.Groups['token'].Value
        }
      }
    }
    if ($Child.HasExited) {
      throw "khoros web exited before readiness: $output"
    }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $deadline)
  throw "khoros web did not become ready within $TimeoutSeconds seconds"
}

function Assert-HTTPStatus($Response, [int] $Expected, [string] $Label) {
  $actual = [int]$Response.StatusCode
  if ($actual -ne $Expected) {
    $body = $Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    throw "$Label returned HTTP ${actual}: $body"
  }
}

function Exercise-WebHTTP($Ready) {
  $port = $Ready.Port
  $base = "http://127.0.0.1:$port"
  $handler = New-Object System.Net.Http.HttpClientHandler
  $handler.UseProxy = $false
  # Manage the session cookie explicitly below.  Leaving the handler's
  # CookieContainer enabled would add its copy alongside the explicit Cookie
  # header and can make the server reject a duplicate session value.
  $handler.UseCookies = $false
  $client = New-Object -TypeName System.Net.Http.HttpClient -ArgumentList $handler
  $client.Timeout = [TimeSpan]::FromSeconds(5)
  try {
    foreach ($staticPath in @('/', '/styles.css', '/app.js')) {
      $staticResponse = $client.GetAsync("$base$staticPath").GetAwaiter().GetResult()
      Assert-HTTPStatus $staticResponse 200 "Web asset $staticPath"
      $staticBody = $staticResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      if ([string]::IsNullOrWhiteSpace($staticBody)) {
        throw "Web asset $staticPath returned an empty body"
      }
      $staticResponse.Dispose()
    }

    $sessionRequest = [System.Net.Http.HttpRequestMessage]::new(
      [System.Net.Http.HttpMethod]::Post,
      "$base/api/v1/session")
    $sessionRequest.Headers.Host = "127.0.0.1:$port"
    [void]$sessionRequest.Headers.TryAddWithoutValidation('Origin', $base)
    $sessionBody = @{ token = $Ready.Token } | ConvertTo-Json -Compress
    $sessionRequest.Content = [System.Net.Http.StringContent]::new(
      $sessionBody,
      [Text.Encoding]::UTF8,
      'application/json')
    $sessionResponse = $client.SendAsync($sessionRequest).GetAwaiter().GetResult()
    Assert-HTTPStatus $sessionResponse 200 'Web session exchange'
    $cookies = @($sessionResponse.Headers.GetValues('Set-Cookie'))
    if ($cookies.Count -eq 0) {
      throw 'Web session exchange did not return a cookie'
    }
    $cookie = ([string]$cookies[0]) -split ';', 2 | Select-Object -First 1
    $sessionResponse.Dispose()
    $sessionRequest.Dispose()

    foreach ($projection in @('world', 'agents', 'inventory', 'packages', 'templates', 'settings')) {
      $projectionRequest = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::Get,
        "$base/api/v1/$projection")
      $projectionRequest.Headers.Host = "127.0.0.1:$port"
      [void]$projectionRequest.Headers.TryAddWithoutValidation('Origin', $base)
      [void]$projectionRequest.Headers.TryAddWithoutValidation('Cookie', $cookie)
      $projectionResponse = $client.SendAsync($projectionRequest).GetAwaiter().GetResult()
      Assert-HTTPStatus $projectionResponse 200 "Web $projection projection"
      $projectionBody = $projectionResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      if ([string]::IsNullOrWhiteSpace($projectionBody)) {
        throw "Web $projection projection returned an empty body"
      }
      $projectionResponse.Dispose()
      $projectionRequest.Dispose()
    }
  } finally {
    $client.Dispose()
    $handler.Dispose()
  }
}

function Stop-WebProcess($Child, [int] $ExpectedExitCode = 130) {
  try {
    if (-not $Child.HasExited) {
      $Child.SendCtrlBreak()
      if (-not $Child.Wait(3000)) {
        throw 'khoros web did not exit within three seconds after Ctrl-Break'
      }
    }
    if ([int]$Child.ExitCode -ne $ExpectedExitCode) {
      throw "khoros web exited with $($Child.ExitCode), expected $ExpectedExitCode"
    }
  } catch {
    if (-not $Child.HasExited) { $Child.Kill() }
    throw
  } finally {
    $Child.Dispose()
  }
}

# The first cycle performs real static-asset/session/projection traffic.  The
# second through tenth starts immediately on the same fixed port, proving that
# the graceful console-control path releases the listener repeatedly.
$stablePort = 47567
for ($cycle = 1; $cycle -le 10; $cycle++) {
  $log = Join-Path $runRoot "stable-$cycle.log"
  $child = $null
  try {
    $child = Start-WebProcess $releaseBinary @('web', '--port', $stablePort) $log
    $ready = Wait-WebLaunch $child $log
    if ($ready.Port -ne $stablePort) {
      throw "stable Web launch used unexpected port $($ready.Port)"
    }
    if ($cycle -eq 1) { Exercise-WebHTTP $ready }
    Stop-WebProcess $child
    $child = $null
  } catch {
    if ($null -ne $child) {
      try { if (-not $child.HasExited) { $child.Kill() } } catch {}
      $child.Dispose()
    }
    throw
  }
}

# Exercise the same manifest-installed executable and its adjacent
# resource bundles.  The settings request proves the installed Web
# contract is loadable, not merely that the executable starts.
$installRoot = Join-Path $runRoot 'install'
$installedHome = Join-Path $runRoot 'installed-product'
New-Item -ItemType Directory -Force -Path $installedHome | Out-Null
$env:KHOROS_INSTALL_ROOT = $installRoot
$env:MIKROKHOROS_HOME = $installedHome
& .\scripts\install.ps1
if ($LASTEXITCODE -ne 0) {
  throw "Windows installer failed with exit code $LASTEXITCODE"
}
$installedBinary = Join-Path $installRoot 'bin\khoros.exe'
$installedDirectory = Join-Path $installRoot 'bin'
$installedManifest = Join-Path $installedDirectory '.khoros-install-manifest'
if (-not (Test-Path -LiteralPath $installedBinary -PathType Leaf)) {
  throw 'Windows installer did not install khoros.exe'
}
$manifestLines = @(Get-Content -LiteralPath $installedManifest -ErrorAction SilentlyContinue)
if ($manifestLines -notcontains '# mikrokhoros-install-manifest-v1' -or
  $manifestLines -notcontains 'executable khoros.exe') {
  throw 'Windows installer produced an incomplete ownership manifest'
}
$installedBundles = @(Get-ChildItem -LiteralPath $installedDirectory -Filter '*.bundle' -Directory)
if ($installedBundles.Count -eq 0) {
  throw 'Windows installer did not install Web resource bundles'
}
foreach ($bundle in $installedBundles) {
  if ($manifestLines -notcontains "bundle $($bundle.Name)") {
    throw "Windows installer did not claim resource bundle $($bundle.Name) in its manifest"
  }
}
& $installedBinary init
if ($LASTEXITCODE -ne 0) {
  throw "installed khoros init failed with exit code $LASTEXITCODE"
}
$installedLog = Join-Path $runRoot 'installed.log'
$installedChild = $null
try {
  $installedChild = Start-WebProcess $installedBinary @('web', '--available-port') $installedLog
  $installedReady = Wait-WebLaunch $installedChild $installedLog
  Exercise-WebHTTP $installedReady
  Stop-WebProcess $installedChild
  $installedChild = $null
} catch {
  if ($null -ne $installedChild) {
    try { if (-not $installedChild.HasExited) { $installedChild.Kill() } } catch {}
    $installedChild.Dispose()
  }
  throw
}
& .\scripts\uninstall.ps1
if ($LASTEXITCODE -ne 0) {
  throw "Windows uninstaller failed with exit code $LASTEXITCODE"
}
if (Test-Path -LiteralPath $installedBinary) {
  throw 'Windows uninstaller left the manifest-owned executable behind'
}
if (Test-Path -LiteralPath $installedManifest) {
  throw 'Windows uninstaller left the ownership manifest behind'
}
