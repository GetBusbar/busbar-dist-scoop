# busbar-dist-scoop

Scoop bucket for [Busbar](https://getbusbar.com), a single-binary LLM gateway.

```powershell
scoop bucket add busbar https://github.com/GetBusbar/busbar-dist-scoop
scoop install busbar

busbar --version
```

The manifest installs the Windows x86_64 zip from `https://getbusbar.com/download/`. Windows binaries are not
code-signed; verify a download with the release's cosign-signed `SHA256SUMS`
(<https://getbusbar.com/docs/deploy/binary/#verify-it-yourself>). The manifest's `hash` is the zip's sha256 from
that file.

## Upgrading

```powershell
scoop update busbar
```

## How the manifest is produced

The release pipeline (`busbar-release publish latest` in the release tooling) generates and commits
`bucket/busbar.json`. Before publishing a manifest update, the pipeline verifies the cosign signature on
`SHA256SUMS` and uses the SHA-256 entry that matches the Windows ZIP's exact asset name.

This repository is maintained on the private forge and mirrored to GitHub.
