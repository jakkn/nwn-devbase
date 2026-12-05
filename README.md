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

Contributors: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) maps the code, its flows and invariants.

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
  devbase pack --check --dry-run       # CI: fail if any source isn't canonical, write nothing
  devbase pack --check                 # same check, then write the module if it passes
  devbase normalize                    # after changing normalize rules: rewrite src/, then commit

Usage:
  devbase extract [--mod=PATH] [-j N] [-n] [-d]
  devbase pack [--out=PATH] [--ncs=DIR | --no-ncs] [--check] [-j N] [-n] [-d]
  devbase normalize [-j N] [-n] [-d]
  devbase -h | --help | --version

Options:
  --mod=PATH     module to read  (default: from .nwnproject/devbase.yml)
  --out=PATH     module to write (default: same as --mod)
  --ncs=DIR      compiled scripts (default: .nwnproject/cache/gff); pack fails if there are none
  --no-ncs       pack without compiled scripts
  --check        fail if a source would be rewritten by extract; still writes the module
                 when the check passes, unless --dry-run is given
  -j, --jobs=N   conversion threads (default: 4)
  -n, --dry-run  do everything except write or delete files
  -d, --debug    show stack traces

`normalize` applies the rules of .nwnproject/devbase.yml to the sources in src/, in place, so that
`pack --check` accepts them again after the rules changed. Run it once and commit the result.

Exit codes: 0 ok, 1 error or check failed, 2 usage error.
Run from anywhere inside the module repository.
```

`extract` deletes every source file under `src/<ext>/` that is not in the module, so work not yet packed is lost
(files that are not sources, like `CLAUDE.md`, are kept). Run `devbase extract --dry-run` first to see what
would be written and deleted.

devbase owns only source-shaped files: regular files named `*.yml`, `*.yaml` or `*.nss` anywhere under `src/`. Every
other file (`CLAUDE.md`, `README.md`, `notes.txt`, `.gitkeep`, ...) and every hidden entry (names starting with `.`,
like `.claude/`, `.DS_Store` or editor swap files, which are not entered) is ignored by `pack` and `extract` and never
written or deleted, at any depth. A source-shaped file must be a valid source where it is, in `src/<ext>/` directly
(`<name>.<ext>.yml`, or `<name>.nss` in `nss/`, name at most 16 characters): `pack` fails, naming the path and reason,
on one outside a type folder, in an unknown folder or a nested directory, with a wrong extension or file type, or with
a too long name, and on a source-shaped name that is a symlink or not a regular file. Symlinked directories are not
followed, and a symlink is an error only if its name is source-shaped or it is a top-level link named like a type
folder; other symlinks are ignored. `*.tmp` files left by an interrupted run are ignored by `pack` and removed by
`extract`. If `extract` fails while writing it says so: `src/` is then partly updated; fix the cause and run it again.

`pack` also fails if there are scripts but no compiled `.ncs` in the `--ncs` directory: compile first, or pass
`--no-ncs` to pack without compiled scripts. With `--check`, a source that differs only by CRLF line endings is
reported as such (check git's `core.autocrlf` / `.gitattributes`); CRLF is never accepted as canonical.

`pack` fails, writing nothing, if two sources map to the same resource ignoring case (`ZZDup.utw.yml` and
`zzdup.utw.yml`).

## Normalization

The toolset writes noise that has no meaning in the module: floats with more digits than it displays
(`0.95693266`), the same facing as `3.1416` or `-3.1416`, and fields it rewrites on every save. `extract` normalizes
all of it, and `pack --check` rejects a source that normalization would still change, so diffs show real edits only.
By default devbase:

- rounds every float (32-bit) field to 4 decimals; doubles are never rounded;
- wraps angles: a `Bearing` or `Orientation` whose rounded absolute value is at least 3.1415 is written as `3.1416`
  (a toolset writes `3.1415`, `-3.1415`, `3.1416` and `-3.1416` for the same facing);
- removes `Mod_ID` from `ifo` and `Version` from `are`, which are unused or bumped on every area save;
- writes `-0.0` as `0.0` for floats and doubles. This one is always on and cannot be configured.

NaN and infinity are left alone. These are the default rules, as the optional `normalize` key of
`.nwnproject/devbase.yml` would spell them:

```yaml
module: My Module
normalize:                        # optional; these are the defaults
  - fields: "*"                   # every float field
    round: 4                      # decimals; null = keep full precision
  - fields: [Bearing, Orientation]
    wrap: true                    # angle wrap: a rounded |value| >= 3.1415 is written as 3.1416
  - files: [ifo]
    remove: [Mod_ID]
  - files: [are]
    remove: [Version]
```

A rule has optional `fields` (`"*"`, the default, or a list of field labels, exact and case-sensitive) and optional
`files` (a list of resource types such as `are`, `git`, `utc`; default all), and one or more operations: `round` (0 to
9, or `null`), `wrap` (`true` or `false`) and `remove` (a list of labels). `fields` scopes `round` and `wrap`; `remove`
names its own labels, and removes only top-level fields of the resource's root struct, never nested ones.
Anything unknown or mistyped (a key, a type, `round: 12`, a rule with no operation) is an error naming
`devbase.yml`, before any file is touched.

Your rules are added after the defaults. For each float field and each setting (`round`, `wrap`), the last matching
rule that sets it wins, and `remove` lists accumulate. `normalize-defaults: false` (a top-level key, next to
`normalize`) drops the built-in rules, so only yours apply. Wrap runs after rounding, on float fields only; with
`round: null` it compares the unrounded value.

```yaml
normalize:
  - fields: [ZPosition]           # keep this field coarser; the other floats still round to 4
    round: 2
```

```yaml
normalize:
  - files: [utc, utp]             # also drop Comment from creatures and placeables
    remove: [Comment]
```

```yaml
normalize:
  - fields: [Bearing]             # keep the sign the toolset wrote
    wrap: false
```

After changing the rules, run `devbase normalize` once and commit the result. It applies the rules to the YAML sources
in `src/` in place and writes only files whose canonical output changes (`--dry-run` lists them without writing); until
then `pack --check` fails on the sources the new rules would still change. `extract` applies the same rules from then on.

## Configuration

`.nwnproject/devbase.yml` in the repository root:

```yaml
module: My Module
```

The optional `normalize` and `normalize-defaults` keys are described under [Normalization](#normalization); other keys
are an error. The default module file is `server/modules/<module>.mod`. The root is the nearest parent directory containing
`.nwnproject/`; default paths are relative to it, explicit `--mod`, `--out` and `--ncs` paths to the current directory.

## Migrating old sources

`tools/migrate.nim` converts the yaml sources of the old Ruby nwn-lib devbase to this format: drops the
`!nwn-lib.elv.es,2013-07:struct` tags, moves locstring `str_ref` to `value.id`, renames the `cexostr` /
`cexolocstr` types, untags `!binary` VOID data, pads the root `__data_type` to 4 characters and normalizes the result.
It is for one-time use, to move open branches over; scripts (`.nss`) are copied unchanged.

```bash
nim c -d:release -o:bin/migrate tools/migrate.nim
bin/migrate OLD_SRC NEW_SRC
```

## License

MIT, see [LICENSE](LICENSE). Release tarballs also include `nwn_gff`, built from neverwinter.nim (MIT, `LICENSE.neverwinter.nim`).
