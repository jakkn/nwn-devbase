import std/[os, tables]
import yaml, yaml/dom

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
