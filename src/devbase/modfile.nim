import std/[os, streams, tables, sequtils]
import neverwinter/[erf, resman, resref, compressedbuf, exo, checksums]
import layout

proc readMod*(path: string): seq[Entry] =
  let io = openFileStream(path)
  defer: io.close()
  let archive = readErf(io, path)
  for rr in archive.contents:
    result.add (rr, archive.demand(rr).readAll())

const BuildDateOffset = 32 # buildYear, buildDay: 8 bytes in the ERF header

proc writeMod*(path: string, entries: seq[Entry]) =
  ## Entries are sorted by writeErf; the build date is zeroed so that the same
  ## sources always produce the same bytes.
  var data = initTable[ResRef, string]()
  for e in entries: data[e.rr] = e.data
  let io = newStringStream()
  let writer: ErfEntryWriter = proc(rr: ResRef, o: Stream): tuple[bytes: int, sha1: SecureHash] =
    o.write(data[rr])
    var noHash: SecureHash
    (data[rr].len, noHash)
  writeErf(io, "MOD", ErfVersion.V1, ExoResFileCompressionType.None, Algorithm.None,
      entries = entries.mapIt(it.rr), writer = writer)
  for i in 0 ..< 8: io.data[BuildDateOffset + i] = '\0'
  let tmp = path & ".tmp"
  try:
    if path.parentDir != "": createDir(path.parentDir)
    writeFile(tmp, io.data)
    moveFile(tmp, path)
  except CatchableError:
    discard tryRemoveFile(tmp)
    raise
