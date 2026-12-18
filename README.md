# busbar-dist-scoop

This is the Scoop bucket for [Busbar](https://github.com/GetBusbar/busbar), a single-binary LLM gateway. It installs the Busbar 1.6.0 Windows x86_64 release. It is not linked into the default Busbar 1.6.0 distribution. It is a separate public install channel for the released binary.

| | |
|---|---|
| **Kind** | Scoop bucket (Windows package distribution) |
| **Package** | `busbar` |
| **Busbar** | 1.6.0 |
| **Platform** | Windows x86_64 |
| **License** | Apache-2.0 |

[Busbar](https://github.com/GetBusbar/busbar) · [Plugin Guide](https://github.com/GetBusbar/busbar/blob/main/docs/plugins.md) · [Security Policy](SECURITY.md)

## Install

> **Available from Busbar 1.6.0:** `bucket/busbar.json` is generated and published when Busbar 1.6.0 ships via `busbar-release publish latest`. Until that release publishes, `scoop install busbar` will report no manifest in the bucket; download the Windows release archive directly from the [releases page](https://github.com/GetBusbar/busbar/releases).

```powershell
scoop bucket add busbar https://github.com/GetBusbar/busbar-dist-scoop
scoop install busbar

busbar --version
```

The manifest installs the Windows x86_64 ZIP from `https://getbusbar.com/download/`.

## Verifying the download

Windows binaries are not code-signed. Each release ships a `SHA256SUMS` file signed with cosign, and you can use it to check the ZIP yourself:

1. Verify the cosign signature on the release's `SHA256SUMS` by following [Verify it yourself](https://getbusbar.com/docs/deploy/binary/#verify-it-yourself).
2. Hash the downloaded ZIP and compare the result with the `SHA256SUMS` entry for that exact asset name:

   ```powershell
   Get-FileHash .\<busbar-windows-zip> -Algorithm SHA256
   ```

The manifest's `hash` is the SHA-256 of the ZIP, taken from that same `SHA256SUMS` file. Scoop checks the downloaded ZIP against it at install time.

### Publishing guarantees

Every manifest update to `bucket/busbar.json` meets these conditions in `busbar-release publish latest` before it is published to this bucket (this repository's own CI lints the manifest JSON structure and hash policy rather than running `cosign`):

- The cosign signature on the release's `SHA256SUMS` is checked by `busbar-release` before the manifest is generated and pushed.
- The manifest `hash` comes from the `SHA256SUMS` entry that matches the exact asset name of the Windows ZIP.

## Upgrading

### From 1.5.5 to 1.6.0

Refresh the bucket, then confirm that Scoop offers 1.6.0 as the update:

```powershell
scoop update
scoop info busbar
```

`scoop info` shows the version under `Version`; when the bucket has a newer manifest, that line appends `(Update to <version> available)`, e.g. `Version : 1.5.5 (Update to 1.6.0 available)`. Check that line:

- If it shows `(Update to 1.6.0 available)`, the bucket has 1.6.0. Upgrade:

  ```powershell
  scoop update busbar
  busbar --version
  ```

- If there is no update line and `Version` is `1.5.5`, the bucket you added does not have 1.6.0 yet. `scoop update busbar` will leave the install at 1.5.5. Run `scoop bucket list` and check that the `busbar` bucket points to `https://github.com/GetBusbar/busbar-dist-scoop`.

### Routine updates

```powershell
scoop update busbar
```

## Repository layout

| Path | Contents |
|---|---|
| `bucket/` | Bucket directory. The published bucket contains the generated manifest `bucket/busbar.json`. It is produced at release time and is not maintained by hand. |
| `scripts/lint-manifests.sh`, `scripts/lint-manifest.jq`, `scripts/check-strict-json.jq` | Manifest linting and strict-JSON validation |
| `tests/run.sh`, `tests/fixtures/` | Lint test suite with valid and invalid manifest fixtures |
| `SECURITY.md` | How to report security issues |

## Manifest lint rules

The linter rejects a manifest in any of these cases. The fixtures under `tests/fixtures/` cover each one:

- The file is not strict JSON.
- `version`, `description`, `license`, `hash` or `bin` is missing, or `bin` is empty.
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
```

Lint the manifests in the bucket:

```sh
sh scripts/lint-manifests.sh
```

## Security

See [SECURITY.md](SECURITY.md) to report vulnerabilities.

## License

Apache-2.0. See [LICENSE](LICENSE).
