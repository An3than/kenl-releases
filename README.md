# kenl releases

Signed builds of [kenl](https://kenl.io): microVMs for agents.
This repository holds releases and the installers only.

## Install

Linux and macOS (Apple silicon):

```sh
curl -fsSL https://kenl.io/install.sh | sh
```

Windows (PowerShell):

```powershell
irm https://kenl.io/install.ps1 | iex
```

The installers check every download against `SHA256SUMS` and its Ed25519 signature
(`SHA256SUMS.sig`) with the release key built into them, and install nothing on a mismatch.

## Channels

| Channel | What | Install |
|---|---|---|
| stable | releases | default |
| rc | release candidates | `--channel rc` / `-Channel rc` |
| dev | the newest build of main | `--channel dev` / `-Channel dev` |

Until the first stable release, the installers use the newest release candidate.

## Verify by hand

Each release carries `SHA256SUMS`, `SHA256SUMS.sig` and the installers themselves, so a
script can be read and checked before it runs.
