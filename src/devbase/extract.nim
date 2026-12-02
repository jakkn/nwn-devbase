import std/[os, sets, sequtils, options]
import neverwinter/resref
import layout, convert, modfile

type ExtractResult* = object
  files*, written*, deleted*: seq[string] ## `written` and `deleted` are what changed (or would, on dry run)
  errors*: seq[string]
  normalized*: int

proc sourceFiles(srcDir: string, entries: seq[Entry], jobs: int): tuple[files: seq[tuple[path, data: string]], errors: seq[string], normalized: int] =
  ## Scripts verbatim, GFF resources as yaml; everything else (e.g. .ncs) is ignored.
  let gffs = entries.filterIt(it.data.isGff and not it.rr.isScript)
  let yamls = gffsToYaml(gffs.mapIt((data: it.data, ext: it.rr.ext)), jobs)
  for i, g in gffs:
    if yamls[i].err != "": result.errors.add $g.rr & ": " & yamls[i].err
    else:
      result.files.add (srcPath(srcDir, g.rr), yamls[i].data)
      result.normalized += yamls[i].normalized
  for e in entries.filterIt(it.rr.isScript):
    result.files.add (srcPath(srcDir, e.rr), e.data)

proc orphans(srcDir: string, keep: HashSet[string]): seq[string] =
  for dir in walkDir(srcDir):
    if dir.kind != pcDir: continue
    for f in walkFiles(dir.path / "*"):
      if f.resRefFromSrcPath.isSome and f notin keep: result.add f

proc isCurrent(path, data: string): bool = fileExists(path) and readFile(path) == data

proc extract*(modPath, srcDir: string, dryRun = false, jobs = DefaultJobs): ExtractResult =
  ## Nothing is written or deleted if any resource failed to convert.
  let (files, errors, normalized) = sourceFiles(srcDir, readMod(modPath), jobs)
  result = ExtractResult(errors: errors, normalized: normalized, files: files.mapIt(it.path))
  if errors.len > 0: return
  for f in files.filterIt(not isCurrent(it.path, it.data)):
    result.written.add f.path
    if not dryRun:
      createDir(f.path.parentDir)
      writeFile(f.path, f.data)
  result.deleted = orphans(srcDir, result.files.toHashSet)
  if not dryRun:
    for f in result.deleted: removeFile f
