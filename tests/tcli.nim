## Runs the compiled binary; build it first: nim c -d:release src/devbase.nim
import std/[os, osproc, strutils, unittest, sequtils, algorithm]

const
  Root = currentSourcePath.parentDir.parentDir
  Bin = Root / "bin" / "devbase"
  Fixtures = Root / "tests" / "fixtures" / "src"

proc run(dir, args: string): tuple[output: string, code: int] =
  ## stdout and stderr are captured separately by redirecting stderr to a file.
  let err = getTempDir() / ("devbase-cli-stderr-" & $getCurrentProcessId())
  let (o, c) = execCmdEx("cd " & quoteShell(dir) & " && " & quoteShell(Bin) & " " & args & " 2>" & quoteShell(err))
  defer: removeFile err
  (o & "\0" & readFile(err), c)

proc stdoutOf(r: tuple[output: string, code: int]): string = r.output.split('\0')[0]
proc stderrOf(r: tuple[output: string, code: int]): string = r.output.split('\0')[1]

proc newRepo(name: string, withConfig = true): string =
  result = getTempDir() / ("devbase-cli-" & name)
  removeDir result
  createDir result / ".nwnproject"
  createDir result / "server" / "modules"
  copyDir(Fixtures, result / "src")
  createDir result / ".nwnproject" / "cache" / "gff"
  writeFile(result / ".nwnproject" / "cache" / "gff" / "test_hello.ncs", "NCS V1.0B")
  if withConfig: writeFile(result / ".nwnproject" / "devbase.yml", "module: test\n")

proc tree(dir: string): seq[string] = sorted(toSeq(walkDirRec(dir, relative = true)))

suite "cli":
  require fileExists(Bin)
  let repo = newRepo("main")
  let modPath = repo / "server" / "modules" / "test.mod"

  test "usage errors exit 2 with usage on stderr":
    for args in ["", "bogus", "extract --nope", "extract --check", "pack --mod=x", "extract extra", "normalize extra", "normalize --check"]:
      let r = run(repo, args)
      check r.code == 2
      check r.stdoutOf == ""
      check "Usage:" in r.stderrOf

  test "--help prints full help on stdout":
    let r = run(repo, "--help")
    check r.code == 0
    check r.stdoutOf.startsWith("devbase — convert")
    check "Exit codes:" in r.stdoutOf
    check run(repo, "-h").stdoutOf == r.stdoutOf

  test "--version":
    let r = run(repo, "--version")
    check r.code == 0
    check r.stdoutOf.startsWith("devbase 3.0.0")

  test "pack from a subdirectory finds the root":
    let r = run(repo / "src" / "nss", "pack")
    check r.code == 0
    check fileExists(modPath)
    check toSeq(walkFiles(repo / "server" / "modules" / "*.tmp")).len == 0

  test "--jobs limits threads and rejects bad values":
    check run(repo, "pack -n -j 1").code == 0
    check run(repo, "pack -n --jobs=0").code == 2
    check run(repo, "pack -n --jobs=x").stderrOf.contains("--jobs")

  test "pack creates a missing module directory":
    let fresh = newRepo("fresh")
    removeDir fresh / "server"
    let r = run(fresh, "pack")
    check r.code == 0
    check fileExists(fresh / "server" / "modules" / "test.mod")

  test "extract --dry-run writes and deletes nothing":
    writeFile(repo / "src" / "utw" / "gone.utw.yml", "x")
    let before = tree(repo / "src")
    let r = run(repo, "extract -n")
    check r.code == 0
    check "would delete" in r.stderrOf
    check tree(repo / "src") == before
    removeFile repo / "src" / "utw" / "gone.utw.yml"

  test "pack --dry-run writes no module":
    let target = repo / "dry.mod"
    check run(repo, "pack -n --out=" & quoteShell(target)).code == 0
    check not fileExists(target) and toSeq(walkFiles(repo / "*.tmp")).len == 0

  test "pack --check fails on a non-canonical source":
    let bad = newRepo("bad")
    let f = toSeq(walkFiles(bad / "src" / "uts" / "*.yml"))[0]
    writeFile(f, readFile(f) & "\n# comment\n")
    let r = run(bad, "pack --check --dry-run")
    check r.code == 1
    check "not canonical" in r.stderrOf
    check "devbase extract" in r.stderrOf

  test "pack fails on an unrecognised source with its path and reason":
    let bad = newRepo("misnamed")
    writeFile(bad / "src" / "utw" / "x.utw.yaml", "x")
    writeFile(bad / "src" / "CLAUDE.md", "docs are fine")
    let r = run(bad, "pack -n")
    check r.code == 1
    check "src/utw/x.utw.yaml: wrong extension" in r.stderrOf
    check "CLAUDE.md" notin r.stderrOf

  test "pack fails without compiled scripts unless --no-ncs":
    let bare = newRepo("noncs")
    removeDir bare / ".nwnproject" / "cache"
    let r = run(bare, "pack")
    check r.code == 1
    check "compile" in r.stderrOf and "--no-ncs" in r.stderrOf
    check not fileExists(bare / "server" / "modules" / "test.mod")
    check run(bare, "pack --no-ncs").code == 0
    check fileExists(bare / "server" / "modules" / "test.mod")
    check run(bare, "pack --no-ncs --ncs=x").code == 2

  test "pack --check explains CRLF line endings":
    let crlf = newRepo("crlf")
    let f = toSeq(walkFiles(crlf / "src" / "uts" / "*.yml"))[0]
    writeFile(f, readFile(f).replace("\n", "\r\n"))
    let r = run(crlf, "pack --check --dry-run")
    check r.code == 1
    check "has CRLF line endings; devbase writes LF" in r.stderrOf
    check "core.autocrlf" in r.stderrOf
    check "devbase extract" notin r.stderrOf

  test "normalize rewrites an unrounded float, reports it, and a second run writes nothing":
    let repo2 = newRepo("normalize")
    let f = repo2 / "src" / "uts" / "firelarge002.uts.yml"
    writeFile(f, readFile(f).replace("{type: float, value: 1.5}", "{type: float, value: 1.23456789}"))
    check run(repo2, "pack --check --dry-run").code == 1
    let dry = run(repo2, "normalize --dry-run")
    check dry.code == 0
    check "would write" in dry.stderrOf and "1 written, 1 floats normalized (dry run)" in dry.stderrOf
    check "1.23456789" in readFile(f)
    let r = run(repo2, "normalize")
    check r.code == 0
    check "normalize: 3 files, 1 written, 1 floats normalized" in r.stderrOf
    check "Elevation: {type: float, value: 1.2346}" in readFile(f)
    check toSeq(walkFiles(repo2 / "src" / "uts" / "*.tmp")).len == 0
    check "0 written, 0 floats normalized" in run(repo2, "normalize").stderrOf
    check run(repo2, "pack --check --dry-run").code == 0

  test "pack --check fails after a rule change until normalize is run":
    let repo2 = newRepo("rulechange")
    check run(repo2, "pack --check --dry-run").code == 0
    writeFile(repo2 / ".nwnproject" / "devbase.yml",
        "module: test\nnormalize:\n  - fields: [Elevation]\n    round: 0\n")
    let before = run(repo2, "pack --check --dry-run")
    check before.code == 1
    check "firelarge002.uts.yml: not canonical" in before.stderrOf
    check run(repo2, "normalize").code == 0
    check "value: 2.0" in readFile(repo2 / "src" / "uts" / "firelarge002.uts.yml")
    check run(repo2, "pack --check --dry-run").code == 0
    check "0 written" in run(repo2, "normalize").stderrOf

  test "an invalid normalize config fails before anything is touched":
    let repo2 = newRepo("badrules")
    writeFile(repo2 / ".nwnproject" / "devbase.yml", "module: test\nnormalize:\n  - round: 12\n")
    let before = tree(repo2)
    for cmd in ["normalize", "pack --check --dry-run", "extract -n"]:
      let r = run(repo2, cmd)
      check r.code == 1
      check "devbase.yml" in r.stderrOf and "from 0 to 9" in r.stderrOf
    check run(repo2, "pack --no-ncs -n").code == 0 # without --check, rules are not needed
    check tree(repo2) == before

  test "extract sweeps stale temp files and reports a write failure":
    let t = newRepo("sweep")
    check run(t, "pack").code == 0
    let stale = t / "src" / "utw" / "waypoint002.utw.yml.4242.tmp"
    writeFile(stale, "partial")
    check run(t, "extract").code == 0
    check not fileExists(stale)
    removeDir t / "src" / "utw"
    writeFile(t / "src" / "utw", "blocks the folder")
    let r = run(t, "extract")
    check r.code == 1
    check r.stderrOf.strip.endsWith("extract stopped part-way: src/ is partly updated, fix the cause and run extract again")

  test "missing config explains what to add":
    let r = run(newRepo("noconfig", withConfig = false), "extract")
    check r.code == 1
    check "devbase.yml" in r.stderrOf
    check "module:" in r.stderrOf

  test "no .nwnproject is an error":
    let r = run(getTempDir(), "pack")
    check r.code == 1
    check ".nwnproject" in r.stderrOf
