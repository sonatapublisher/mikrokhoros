# Install, upgrade and remove khoros

Start with the [platform commands](../README.md#install-khoros). Use the same
installation prefix when upgrading or removing an installation. The prefix
controls where programs go. `MIKROKHOROS_HOME` controls where your studies live.

| Platform | Default installation prefix | Installed program |
| --- | --- | --- |
| macOS, Linux | `$HOME/.local` | `bin/khoros` |
| Windows | `$env:LOCALAPPDATA\mikrokhoros` | `bin\khoros.exe` |

The first SwiftPM build needs network access to the package dependencies.
The local experiment in the [README](../README.md#start-a-local-world)
works offline after installation.

## Keep two builds separate

You can install the beta in a different directory while testing a copy of
your data. Stop any existing clients before copying a study. Keep all files
and directories together, including the journal and credentials. See
[upgrade from alpha](../README.md#upgrade-from-alpha).

On macOS or Linux, run these commands from the root of the checkout.

```sh
export KHOROS_INSTALL_ROOT="$HOME/.local/khoros-beta"
make install
export PATH="$KHOROS_INSTALL_ROOT/bin:$PATH"
khoros --output json version
```

To keep using this installation after the terminal closes, add the PATH
setting with the chosen directory to your shell startup file. For the default
installation, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` or
`~/.bashrc` as appropriate.

On Windows, open PowerShell in the checkout.

```powershell
$env:KHOROS_INSTALL_ROOT = Join-Path $env:LOCALAPPDATA "mikrokhoros-beta"
& .\scripts\install.ps1
$env:Path = "$env:KHOROS_INSTALL_ROOT\bin;$env:Path"
khoros --output json version
```

For a persistent shortcut, add that `bin` directory to your user PATH.
Follow the script execution rules set by your administrator. The PowerShell
installer runs SwiftPM and expects its release output.

## Upgrade behavior

Both installers stage the release executable, the Web resources and a new
manifest on the destination filesystem. They keep the previous owned files
available for rollback until replacement succeeds. On Linux and Windows, the installers also recognize
`MikroKhoros_MikroKhorosWeb.resources` and stage it as
`MikroKhoros_MikroKhorosWeb.bundle`. If the build produced both forms,
start again in an empty build directory.

The file `bin/.khoros-install-manifest` names the owned files. If an existing
bundle has no ownership entry, the installer stops. This also applies to a
legacy executable without a manifest. Choose a different prefix or verify
who owns the conflicting bundle before moving it aside.

For a manual Windows install, run `swift build -c release`. Find the output
with `swift build -c release --show-bin-path`. Copy `khoros.exe` and the
resource directories together, applying the Web directory name above.
Record the exact installed names in the manifest, one line per bundle.

```text
# mikrokhoros-install-manifest-v1
executable khoros.exe
bundle <SwiftPM bundle name>
```

The parser accepts LF or CRLF, optional empty lines and a UTF-8 BOM at the
start. Use the exact case, one ASCII space between fields and no surrounding
whitespace. The executable entry on macOS and Linux is `executable khoros`.

## Check the browser resources

`khoros doctor` reports whether the Web resources are available. A source
build can read the resource directory directly, so run the installed
executable from outside the checkout when checking the installation. If
startup returns `web.resources_missing`, reinstall the complete bundle.

`khoros web` binds to `127.0.0.1:47567`. Use `khoros web --port 47568` for a
specific alternative or `khoros web --available-port` for an automatically
allocated port. Use only one port option. When a listener already occupies
the requested address, the host reports it and exits. A stopped listener
can briefly return `web.port_releasing`. Retry after shutdown completes.

Open the address printed by the foreground process, preserving its exact
host and port. The host trusts local clients. It does not issue browser
credentials. Do not proxy, forward or expose it. Ctrl-C stops the listener
and drains bounded work. See the [loopback boundary](security.md#loopback-browser-boundary).

## Remove the program

From the checkout, use `make uninstall` on macOS or Linux. On Windows, use
`& .\scripts\uninstall.ps1`. Set `KHOROS_INSTALL_ROOT` first if you chose a
custom prefix. Removal leaves your product data intact. A legacy installation
without a manifest leaves unclaimed bundles for manual review.

Deleting study data is a separate, destructive operation. Read
[local data, configuration and recovery](human-guide.md#local-data-configuration-and-recovery)
before using the reset command.
