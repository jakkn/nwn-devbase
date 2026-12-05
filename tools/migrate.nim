## One-off migration of the old nwn-lib (Ruby devbase) yaml sources to the current format.
## Usage: migrate OLD_SRC NEW_SRC
import std/[os, strutils, sequtils, options, monotimes, times]
import neverwinter/[gffyaml, util]
import ../src/devbase/[layout, normalize]

# The old files tag every struct (document root, nested structs, list items) with
# `!nwn-lib.elv.es,2013-07:struct`. The tag only told the Ruby loader that a mapping is a GFF
# struct; the current schema says the same through `type: struct` / `type: list` and
# `__struct_id`, so dropping the tags loses nothing (and the comma makes them invalid yaml tags).
const StructTag = " !nwn-lib.elv.es,2013-07:struct"
const DataType = "__data_type: "

proc padDataType(text: string): string =
  ## The root file type must be 4 characters wide ("UTI" -> "UTI ").
  let start = text.find(DataType) + DataType.len
  let stop = text.find('\n', start)
  text[0 ..< start] & '"' & text[start ..< stop].alignLeft(4) & '"' & text[stop .. ^1]

proc moveStrRefs(text: string): string =
  ## The old locstring has `str_ref: N` next to `value`; the new one keeps it as `value.id`.
  ## `str_ref` is always directly followed by its `value:` line.
  var lines = text.splitLines
  var i = 0
  while i < lines.len:
    let l = lines[i]
    if l.strip.startsWith("str_ref: "):
      let indent = l.len - l.strip.len
      let id = l.strip["str_ref: ".len .. ^1]
      if i + 1 >= lines.len: raise newException(ValueError, "str_ref on the last line, no value follows: " & l)
      let value = lines[i + 1]
      lines[i + 1] =
        if value.endsWith("{}"): value[0 ..< value.len - 2] & "{id: " & id & "}"
        else: value & "\n" & ' '.repeat(indent + 2) & "id: " & id
      lines.delete(i)
    else: inc i
  lines.join("\n")

proc renameType*(line, oldName, newName: string): string =
  ## Renames `type: oldName` only where it is the `type` key of a mapping: at the start of the line
  ## (after indent and an optional `- `) or after `{` / `, `, and followed by `,`, `}` or the line end.
  ## Text inside values (`name: "type: cexostr"`) is left alone.
  let pat = "type: " & oldName
  var i = 0
  while true:
    let at = line.find(pat, i)
    if at < 0: break
    let stop = at + pat.len
    let before = line[0 ..< at].strip(leading = false)
    let keyPos = before.len == 0 or before.strip == "-" or before.endsWith("{") or before.endsWith(",")
    let endPos = stop == line.len or line[stop] in {',', '}'}
    if keyPos and endPos:
      return line[0 ..< at] & "type: " & newName & line[stop .. ^1]
    i = stop
  line

proc renameTypes*(text, oldName, newName: string): string =
  text.splitLines.mapIt(it.renameType(oldName, newName)).join("\n")

proc modernize*(text: string): string =
  text.moveStrRefs.replace("--- " & StructTag.strip & "\n", "")
      .replace(StructTag, "")
      .renameTypes("cexolocstr", "cexolocstring")
      .renameTypes("cexostr", "cexostring")
      .replace("value: !binary ", "value: ")  # VOID data was base64 under the !binary tag
      .padDataType

proc migrate(oldSrc, newSrc: string) =
  for f in walkDirRec(oldSrc):
    let rr = f.resRefFromSrcPath
    if rr.isNone: continue
    let dest = newSrc / f.relativePath(oldSrc)
    createDir dest.parentDir
    if rr.get.isScript:
      copyFile(f, dest)
      continue
    let root = gffRootFromYaml(modernize(readFile(f)), f)
    discard root.normalize(rr.get.ext, DefaultRules)
    writeFile(dest, root.toYaml)

proc main() =
  if paramCount() != 2: quit "Usage: migrate OLD_SRC NEW_SRC", 2
  setNativeEncoding("utf-8")
  let t = getMonoTime()
  migrate(paramStr(1), paramStr(2))
  echo "migrated in ", (getMonoTime() - t).inMilliseconds, " ms"

when isMainModule: main()
