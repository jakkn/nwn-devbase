# AGENTS.md

Instructions for coding agents working on devbase (Nim rewrite of nwn-devbase). Read `README.md` for
usage and configuration and `docs/ARCHITECTURE.md` for the code map and invariants before changing code.

## Build and test

- Needs Nim 2.2 and neverwinter.nim checked out at `../neverwinter.nim` (or `NWN_NIM_DIR`), at the commit
  in `neverwinter.nim.ref`.
- Build: `nim c -d:release src/devbase.nim` (output `bin/devbase`).
- Test: `nim c -r tests/troundtrip.nim`, `nim c -r tests/tcli.nim` (needs `bin/devbase` built first) and
  `nim c -r tests/tmigrate.nim`. CI runs all three, plus `nim c -o:bin/migrate tools/migrate.nim`.
- For a C++ backend build use `nimble cpp`; `nim c --backend:cpp` is ignored.
- Run the tests before every commit. A change to behaviour needs a test in the matching file.

## Bumping neverwinter.nim

- Change the full SHA in `neverwinter.nim.ref`. CI builds against it and runs its YAML tests against `yq`
  (step "Test neverwinter.nim YAML against yq"), so the pinned commit must pass them.
- Refer to it as "neverwinter.nim", or by module (`gffyaml`, `writeErf`), in code and docs.

## Releases

- Tag `vX.Y.Z-rc.N` for prereleases (allowed from any branch).
- `vX.Y.Z` is allowed only on a commit already on `master`; CI refuses it otherwise.
- `X.Y.Z` must equal `SourceVersion` in `src/devbase.nim` and the version in `devbase.nimble`.
- Never merge pull requests, and never cut an official release unless the maintainer asks.

## Sources in `src/`

- devbase owns only source-shaped files (`*.yml`, `*.yaml`, `*.nss` in a type folder). Everything else
  anywhere in `src/` is ignored, and hidden entries are skipped at any depth, because editors and agents
  drop files there (`.claude/`, `CLAUDE.md`).
- Extend that general rule (`src/devbase/layout.nim`); never add a one-file exception.

## Normalization

- Defaults are `DefaultRules` in `src/devbase/normalize.nim`, overridable per project in
  `.nwnproject/devbase.yml` (`normalize`, `normalize-defaults`), so users can fix a noisy field without
  waiting for a release.
- Rounding must keep matching the Ruby toolchain's 4-decimal rounding, so existing repositories do not
  churn.
- Any change to the defaults changes every user's sources: document it in the README "Normalization"
  section and call it out in the PR.

## Invariants

- Output must stay deterministic (same sources give the same `.mod` bytes) and memory bounded. The
  invariants in `docs/ARCHITECTURE.md` say how; do not weaken them.
- Commands convert everything first and write only if there were no errors.

## Docs

- The README usage block is a hand copy of the `Usage` string and `--help` text in `src/devbase.nim`:
  change both together.
- Update `docs/ARCHITECTURE.md` when you change a module's role or an invariant.

## Public repository

- Do not name downstream private modules or servers in code, commits, PRs or docs; use generic examples.

## Commits and pull requests

- Subject about 70 characters, body explains why.
- Do not put AI model identifiers in commit messages or PR text.
- Push a branch and open a PR; never push to `master`.
