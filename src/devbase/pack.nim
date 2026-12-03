import std/[os, sequtils, algorithm, options, strutils]
import neverwinter/[resref, restype]
import layout, convert, modfile, project

proc collect(srcDir: string): seq[tuple[path: string, rr: ResRef]] =
  if not dirExists(srcDir): return
  for f in walkDirRec(srcDir):
    let rr = f.resRefFromSrcPath
    if rr.isSome: result.add (f, rr.get)
  result.sort(proc(a, b: auto): int = cmp(a.path, b.path))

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
  if result.len == 0 and scripts.len > 0:
    let why = if dirExists(ncsDir): "contains no .ncs files" else: "not found"
    stderr.writeLine "warning: compiled scripts directory ", ncsDir, " ", why, "; the module will have no compiled scripts"

type PackResult* = object
  errors*: seq[string]       ## files that failed to convert
  notCanonical*: seq[string] ## with `check`: files that do not round-trip to identical yaml
  entries*: int

proc ok*(r: PackResult): bool = r.errors.len == 0 and r.notCanonical.len == 0

proc pack*(srcDir, outPath, ncsDir: string, check: bool, dryRun = false, jobs = DefaultJobs): PackResult =
  ## The module is written only if nothing failed and not `dryRun`.
  let files = collect(srcDir)
  if files.len == 0: raise userError("no module sources in " & srcDir, "run devbase from the module repository, or run devbase extract first")
  let gffs = files.filterIt(not it.rr.isScript)
  var converted = yamlsToGff(gffs.mapIt((it.path, it.rr.ext)), check, jobs)
  var entries: seq[Entry]
  for i, g in gffs:
    if converted[i].err != "": result.errors.add(if converted[i].err.startsWith(g.path): converted[i].err else: g.path & ": " & converted[i].err)
    elif converted[i].roundTripDiffers: result.notCanonical.add g.path
    else: entries.add (g.rr, move converted[i].data)
  let scripts = files.filterIt(it.rr.isScript)
  for s in scripts: entries.add (s.rr, readFile(s.path))
  entries.add compiled(ncsDir, scripts.mapIt(it.rr))
  result.entries = entries.len
  if result.ok and not dryRun: writeMod(outPath, entries)
