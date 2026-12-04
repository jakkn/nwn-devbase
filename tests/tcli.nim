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
  if withConfig: writeFile(result / ".nwnproject" / "devbase.yml", "module: test\n")

proc tree(dir: string): seq[string] = sorted(toSeq(walkDirRec(dir, relative = true)))

suite "cli":
  require fileExists(Bin)
  let repo = newRepo("main")
  let modPath = repo / "server" / "modules" / "test.mod"

  test "usage errors exit 2 with usage on stderr":
    for args in ["", "bogus", "extract --nope", "extract --check", "pack --mod=x", "extract extra"]:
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
    check not fileExists(modPath & ".tmp")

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
    check not fileExists(target) and not fileExists(target & ".tmp")

  test "pack --check fails on a non-canonical source":
    let bad = newRepo("bad")
    let f = toSeq(walkFiles(bad / "src" / "uts" / "*.yml"))[0]
    writeFile(f, readFile(f) & "\n# comment\n")
    let r = run(bad, "pack --check --dry-run")
    check r.code == 1
    check "not canonical" in r.stderrOf
    check "devbase extract" in r.stderrOf

  test "missing config explains what to add":
    let r = run(newRepo("noconfig", withConfig = false), "extract")
    check r.code == 1
    check "devbase.yml" in r.stderrOf
    check "module:" in r.stderrOf

  test "no .nwnproject is an error":
    let r = run(getTempDir(), "pack")
    check r.code == 1
    check ".nwnproject" in r.stderrOf
