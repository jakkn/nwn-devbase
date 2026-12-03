import std/[os, streams, tables, sequtils, strutils]
import neverwinter/[erf, resman, resref, compressedbuf, exo, checksums]
import layout

proc readMod*(path: string): seq[Entry] =
  let io = openFileStream(path)
  defer: io.close()
  let archive = readErf(io, path)
  for rr in archive.contents:
    result.add (rr, archive.demand(rr).readAll())

const BuildDateOffset = 32 # buildYear, buildDay: 8 bytes in the ERF header

proc writeModFile(tmp: string, entries: seq[Entry]) =
  var index = initTable[ResRef, ptr string]() # pointers: a closure would copy `entries`
  for i in 0 ..< entries.len: index[entries[i].rr] = unsafeAddr entries[i].data
  let writer: ErfEntryWriter = proc(rr: ResRef, o: Stream): tuple[bytes: int, sha1: SecureHash] =
    let data = index[rr]
    o.write(data[])
    var noHash: SecureHash
    (data[].len, noHash)
  let io = openFileStream(tmp, fmWrite)
  defer: io.close()
  writeErf(io, "MOD", ErfVersion.V1, ExoResFileCompressionType.None, Algorithm.None,
      entries = entries.mapIt(it.rr), writer = writer)
  io.setPosition(BuildDateOffset)
  io.write(repeat('\0', 8))

proc writeMod*(path: string, entries: seq[Entry]) =
  ## Entries are sorted by writeErf; the build date is zeroed so that the same
  ## sources always produce the same bytes. Streamed to a temp file, never held in memory.
  let tmp = path & ".tmp"
  try:
    if path.parentDir != "": createDir(path.parentDir)
    writeModFile(tmp, entries)
    moveFile(tmp, path)
  except CatchableError:
    discard tryRemoveFile(tmp)
    raise
