import std/[math, tables]
import neverwinter/gff

const AngleLabels = ["Bearing", "Orientation"]
# The toolset flips angles between +PI and -PI, which is the same rotation. Anything within
# 1e-4 rad of +-PI is written as +PI so that it stops showing up in diffs. That covers every
# value that is PI after rounding to 4 decimals (3.1416, 3.1415) but not real angles like 3.1414.
const AngleTolerance = 1e-4

proc normalized(label: string, f: GffField): bool =
  ## Rewrites `f` in place if it holds float sign noise; returns whether it did.
  case f.fieldKind
  of GffFieldKind.Float:
    let v = f.getValue(GffFloat)
    let a =
      if label in AngleLabels and abs(abs(v) - PI) <= AngleTolerance: GffFloat(PI)
      elif v == 0.0: 0.0'f32
      else: v
    result = cast[uint32](a) != cast[uint32](v)
    if result: f.assignValue(a)
  of GffFieldKind.Double:
    let v = f.getValue(GffDouble)
    result = v == 0.0 and copySign(1.0, v) < 0
    if result: f.assignValue(0.0'f64)
  else: discard

proc normalize(s: GffStruct): int =
  ## Returns the number of fields changed.
  for label, f in s.fields:
    result += int(normalized(label, f))
    case f.fieldKind
    of GffFieldKind.Struct: result += normalize(f.getValue(GffStruct))
    of GffFieldKind.List:
      for item in f.getValue(GffList): result += normalize(item)
    else: discard

# Same fields as nasher strips (nasher convert.nim, `ifo` Mod_ID and `are` Version):
# Mod_ID is unused, and Version is bumped on every area save.
# https://github.com/squattingmonk/nasher/blob/master/src/nasher/convert.nim
proc stripVolatile*(root: GffRoot, ext: string) =
  if ext == "ifo": root.del("Mod_ID")
  elif ext == "are": root.del("Version")

proc normalize*(root: GffRoot, ext: string): int =
  ## Strips volatile fields and float sign noise. Idempotent. Returns the
  ## number of float fields changed.
  root.stripVolatile(ext)
  normalize(GffStruct(root))
