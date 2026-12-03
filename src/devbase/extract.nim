import std/[os, sets, sequtils, options]
import neverwinter/resref
import layout, convert, modfile

type ExtractResult* = object
  files*, written*, deleted*: seq[string] ## `written` and `deleted` are what changed (or would, on dry run)
  errors*: seq[string]
  normalized*: int

type SourceFile = tuple[path, data: string, unchanged: bool] ## `data` is dropped when unchanged

proc isCurrent(path, data: string): bool = fileExists(path) and readFile(path) == data

proc sourceFiles(srcDir: string, entries: var seq[Entry], jobs: int): tuple[files: seq[SourceFile], errors: seq[string], normalized: int] =
  ## Scripts verbatim, GFF resources as yaml; everything else (e.g. .ncs) is ignored.
  ## Takes the GFF data out of `entries`.
  var rrs: seq[ResRef]
  var items: seq[GffItem]
  for e in entries.mitems:
    if e.data.isGff and not e.rr.isScript:
      rrs.add e.rr
      items.add (data: move e.data, ext: e.rr.ext, current: srcPath(srcDir, e.rr))
  var yamls = gffsToYaml(items, jobs)
  for i, rr in rrs:
    if yamls[i].err != "": result.errors.add $rr & ": " & yamls[i].err
    else:
      result.files.add (srcPath(srcDir, rr), move yamls[i].data, yamls[i].unchanged)
      result.normalized += yamls[i].normalized
  for e in entries:
    if e.rr.isScript:
      let path = srcPath(srcDir, e.rr)
      let same = isCurrent(path, e.data)
      result.files.add (path, (if same: "" else: e.data), same)

proc orphans(srcDir: string, keep: HashSet[string]): seq[string] =
  for dir in walkDir(srcDir):
    if dir.kind != pcDir: continue
    for f in walkFiles(dir.path / "*"):
      if f.resRefFromSrcPath.isSome and f notin keep: result.add f

proc extract*(modPath, srcDir: string, dryRun = false, jobs = DefaultJobs): ExtractResult =
  ## Nothing is written or deleted if any resource failed to convert.
  var entries = readMod(modPath)
  let (files, errors, normalized) = sourceFiles(srcDir, entries, jobs)
  result = ExtractResult(errors: errors, normalized: normalized, files: files.mapIt(it.path))
  if errors.len > 0: return
  for f in files:
    if f.unchanged: continue
    result.written.add f.path
    if not dryRun:
      createDir(f.path.parentDir)
      writeFile(f.path, f.data)
  result.deleted = orphans(srcDir, result.files.toHashSet)
  if not dryRun:
    for f in result.deleted: removeFile f
