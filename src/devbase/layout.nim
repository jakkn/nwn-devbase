import std/[os, strutils, options, sequtils, algorithm]
when defined(posix): import std/posix
import neverwinter/[resref, restype]

type Entry* = tuple[rr: ResRef, data: string]

const NssExt = "nss"

proc ymlSuffix(ext: string): string = "." & ext & ".yml"

proc ext*(rr: ResRef): string = getResExt(rr.resType)

proc isScript*(rr: ResRef): bool = rr.ext == NssExt

proc isGff*(data: string): bool =
  data.len >= 56 and data[4 .. 7] == "V3.2"

proc srcPath*(srcDir: string, rr: ResRef): string =
  let ext = rr.ext
  if rr.isScript: srcDir / ext / rr.resRef & "." & ext
  else: srcDir / ext / rr.resRef & ymlSuffix(ext)

proc isSafeName*(rr: ResRef): bool =
  ## False for names that would escape their `src/<ext>/` directory.
  rr.resRef.len > 0 and not rr.resRef.anyIt(it in {'/', '\\', '\0'}) and ".." notin rr.resRef

const MaxResRefLen = 16

proc nameProblem(typeExt, fileName: string): tuple[rr: Option[ResRef], problem: string] =
  ## Checks a file name against the folder it is in (`typeExt`): problem is "" for a valid source.
  let (_, name, ext) = fileName.splitFile
  let isScript = typeExt == NssExt
  let want = "<name>." & (if isScript: NssExt else: typeExt & ".yml")
  if ext != (if isScript: ".nss" else: ".yml"):
    return (none ResRef, "wrong extension, expected " & want)
  let rt = lookupResType(typeExt)
  if rt.isNone: return (none ResRef, "unknown resource type folder")
  if not isScript and not name.endsWith("." & typeExt):
    return (none ResRef, "file type does not match its folder, expected " & want)
  let base = if isScript: name else: name[0 ..< name.len - typeExt.len - 1]
  if base.len == 0: return (none ResRef, "empty resource name")
  if base.len > MaxResRefLen: return (none ResRef, "name longer than " & $MaxResRefLen & " characters")
  try:
    let rr = newResRef(base, rt.get)
    if not rr.isSafeName: return (none ResRef, "unsafe resource name")
    (some rr, "")
  except ValueError:
    (none ResRef, getCurrentExceptionMsg())

proc resRefFromSrcPath*(path: string): Option[ResRef] =
  ## Inverse of srcPath; none for files that are not module sources.
  nameProblem(path.splitFile.dir.lastPathPart, path.extractFilename).rr

proc tmpPath*(path: string): string =
  ## Temp file next to `path`; the process id keeps concurrent runs apart.
  path & "." & $getCurrentProcessId() & ".tmp"

proc isStaleTmp(fileName, typeExt: string): bool =
  ## A leftover `tmpPath` of a source file (from any process).
  if not fileName.endsWith(".tmp"): return false
  let stem = fileName[0 ..< fileName.len - 4]
  let dot = stem.rfind('.')
  if dot < 0: return false
  let pid = stem[dot + 1 .. ^1]
  pid.len > 0 and pid.allIt(it in Digits) and nameProblem(typeExt, stem[0 ..< dot]).problem == ""

type SrcScan* = object
  sources*: seq[tuple[path: string, rr: ResRef]] ## sorted by path
  problems*: seq[string]  ## "path: reason" for everything in a src/ subdirectory that is not a source
  staleTmp*: seq[string]  ## leftover temp files of an interrupted run; ignored, extract removes them

proc isRegularFile(path: string): bool =
  when defined(posix):
    var st: Stat
    lstat(path.cstring, st) == 0 and S_ISREG(st.st_mode)
  else:
    fileExists(path)

proc scanDir(dir: string, result: var SrcScan) =
  let typeExt = dir.lastPathPart
  if lookupResType(typeExt).isNone:
    result.problems.add dir & ": unknown resource type folder"
    return
  for kind, path in walkDir(dir):
    let name = path.extractFilename
    if name.startsWith('.'): continue  # hidden entries (.claude/, .DS_Store, swap files) are never sources
    case kind
    of pcLinkToFile, pcLinkToDir: result.problems.add path & ": symlinks are not supported"
    of pcDir: result.problems.add path & ": nested directories are not supported"
    of pcFile:
      if not path.isRegularFile: result.problems.add path & ": not a regular file"
      elif name.isStaleTmp(typeExt): result.staleTmp.add path
      elif name.endsWith(".tmp"): discard
      else:
        let (rr, problem) = nameProblem(typeExt, name)
        if problem != "": result.problems.add path & ": " & problem
        else: result.sources.add (path, rr.get)

proc scanSrc*(srcDir: string): SrcScan =
  ## Files directly in `srcDir` (docs such as CLAUDE.md) and hidden entries (names starting with `.`)
  ## are ignored. Everything else inside a subdirectory must be a source for that folder or is
  ## reported in `problems`.
  if not dirExists(srcDir): return
  for kind, path in walkDir(srcDir):
    if path.extractFilename.startsWith('.'): continue
    case kind
    of pcDir: scanDir(path, result)
    of pcLinkToDir: result.problems.add path & ": symlinks are not supported"
    else: discard
  result.sources.sort(proc(a, b: auto): int = cmp(a.path, b.path))
  result.problems.sort
  result.staleTmp.sort
