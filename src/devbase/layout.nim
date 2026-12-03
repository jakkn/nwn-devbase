import std/[os, strutils, options, sequtils]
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

proc parseSrcPath(path: string): Option[ResRef] =
  let (dir, name, ext) = path.splitFile
  let typeExt = dir.lastPathPart
  if ext == ".nss" and typeExt == NssExt:
    return some newResRef(name, getResType(NssExt))
  if ext != ".yml" or not name.endsWith("." & typeExt): return none ResRef
  let base = name[0 ..< name.len - typeExt.len - 1]
  let rt = lookupResType(typeExt)
  if rt.isNone or base.len == 0: return none ResRef
  some newResRef(base, rt.get)

proc resRefFromSrcPath*(path: string): Option[ResRef] =
  ## Inverse of srcPath; none for files that are not module sources
  ## (including names that are not valid resrefs, e.g. longer than 16 characters).
  try: parseSrcPath(path)
  except ValueError: none ResRef

proc isSafeName*(rr: ResRef): bool =
  ## False for names that would escape their `src/<ext>/` directory.
  rr.resRef.len > 0 and not rr.resRef.anyIt(it in {'/', '\\', '\0'}) and ".." notin rr.resRef
