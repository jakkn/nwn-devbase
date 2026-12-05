import std/[math, options, strutils, tables]
import neverwinter/gff

# The toolset writes floats with more precision than it displays, and flips an angle between +PI and
# -PI (the same rotation). Normalizing on extract keeps those out of the diffs. What is normalized is
# configurable (see `Rule`), except -0.0, which is always written as 0.0.

type
  Rule* = object
    ## One normalization rule. For each float field and each setting, the last matching rule that
    ## sets it wins; `remove` lists accumulate.
    fields*: seq[string]        ## labels the rule applies to; empty: every field
    files*: seq[string]         ## resource types (`are`, `utc`, ...) the rule applies to; empty: all
    round*: Option[Option[int]] ## decimals; `some(none)` keeps full precision; `none`: not set
    wrap*: Option[bool]         ## angle wrap; `none`: not set
    remove*: seq[string]        ## top-level fields of the root struct to delete

const
  Pi4 = 3.1416'f32      ## what a wrapped angle is written as
  WrapFrom = 3.1415'f32 ## a rounded |angle| at or above this is wrapped
  MaxRound* = 9

  DefaultRules* = @[
    Rule(fields: @[], round: some(some(4))),
    Rule(fields: @["Bearing", "Orientation"], wrap: some(true)),
    # Same fields as nasher strips (nasher convert.nim): Mod_ID is unused, and Version is bumped on
    # every area save. https://github.com/squattingmonk/nasher/blob/master/src/nasher/convert.nim
    Rule(files: @["ifo"], remove: @["Mod_ID"]),
    Rule(files: @["are"], remove: @["Version"])]

type Settings = object
  digits: Option[int]
  wrap: bool

proc appliesTo(r: Rule, ext: string): bool = r.files.len == 0 or ext in r.files

proc settingsFor(rules: openArray[Rule], label: string): Settings =
  ## Rules are already filtered by resource type.
  for r in rules:
    if r.fields.len != 0 and label notin r.fields: continue
    if r.round.isSome: result.digits = r.round.get
    if r.wrap.isSome: result.wrap = r.wrap.get

proc normalizedFloat(v: float32, s: Settings): float32 =
  if v.classify in {fcNan, fcInf, fcNegInf}: return v
  result = if s.digits.isSome: parseFloat(formatFloat(v.float64, ffDecimal, s.digits.get)).float32 else: v
  if s.wrap and abs(result) >= WrapFrom: result = Pi4
  if result == 0.0: result = 0.0'f32 # drops the sign of -0.0

proc normalized(rules: openArray[Rule], label: string, f: GffField): bool =
  ## Rewrites `f` in place if normalizing changes it; returns whether it did.
  case f.fieldKind
  of GffFieldKind.Float:
    let v = f.getValue(GffFloat)
    let a = normalizedFloat(v, rules.settingsFor(label))
    result = cast[uint32](a) != cast[uint32](v)
    if result: f.assignValue(a)
  of GffFieldKind.Double:
    let v = f.getValue(GffDouble)
    result = v == 0.0 and copySign(1.0, v) < 0
    if result: f.assignValue(0.0'f64)
  else: discard

proc normalize(rules: openArray[Rule], s: GffStruct): int =
  ## Returns the number of fields changed.
  for label, f in s.fields:
    result += int(rules.normalized(label, f))
    case f.fieldKind
    of GffFieldKind.Struct: result += rules.normalize(f.getValue(GffStruct))
    of GffFieldKind.List:
      for item in f.getValue(GffList): result += rules.normalize(item)
    else: discard

proc forFile(rules: openArray[Rule], ext: string): seq[Rule] =
  for r in rules:
    if r.appliesTo(ext): result.add r

proc normalize*(root: GffRoot, ext: string, rules: openArray[Rule] = DefaultRules): int =
  ## Removes the fields the rules name, then normalizes floats. Idempotent. Returns the number of
  ## float fields changed.
  let applicable = rules.forFile(ext)
  for r in applicable:
    for label in r.remove: root.del(label)
  applicable.normalize(GffStruct(root))
