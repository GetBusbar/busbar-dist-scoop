# Busbar for Scoop

This bucket installs [Busbar](https://github.com/GetBusbar/busbar) on Windows x86_64. **The bucket is empty until the first release publishes its manifests.** Each package becomes available only when its own verified Windows artifact (`busbar` and `busbar-migrate` ZIPs, or the raw `busbar-x86_64-pc-windows-msvc-lite.exe` executable shimmed as `busbar-lite`) and manifest are published. Check the [release downloads](https://github.com/GetBusbar/busbar/releases) for available builds.

| Package | What to choose |
| --- | --- |
| `busbar` (`default`) | All-in-one gateway with bundled plugins, about 40 MB. Recommended for 99% of users. |
| `busbar-lite` (`lite`) | Minimal engine, about 25 MB. Supply individual signed plugins in `plugins/`. |
| `busbar-migrate` | Standalone tool to migrate a 1.5.5 configuration to 1.6.0 or restore the original. |

## Install

Add the bucket once. Search it to see which packages have been published.

```powershell
scoop bucket add busbar https://github.com/GetBusbar/busbar-dist-scoop
scoop update
scoop search busbar
```

For the default distribution, run

```powershell
scoop install busbar/busbar
busbar --version
```

## Run Lite with individual plugins

When the Lite manifest is available, run these commands from the working directory you will use to start the gateway.

```powershell
scoop install busbar/busbar-lite
busbar-lite --version
New-Item -ItemType Directory -Force .\plugins
```

Lite reports `linked=0` on the distribution line. Download signed Windows x86_64 plugin tarballs compatible with your engine version, including the planes and transports your configuration needs. Drop each `.tar.gz` into `.\plugins\` **without unpacking it**. Keep the directory outside Scoop's versioned installation directory.

Merge the following into `config.yaml`. Busbar resolves a relative `dir` from the gateway's working directory. Use an absolute path if your service starts elsewhere.

```yaml
plugins:
  enabled: true
  dir: plugins
```

```powershell
busbar-lite --list-plugins --config .\config.yaml
busbar-lite --validate --config .\config.yaml
busbar-lite --config .\config.yaml
```

Keep signature checks enabled. Restart after changing the plugin set. See the [Plugin Guide](https://github.com/GetBusbar/busbar/blob/main/docs/plugins.md) for trust and configuration details.

## Upgrade from 1.5.5 to 1.6.0

Read the [upgrade guide](https://github.com/GetBusbar/busbar/blob/main/docs/migration-1.6.md). Confirm that your chosen packages are available, stop all 1.5.5 processes and back up your configuration directory and store. Before starting 1.6.0, run the standalone migrator on the actual configuration file.

```powershell
scoop install busbar/busbar-migrate
busbar-migrate --version
busbar-migrate .\config.yaml
```

The tool edits the file in place. Keep the recovery key and `config.yaml.1.5.5` together. To roll back the configuration, stop the gateway and run `busbar-migrate --restore .\config.yaml`. Follow the upgrade guide for store recovery and restarting the old gateway.

For a previous manual installation, install the gateway through Scoop and check `Get-Command busbar` to confirm which copy Windows selects. For an existing Scoop installation, run `scoop update` and `scoop update busbar`. Validate with `busbar --validate --config .\config.yaml` before restarting. Use `scoop update busbar-lite` or `scoop update busbar-migrate` for those packages.

## Verifying the download

Windows executables are not code-signed. Scoop checks the SHA-256 of each downloaded file at install time (`busbar-x86_64-pc-windows-msvc.zip` for default, the raw executable `busbar-x86_64-pc-windows-msvc-lite.exe` shimmed as `busbar-lite` for Lite, and `busbar-migrate-<version>-x86_64-pc-windows-msvc.zip` for the standalone migrator). To verify a download independently, follow [Verify it yourself](https://getbusbar.com/docs/deploy/binary/#verify-it-yourself) to confirm the release key and verify the cosign signature and timestamp on `SHA256SUMS`. Compare the hash of your downloaded file with the entry for its exact filename. For the default gateway, run

```powershell
Get-FileHash .\busbar-x86_64-pc-windows-msvc.zip -Algorithm SHA256
```

For Lite, check the raw executable against the engine `SHA256SUMS` entry for `busbar-x86_64-pc-windows-msvc-lite.exe`:

```powershell
Get-FileHash .\busbar-x86_64-pc-windows-msvc-lite.exe -Algorithm SHA256
```

## Publishing manifests

The current `busbar-release publish latest` writer targets `bucket/busbar.json`. Keep `bucket/` free of placeholders. After cosign and owner approval checks, stage the manifests in a new directory with

```sh
perl scripts/render-release.pl --migrate-sums "$MIGRATE_SUMS" --migrate-digest "$MIGRATE_APPROVED_DIGEST" \
  "$TAG" "$SUMS" "$APPROVED_DIGEST" "$STAGE"
sh scripts/lint-manifests.sh --release --require-manifests "$STAGE"
```

Supply the stable tag, the verified `SHA256SUMS` and the digest of that manifest from the verified owner-signed release handoff. Never derive the approval digest from an untrusted download. The versioned SBOM identifies the tag. The renderer requires all three packages by default. Append explicit names such as `busbar` to stage a subset. Publish the selected files together in `bucket/`, including the default gateway. When `busbar-lite.json` is present in `bucket/`, `busbar.json` and `busbar-lite.json` share the engine version and must be updated together (note that `busbar-release publish latest` currently updates only `bucket/busbar.json`, so use `render-release.pl` to stage both when `busbar-lite.json` is published). `busbar-migrate.json` tracks its own standalone tool release and may move independently of the engine version.

`busbar.json` pins `busbar-x86_64-pc-windows-msvc.zip` from `https://getbusbar.com/download/busbar/v<version>/`. `busbar-lite.json` pins the canonical raw desktop Lite executable `busbar-x86_64-pc-windows-msvc-lite.exe` (shimmed as `busbar-lite`) from the same engine release. `busbar-migrate.json` requires `--migrate-sums` and `--migrate-digest` and pins `busbar-migrate-<version>-x86_64-pc-windows-msvc.zip` from its standalone tool release at `https://getbusbar.com/download/busbar-migrate/v<version>/` verified against its own `SHA256SUMS` and `busbar-migrate-<version>.cdx.json` SBOM. Release lint checks those bindings, distinct package digests and matching engine versions (`busbar.json` and `busbar-lite.json`). Signature verification belongs to the release pipeline.

## Manifest lint rules

The linter rejects a manifest in any of these cases. The fixtures under `tests/fixtures/` and inline cases in `tests/run.sh` cover each one:

- The file is not strict JSON.
- `version`, `description`, `homepage`, `license`, `hash` or `bin` is missing, or `bin` is empty.
- `version` is not valid semver.
- `hash` is not a 64-character lowercase hexadecimal SHA-256.
- `url`, `homepage` or `autoupdate` uses `http://` instead of `https://`.
- An `architecture` entry has no effective `url` (neither its own nor a top-level fallback).
- A `bin` entry uses path traversal or a drive-qualified path, points at a script extension or a system executable, or is a tuple carrying arguments. Only `[target, alias]` pairs with a validated alias are allowed.
- `license`, `description` or `notes` contains terminal control characters.
- `autoupdate.hash.url` does not expand to an approved, version-specific `/SHA256SUMS` URL without a query or fragment.
- `extract_dir` is absolute or uses path traversal.

## Testing

Run the lint test suite against the fixtures:

```sh
sh tests/run.sh
sh tests/render-release.sh
```

Lint the manifests in the bucket:

```sh
sh scripts/lint-manifests.sh --release bucket
```

## Security

See [SECURITY.md](SECURITY.md) to report vulnerabilities.

## License

Apache-2.0. See [LICENSE](LICENSE).
