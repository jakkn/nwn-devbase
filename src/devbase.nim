import std/[os, strutils, tables, sequtils, algorithm]
import docopt
import devbase/[extract, pack, project, convert, normalizesrc, normalize]

const
  SourceVersion = "3.0.0"
  Version {.strdefine: "devbaseVersion".} = SourceVersion
  NwnNimDir {.strdefine.} = ""
  NwnNimVersion = staticExec("git -C " & NwnNimDir & " rev-parse --short HEAD").strip

const Usage = """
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
"""

const
  CrlfHint = "has CRLF line endings; devbase writes LF (check git's core.autocrlf / .gitattributes)"
  StoppedLine = "extract stopped part-way: src/ is partly updated, fix the cause and run extract again"

proc log(line: string) = stderr.writeLine line

proc optOr(args: Table[string, Value], key, default: string): string =
  if args[key].kind == vkNone: default else: $args[key]

proc jobs(args: Table[string, Value]): int =
  let s = optOr(args, "--jobs", $DefaultJobs)
  result = try: parseInt(s) except ValueError: 0
  if result < 1:
    stderr.writeLine "Error: --jobs must be a positive number, got " & s
    stderr.writeLine "Run devbase --help for usage."
    quit(2)

proc runExtract(args: Table[string, Value]): int =
  let root = findRoot()
  let rules = normalizeRules(root)
  let modPath = args.optOr("--mod", "")
  let modFile = if modPath == "": defaultModPath(root) else: modPath
  if not fileExists(modFile):
    raise userError("module file not found: " & modFile, "pass --mod=PATH or check .nwnproject/devbase.yml")
  let dry = bool(args["--dry-run"])
  let r = extract(modFile, root / "src", dry, jobs(args), rules)
  if r.errors.len > 0:
    r.errors.apply(log)
    raise userError($r.errors.len & " resources failed to convert; nothing was written")
  r.unrecognised.apply(proc(f: string) = log "warning: left alone, not a source: " & f)
  if r.ignored.len > 0:
    let parts = toSeq(r.ignored.pairs).sortedByIt(it[0]).mapIt(it[0] & " x" & $it[1])
    log "warning: ignored " & $toSeq(r.ignored.values).foldl(a + b) & " resources: " & parts.join(", ") & " (the next pack would drop them)"
  for f in r.written: log (if dry: "would write " else: "wrote ") & f
  for f in r.deleted: log (if dry: "would delete " else: "deleted ") & f
  log "extract: $1 files, $2 written, $3 deleted, $4 floats normalized$5" %
      [$r.files.len, $r.written.len, $r.deleted.len, $r.normalized, if dry: " (dry run)" else: ""]
  0

proc runNormalize(args: Table[string, Value]): int =
  let root = findRoot()
  let dry = bool(args["--dry-run"])
  let r = normalizeSources(root / "src", normalizeRules(root), dry, jobs(args))
  r.errors.apply(log)
  if r.errors.len > 0:
    raise userError($r.errors.len & " sources failed to convert; nothing was written")
  r.unrecognised.apply(proc(f: string) = log "warning: left alone, not a source: " & f)
  for f in r.written: log (if dry: "would write " else: "wrote ") & f
  log "normalize: $1 files, $2 written, $3 floats normalized$4" %
      [$r.files.len, $r.written.len, $r.normalized, if dry: " (dry run)" else: ""]
  0

proc runPack(args: Table[string, Value]): int =
  let root = findRoot()
  let outPath = args.optOr("--out", "")
  let target = if outPath == "": defaultModPath(root) else: outPath
  let ncsDir = args.optOr("--ncs", defaultNcsDir(root))
  let dry = bool(args["--dry-run"])
  let check = bool(args["--check"])
  let rules = if check: normalizeRules(root) else: DefaultRules # rules only matter to the check
  let r = pack(root / "src", target, ncsDir, check, dry, jobs(args), bool(args["--no-ncs"]), rules)
  r.errors.apply(log)
  r.notCanonical.apply(proc(f: string) =
    log f & ": " & (if f in r.crlf: CrlfHint else: "not canonical"))
  if r.errors.len > 0:
    raise userError($r.errors.len & " errors in the sources; nothing was written")
  if r.notCanonical.len > 0:
    let fix = if r.crlf.len == r.notCanonical.len: "" else: "run devbase extract"
    raise userError($r.notCanonical.len & " files are not canonical", fix)
  log "pack: $1 resources$2" % [$r.entries, if dry: " (dry run, nothing written)" else: " -> " & target]
  0

proc versionText(): string =
  result = "devbase " & Version
  if NwnNimVersion != "": result.add "\nneverwinter.nim " & NwnNimVersion

proc parseArgs(): Table[string, Value] =
  # help=false: docopt would print help via quit(0) but writes usage errors itself; do both here.
  try:
    result = docopt(Usage, help = false, quit = false)
  except DocoptExit as e:
    stderr.writeLine e.usage
    quit(2)
  if bool(result["--help"]) or bool(result["-h"]):
    stdout.write Usage
    quit(0)
  if bool(result["--version"]):
    echo versionText()
    quit(0)
  discard jobs(result) # validate early: a bad value is a usage error

proc main() =
  let args = parseArgs()
  let debug = bool(args["--debug"])
  try:
    quit(if bool(args["extract"]): runExtract(args)
         elif bool(args["normalize"]): runNormalize(args)
         else: runPack(args))
  except ExtractStopped as e:
    stderr.writeLine "Error: " & e.msg
    stderr.writeLine StoppedLine
    quit(1)
  except CatchableError as e:
    if debug: stderr.writeLine e.getStackTrace()
    stderr.writeLine "Error: " & e.msg
    if e of UserError and (ref UserError)(e).fix != "": stderr.writeLine "Fix: " & (ref UserError)(e).fix
    quit(1)

main()
