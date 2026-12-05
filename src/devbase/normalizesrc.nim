import std/[sequtils, strutils]
import layout, convert, normalize

type NormalizeResult* = object
  files*, written*: seq[string] ## `written` is what changed (or would, on dry run)
  errors*: seq[string]
  unrecognised*: seq[string]    ## source-shaped files that are not valid sources where they are; left alone
  normalized*: int              ## float fields changed

proc normalizeSources*(srcDir: string, rules: seq[Rule], dryRun = false, jobs = DefaultJobs): NormalizeResult =
  ## Applies `rules` to the yaml sources in `srcDir`, in place. Nothing is written if any source fails.
  let scan = scanSrc(srcDir)
  result.unrecognised = scan.problems
  let gffs = scan.sources.filterIt(not it.rr.isScript)
  result.files = gffs.mapIt(it.path)
  let converted = yamlsToYaml(gffs.mapIt((it.path, it.rr.ext)), rules, jobs)
  for i, g in gffs:
    if converted[i].err != "":
      result.errors.add(if converted[i].err.startsWith(g.path): converted[i].err else: g.path & ": " & converted[i].err)
    result.normalized += converted[i].normalized
    if not converted[i].unchanged: result.written.add g.path
  if result.errors.len > 0 or dryRun: return
  for i, g in gffs:
    if not converted[i].unchanged: writeAtomic(g.path, converted[i].data)
