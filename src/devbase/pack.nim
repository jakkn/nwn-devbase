import std/[os, sequtils, strutils, tables]
import neverwinter/[resref, restype]
import layout, convert, modfile, project, normalize

proc duplicates(files: seq[tuple[path: string, rr: ResRef]]): seq[string] =
  ## Sources that map to the same resource: resource names are case-insensitive in the module.
  var seen: Table[(string, string), string]
  for f in files:
    let key = (f.rr.ext, f.rr.resRef.toLowerAscii)
    if key in seen: result.add f.path & ": same resource as " & seen[key] & " (names are case-insensitive)"
    else: seen[key] = f.path

proc hasNcs(ncsDir: string): bool =
  for f in walkFiles(ncsDir / "*.ncs"): return true

proc compiled(ncsDir: string, scripts: seq[ResRef]): seq[Entry] =
  ## Every *.ncs in `ncsDir`; warns about ones whose source script is gone or whose name is invalid.
  for f in walkFiles(ncsDir / "*.ncs"):
    try:
      let rr = newResRef(f.splitFile.name, getResType("ncs"))
      if newResRef(rr.resRef, getResType("nss")) notin scripts:
        stderr.writeLine "warning: stale ", f, " has no source script"
      result.add (rr, readFile(f))
    except ValueError:
      stderr.writeLine "warning: skipping ", f, ": ", getCurrentExceptionMsg()

type PackResult* = object
  errors*: seq[string]       ## files that failed to convert, and entries in src/ that are not sources
  notCanonical*: seq[string] ## with `check`: files that do not round-trip to identical yaml
  crlf*: seq[string]         ## the notCanonical files that differ only by CRLF line endings
  entries*: int

proc ok*(r: PackResult): bool = r.errors.len == 0 and r.notCanonical.len == 0

proc pack*(srcDir, outPath, ncsDir: string, check: bool, dryRun = false, jobs = DefaultJobs, noNcs = false,
           rules = DefaultRules): PackResult =
  ## The module is written only if nothing failed and not `dryRun`.
  ## Fails unless `ncsDir` holds compiled scripts, if there are scripts and not `noNcs`.
  let scan = scanSrc(srcDir)
  let files = scan.sources
  if files.len == 0 and scan.problems.len == 0:
    raise userError("no module sources in " & srcDir, "run devbase from the module repository, or run devbase extract first")
  result.errors = scan.problems & duplicates(files)
  if result.errors.len > 0: return
  if not noNcs and files.anyIt(it.rr.isScript) and not hasNcs(ncsDir):
    let why = if dirExists(ncsDir): "contains no .ncs files" else: "not found"
    raise userError("compiled scripts directory " & ncsDir & " " & why,
        "compile the scripts first, or pass --no-ncs to pack without compiled scripts")
  let gffs = files.filterIt(not it.rr.isScript)
  var converted = yamlsToGff(gffs.mapIt((it.path, it.rr.ext)), check, rules, jobs)
  var entries: seq[Entry]
  for i, g in gffs:
    if converted[i].err != "": result.errors.add(if converted[i].err.startsWith(g.path): converted[i].err else: g.path & ": " & converted[i].err)
    elif converted[i].roundTripDiffers:
      result.notCanonical.add g.path
      if converted[i].crlfOnly: result.crlf.add g.path
    else: entries.add (g.rr, move converted[i].data)
  let scripts = files.filterIt(it.rr.isScript)
  for s in scripts: entries.add (s.rr, readFile(s.path))
  if not noNcs: entries.add compiled(ncsDir, scripts.mapIt(it.rr))
  result.entries = entries.len
  if result.ok and not dryRun: writeMod(outPath, entries)
