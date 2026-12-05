import std/[math, strutils, tables]
import neverwinter/gff

# Floats are rounded to 4 decimals, as the old Ruby devbase did. The toolset also flips angles
# between +PI and -PI (the same rotation), so these labels write -3.1416 as 3.1416.
const AngleLabels = ["Bearing", "Orientation"]

proc normalized(label: string, f: GffField): bool =
  ## Rewrites `f` in place if it holds an unrounded float or a -0.0; returns whether it did.
  case f.fieldKind
  of GffFieldKind.Float:
    let v = f.getValue(GffFloat)
    let a =
      if v.classify in {fcNan, fcInf, fcNegInf}: v
      else:
        let r = parseFloat(formatFloat(v.float64, ffDecimal, 4)).float32
        if label in AngleLabels and r == -3.1416'f32: 3.1416'f32
        elif r == 0.0: 0.0'f32
        else: r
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
