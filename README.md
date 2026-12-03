# devbase

Converts an NWN module (`.mod`) to diffable YAML sources and back. Nim rewrite of nwn-devbase; GFF resources become
`src/<ext>/<name>.<ext>.yml`, scripts stay as `.nss`.

## Build

Needs Nim 2.2 and the `gff-yaml` branch of jakkn/neverwinter.nim, expected at `../neverwinter.nim`
(override with `NWN_NIM_DIR`). Its dependencies come from its `nimble.paths`.

```bash
nim c -d:release src/devbase.nim   # -> bin/devbase
nim c -r tests/troundtrip.nim      # library tests
nim c -r tests/tcli.nim            # CLI tests; needs bin/devbase
```

CI builds against the neverwinter.nim commit pinned in `neverwinter.nim.ref`. To bump it, put the full SHA of the new
`jakkn/neverwinter.nim` commit in that file and open a PR.

## Releases

Pushing a tag `vX.Y.Z-rc.N` builds a Linux x86_64 tarball (`devbase`, `nwn_gff`, README) with a `.sha256` and publishes
it as a GitHub prerelease. `vX.Y.Z` makes an official release, and only works for commits already on `master`.
`X.Y.Z` must match `SourceVersion` in `src/devbase.nim`.

## Usage

```
devbase — convert an NWN module to diffable YAML sources and back

Examples:
  devbase extract                      # .mod → src/
  devbase pack                         # src/ + compiled scripts → .mod
  devbase pack --check --dry-run       # CI: fail if any source isn't canonical

Usage:
  devbase extract [--mod=PATH] [-j N] [-n] [-d]
  devbase pack [--out=PATH] [--ncs=DIR] [--check] [-j N] [-n] [-d]
  devbase -h | --help | --version

Options:
  --mod=PATH     module to read  (default: from .nwnproject/devbase.yml)
  --out=PATH     module to write (default: same as --mod)
  --ncs=DIR      compiled scripts (default: .nwnproject/cache/gff)
  --check        fail if a source would be rewritten by extract
  -j, --jobs=N   conversion threads (default: 4)
  -n, --dry-run  do everything except write or delete files
  -d, --debug    show stack traces

Exit codes: 0 ok, 1 error or check failed, 2 usage error.
Run from anywhere inside the module repository.
```

## Configuration

`.nwnproject/devbase.yml` in the repository root:

```yaml
module: My Module
```

The default module file is `server/modules/<module>.mod`. The root is the nearest parent directory containing
`.nwnproject/`; default paths are relative to it, explicit `--mod`, `--out` and `--ncs` paths to the current directory.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | ok |
| 1 | error, or `--check` found a non-canonical source |
| 2 | usage error |
