import std/[os, options, strutils, tables]
import yaml, yaml/dom
import neverwinter/restype
import normalize

type UserError* = object of CatchableError
  fix*: string ## what to do about it, shown after the message

proc userError*(msg: string, fix = ""): ref UserError =
  (ref UserError)(msg: msg, fix: fix)

const ConfigFile = ".nwnproject" / "devbase.yml"

proc findRoot*(start = getCurrentDir()): string =
  ## Nearest directory at or above `start` that contains `.nwnproject/`.
  var dir = start
  while not dirExists(dir / ".nwnproject"):
    let parent = dir.parentDir
    if parent == dir or parent == "":
      raise userError("no .nwnproject directory found in " & start & " or any parent directory",
          "run devbase from inside the module repository")
    dir = parent
  dir

proc moduleName*(root: string): string =
  let path = root / ConfigFile
  const AddKey = "add a line `module: <name>` (the module file name without .mod) to "
  if not fileExists(path):
    raise userError("missing " & path, "create it with the line `module: <name>`")
  let doc = loadAs[YamlNode](readFile(path))
  if doc.kind == yMapping:
    for k, v in doc.fields:
      if k.kind == yScalar and k.content == "module" and v.kind == yScalar and v.content != "":
        return v.content
  raise userError("no `module` key in " & path, AddKey & path)

proc defaultModPath*(root: string): string =
  root / "server" / "modules" / moduleName(root) & ".mod"

proc defaultNcsDir*(root: string): string = root / ".nwnproject" / "cache" / "gff"

# The `normalize` and `normalize-defaults` keys. Every mistake is an error naming the file and the
# rule: a typo must not silently fall back to the defaults.

const
  RuleKeys = "fields, files, round, wrap, remove"
  TopKeys = ["module", "normalize", "normalize-defaults"]
  RulesFix = "see the Normalization section of the devbase README"

proc badConfig(where, problem: string): ref UserError = userError(where & ": " & problem, RulesFix)

proc isPlain(n: YamlNode): bool = n.kind == yScalar and n.tag == yTagQuestionMark

proc isNull(n: YamlNode): bool = n.isPlain and n.content in ["", "~", "null", "Null", "NULL"]

proc parseRound(n: YamlNode, where: string): Option[int] =
  ## `none` for `round: null` (full precision).
  if n.isNull: return none int
  let digits = try: some(parseInt(n.content)) except ValueError: none int
  if not n.isPlain or digits.isNone:
    raise badConfig(where, "`round` must be a whole number from 0 to " & $MaxRound & " or null")
  if digits.get notin 0 .. MaxRound:
    raise badConfig(where, "`round` is " & n.content & ", must be from 0 to " & $MaxRound)
  digits

proc parseBool(n: YamlNode, key, where: string): bool =
  if not n.isPlain or n.content.toLowerAscii notin ["true", "false"]:
    raise badConfig(where, "`" & key & "` must be true or false")
  n.content.toLowerAscii == "true"

proc parseList(n: YamlNode, key, where: string): seq[string] =
  if n.kind != ySequence or n.len == 0:
    raise badConfig(where, "`" & key & "` must be a non-empty list of names")
  for item in n.elems:
    if item.kind != yScalar or item.content == "":
      raise badConfig(where, "`" & key & "` must be a non-empty list of names")
    result.add item.content

proc parseFields(n: YamlNode, where: string): seq[string] =
  ## `"*"` (every field) is the empty list.
  if n.kind == yScalar and n.content == "*": return @[]
  if n.kind == yScalar:
    raise badConfig(where, "`fields` must be \"*\" or a list of field labels, got `" & n.content & "`")
  n.parseList("fields", where)

proc parseFiles(n: YamlNode, where: string): seq[string] =
  result = n.parseList("files", where)
  for ext in result:
    if lookupResType(ext).isNone:
      raise badConfig(where, "`files` has an unknown resource type `" & ext & "` (use extensions like are, git, utc)")

proc parseRule(n: YamlNode, where: string): Rule =
  if n.kind != yMapping: raise badConfig(where, "a rule must be a mapping with " & RuleKeys)
  for k, v in n.fields:
    let key = if k.kind == yScalar: k.content else: ""
    case key
    of "fields": result.fields = v.parseFields(where)
    of "files": result.files = v.parseFiles(where)
    of "round": result.round = some(v.parseRound(where))
    of "wrap": result.wrap = some(v.parseBool("wrap", where))
    of "remove": result.remove = v.parseList("remove", where)
    else: raise badConfig(where, "unknown key `" & key & "`, expected one of " & RuleKeys)
  if result.round.isNone and result.wrap.isNone and result.remove.len == 0:
    raise badConfig(where, "the rule does nothing, add one of round, wrap or remove")
  if result.fields.len > 0 and result.round.isNone and result.wrap.isNone:
    raise badConfig(where, "`fields` only applies to round and wrap, not to remove (remove lists its own labels)")

proc parseRules(doc: YamlNode, path: string): seq[Rule] =
  ## The default rules unless `normalize-defaults: false`, then the rules under `normalize`.
  if doc.kind != yMapping: raise badConfig(path, "must be a mapping with a `module` key")
  var useDefaults = true
  var user: seq[Rule]
  for k, v in doc.fields:
    let key = if k.kind == yScalar: k.content else: ""
    if key notin TopKeys:
      raise badConfig(path, "unknown key `" & key & "`, expected one of " & TopKeys.join(", "))
    if key == "normalize-defaults": useDefaults = v.parseBool(key, path)
    elif key == "normalize":
      if v.kind != ySequence: raise badConfig(path, "`normalize` must be a list of rules")
      for i, r in v.elems: user.add r.parseRule(path & ": normalize rule " & $(i + 1))
  (if useDefaults: DefaultRules else: @[]) & user

proc normalizeRules*(root: string): seq[Rule] =
  ## Reads the normalization rules of `root`'s devbase.yml; raises UserError if they are invalid.
  let path = root / ConfigFile
  if not fileExists(path):
    raise userError("missing " & path, "create it with the line `module: <name>`")
  parseRules(loadAs[YamlNode](readFile(path)), path)
