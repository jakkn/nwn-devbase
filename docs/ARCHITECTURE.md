# Architecture

devbase converts a Neverwinter Nights module (`.mod`, an ERF archive of GFF resources and scripts) into
diffable YAML sources under `src/`, and packs them back into a byte-reproducible `.mod`. It is one Nim
binary (about 1,600 lines) that converts in parallel on plain threads. All GFF, ERF and YAML work comes
from neverwinter.nim, specifically the `gff-yaml` branch of jakkn/neverwinter.nim pinned by commit SHA in
`neverwinter.nim.ref`, which adds `neverwinter/gffyaml.nim` (an upstream PR is open). Usage and
configuration are in [README.md](../README.md); this file is the map.

## Bird's-eye view

The toolset writes noisy binary GFF (spurious float digits, angles flipping between +PI and -PI). devbase
makes the repository the source of truth: `extract` writes one YAML file per GFF resource
(`src/<ext>/<name>.<ext>.yml`) and keeps scripts as `.nss`; `pack` turns the tree plus compiled `.ncs`
files back into a `.mod`. Two ideas hold it together:

- **Canonical YAML.** Each resource has exactly one text form: `toYaml` output after the normalization
  rules ran. `pack --check` rejects any source that `extract` would rewrite, so diffs show only real edits.
- **Fail before writing.** Every command converts everything first, collects errors, and touches the disk
  only if there were none.

```mermaid
flowchart LR
  CLI["devbase.nim (CLI)"] --> Project["project.nim (root, config)"]
  CLI --> Ops["extract.nim, pack.nim, normalizesrc.nim"]
  Ops --> Layout["layout.nim (src/ scan, names)"]
  Ops --> Convert["convert.nim (thread pool)"]
  Ops --> Modfile["modfile.nim (ERF read/write)"]
  Convert --> Normalize["normalize.nim (rules, floats)"]
  Project --> Normalize
  Convert --> Nim[("neverwinter.nim: gff, gffyaml")]
  Modfile --> Nim2[("neverwinter.nim: erf")]
  Project --> Cfg[/".nwnproject/devbase.yml"/]
```

## Codemap

Paths are under `src/devbase/` unless shown.

- **`src/devbase.nim`**: docopt CLI; its `Usage` string is the source of truth for flags (README copies
  it). `runExtract`, `runPack`, `runNormalize` print `Error:` / `Fix:` for `UserError`. Exit 0 ok, 1 error
  or check failed, 2 usage. Holds `SourceVersion`.
- **`project.nim`**: `findRoot` (nearest ancestor with `.nwnproject/`), default paths, `normalizeRules`
  (parses `normalize` and `normalize-defaults`), and `UserError`.
- **`layout.nim`**: `ResRef` <-> path mapping, `isSafeName`, `writeAtomic`, and `scanSrc`, which sorts
  everything under `src/` into `sources`, `problems` and `staleTmp`.
- **`convert.nim`**: per-resource conversion (`gffToYaml`, `yamlToGff`, `yamlToYaml`) and the worker pool
  (`parallel`, `worker`). The only module that calls neverwinter.nim's GFF/YAML API.
- **`normalize.nim`**: `Rule`, `DefaultRules`, `normalize(root, ext, rules)`: removes named top-level
  fields, rounds 32-bit floats, wraps `Bearing`/`Orientation`, turns `-0.0` into `0.0`.
- **`extract.nim`, `pack.nim`, `normalizesrc.nim`**: one exported proc each, returning a result object
  (`ExtractResult`, `PackResult`, `NormalizeResult`); the CLI decides what to print or raise.
  `devbase normalize` rewrites only sources whose normalized text differs, and nothing if any fails.
- **`modfile.nim`**: `readMod` (all entries into memory) and `writeMod` (streams a temp file via
  `writeErf`, zeroes the build date, renames into place).
- **`tools/migrate.nim`**: rewrites the Ruby nwn-lib YAML into the current schema. Not in the binary.
- **`tests/`**: `troundtrip.nim` (library), `tcli.nim` (runs `bin/devbase`), `tmigrate.nim`. Build flags
  are in `config.nims`; CI and the release flow are `.github/workflows/ci.yml` and the README's Releases.
- **neverwinter.nim (external)**: found via `config.nims` (`../neverwinter.nim` or `NWN_NIM_DIR`). devbase
  relies on `gff`, `readGffRoot`, `toYaml` / `gffRootFromYaml` (canonical, yq-stable schema; the reader
  rejects tags, nulls and non-canonical integers and names the field path) and `readErf` / `writeErf`.

## Key flows

### extract (`.mod` -> `src/`)

`runExtract` loads rules first, reads the whole module, rejects unsafe names, and converts all GFF
resources in the pool (a worker drops its result if it equals the file on disk). Scripts are taken
verbatim. Only after every conversion succeeded does it delete stale temp files, write changed files and
delete orphaned sources. `.ncs` entries are skipped silently; other resources are warned about because the
next `pack` would drop them. `--dry-run` stops before the writes.

### pack, with `--check` (`src/` + `.ncs` -> `.mod`)

`pack` scans `src/`, rejects duplicates, converts every YAML source to GFF in the pool, then adds `.nss`
sources and every `*.ncs` from the cache directory. With `--check`, each worker also normalizes and
re-serializes the parsed source and compares it to the file text; a difference is `notCanonical` (flagged
`crlf` if only line endings differ). `--check` without `--dry-run` still writes the module when it passes.

```mermaid
sequenceDiagram
  participant CLI as devbase.nim
  participant K as pack.nim
  participant C as convert.nim
  participant M as modfile.nim
  CLI->>K: pack with check and dry-run
  K->>C: yamlsToGff
  opt check requested
    C->>C: normalize, re-serialize and compare with file text
  end
  C-->>K: GFF bytes and verdicts
  alt errors, non-canonical files or dry-run
    K-->>CLI: result, nothing written
  else
    K->>M: writeMod
  end
```

## Invariants

- **Extract is all-or-nothing on conversion.** Nothing is written or deleted if any resource failed, had an
  unsafe name, or the module has no GFF. A failure while writing raises `ExtractStopped` and leaves `src/`
  partly updated.
- **Pack writes only a fully valid module.** `writeMod` is reached only if `result.ok and not dryRun`.
- **Same sources give the same `.mod` bytes.** neverwinter.nim's `writeErf` sorts entries (for
  reproducibility, per its source comment) and `writeMod` zeroes the build date (`BuildDateOffset`).
  Tested in `tests/troundtrip.nim` ("packing twice").
- **One code path defines canonical form.** `extract`, `normalize` and `pack --check` all do `normalize`
  then `toYaml` (in `convert.nim`), so check passes exactly when extract would not change the file. CRLF is
  never canonical.
- **devbase owns only source-shaped files** (`*.yml`, `*.yaml`, `*.nss`). Each must be a valid source
  directly in `src/<ext>/` or `pack` fails naming it. Everything else, and every hidden entry, is ignored
  and never written or deleted; symlinked directories are not followed (`scanSrc`, `sourceProblem`).
  Source and module writes are atomic (temp file plus rename).
- **Extract deletes only recognised sources** missing from the module; unsaved work in `src/` is lost by
  design. Names stay inside `src/<ext>/` and are unique case-insensitively (`isSafeName`, `duplicates`).
  Missing compiled scripts are a `pack` error unless `--no-ncs`.
- **Bad configuration fails before any file is touched.** `parseRules` rejects unknown keys and bad values;
  `runExtract` and `runNormalize` load rules first. Caveat: `runPack` loads them only with `--check`.
- **No heap object crosses a thread boundary.** Workers get a pointer to caller-owned arrays, write into
  their own result slot, and are all joined. taskpools corrupted strings under ORC.
- **Version agreement.** `SourceVersion`, `devbase.nimble` and the tag must agree; official tags only on
  `master`. Enforced in CI only (`Resolve version`, `Create release`).

## Cross-cutting concerns

**Memory and threads.** Default 4 threads (`DefaultJobs`). Workers read their own input, drop it, and call
`GC_runOrc()` after each item because GFF/YAML trees hold cycles. `setNativeEncoding("utf-8")` runs inside
each conversion (GFF strings default to windows-1252).

**Errors.** Library procs return error lists; the CLI raises `UserError` with a `fix`. Warnings go to
stderr, so stdout stays clean (only `--version` and `--help` print there).

## Key decisions

- **Nim on neverwinter.nim instead of Ruby on nwn-lib.** One native binary that extracts or packs a
  45 MB module in seconds instead of minutes, and the GFF/YAML code lives in a library others use. The
  Ruby version stays in git history and in the Docker image `jakkn/nwn-devbase:27ee441`.
- **neverwinter.nim's YAML schema, not our own.** Sources can be edited with standard tools such as yq,
  and the format is maintained with the library.
- **Plain threads, not taskpools.** taskpools corrupted strings under ORC (`convert.nim` says why).
- **Normalization: defaults plus project rules.** The defaults reproduce the Ruby toolchain's rounding, so
  migrated repositories don't churn and nobody has to configure anything. Projects can add or drop rules
  in `devbase.yml` to silence a noisy field without waiting for a release.
- **devbase owns only source-shaped files in `src/`.** Editors and agents leave their own files there, so
  anything that isn't a source is ignored instead of failing the build.
