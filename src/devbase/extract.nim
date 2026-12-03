import std/[os, sets, sequtils, options, tables]
import neverwinter/resref
import layout, convert, modfile, project

type ExtractResult* = object
  files*, written*, deleted*: seq[string] ## `written` and `deleted` are what changed (or would, on dry run)
  errors*: seq[string]
  ignored*: CountTable[string] ## resources that are not sources, by extension; the next pack would drop them
  normalized*: int

type SourceFile = tuple[path, data: string, unchanged: bool] ## `data` is dropped when unchanged

proc isCompiled(rr: ResRef): bool = rr.ext == "ncs"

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

proc writeAtomic(path, data: string) =
  let tmp = path & ".tmp"
  try:
    createDir(path.parentDir)
    writeFile(tmp, data)
    moveFile(tmp, path)
  except CatchableError:
    discard tryRemoveFile(tmp)
    raise

proc orphans(srcDir: string, keep: HashSet[string]): seq[string] =
  for dir in walkDir(srcDir):
    if dir.kind != pcDir: continue
    for f in walkFiles(dir.path / "*"):
      if f.resRefFromSrcPath.isSome and f notin keep: result.add f

proc extract*(modPath, srcDir: string, dryRun = false, jobs = DefaultJobs): ExtractResult =
  ## Nothing is written or deleted if any resource failed to convert.
  var entries = readMod(modPath)
  for e in entries:
    if not e.rr.isSafeName: result.errors.add "unsafe resource name: " & $e.rr.resRef
    if not (e.data.isGff or e.rr.isScript or e.rr.isCompiled): result.ignored.inc e.rr.ext
  if result.errors.len > 0: return
  if not entries.anyIt(it.data.isGff and not it.rr.isScript):
    raise userError("no GFF resources in " & modPath, "check that it is a module file; nothing was changed")
  let (files, errors, normalized) = sourceFiles(srcDir, entries, jobs)
  result.errors = errors
  result.normalized = normalized
  result.files = files.mapIt(it.path)
  if errors.len > 0: return
  result.deleted = orphans(srcDir, result.files.toHashSet)
  for f in files:
    if f.unchanged: continue
    result.written.add f.path
    if not dryRun: writeAtomic(f.path, f.data)
  if not dryRun:
    for f in result.deleted: removeFile f
