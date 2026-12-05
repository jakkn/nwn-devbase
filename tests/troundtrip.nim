import std/[os, unittest, algorithm, math, sequtils, strutils, streams, options, tables]
import neverwinter/[gff, gffyaml, resref, restype]
import devbase/[extract, pack, normalize, normalizesrc, modfile, layout, project]

const Fixtures = currentSourcePath.parentDir / "fixtures" / "src"

proc tree(root: string): seq[(string, string)] =
  for f in walkDirRec(root, relative = true): result.add (f, readFile(root / f))
  result.sort

suite "pack and extract":
  let work = getTempDir() / "devbase-test"
  removeDir work
  createDir work
  let ncsDir = work / "ncs"
  createDir ncsDir
  writeFile(ncsDir / "test_hello.ncs", "NCS V1.0B")

  test "pack --check accepts canonical sources":
    check pack(Fixtures, work / "a.mod", ncsDir, check = true).ok

  test "extract(pack(src)) == src":
    discard pack(Fixtures, work / "a.mod", ncsDir, check = false)
    check extract(work / "a.mod", work / "src").errors.len == 0
    check tree(work / "src") == tree(Fixtures)

  test "packing twice is byte-identical":
    discard pack(Fixtures, work / "b.mod", ncsDir, check = false)
    discard pack(Fixtures, work / "c.mod", ncsDir, check = false)
    check readFile(work / "b.mod") == readFile(work / "c.mod")

  test "pack rejects sources that differ only in case":
    let dup = work / "dupsrc"
    copyDir(Fixtures, dup)
    copyFile(dup / "utw" / "waypoint002.utw.yml", dup / "utw" / "ZZDup.utw.yml")
    copyFile(dup / "utw" / "waypoint002.utw.yml", dup / "utw" / "zzdup.utw.yml")
    let r = pack(dup, work / "dup.mod", ncsDir, check = false)
    check r.errors.len == 1
    check "case-insensitive" in r.errors[0]
    check not fileExists(work / "dup.mod")

  test "extract deletes only orphaned sources":
    writeFile(work / "src" / "utw" / "gone.utw.yml", "x")
    writeFile(work / "src" / "CLAUDE.md", "keep")
    discard extract(work / "a.mod", work / "src")
    check not fileExists(work / "src" / "utw" / "gone.utw.yml")
    check fileExists(work / "src" / "CLAUDE.md")

suite "source layout":
  let work = getTempDir() / "devbase-test-layout"
  removeDir work
  createDir work
  let ncsDir = work / "ncs"
  createDir ncsDir
  writeFile(ncsDir / "test_hello.ncs", "NCS V1.0B")

  proc fresh(name: string): string =
    result = work / name
    removeDir result
    copyDir(Fixtures, result)

  proc packErrors(src: string): seq[string] =
    let r = pack(src, work / "x.mod", ncsDir, check = false)
    check not fileExists(work / "x.mod")
    r.errors

  test "invalid source-shaped files are errors naming the path and reason":
    let cases = [
      ("foo.utc.yml", "not in a src/<type>/ folder"),
      ("zzz" / "foo.zzz.yml", "unknown resource type folder"),
      ("dlg" / "old" / "x.dlg.yml", "nested directories"),
      ("utc" / "x.utc.yaml", "wrong extension"),
      ("utc" / "x.uti.yml", "does not match its folder"),
      ("utc" / "abcdefghijklmnopq.utc.yml", "longer than 16"),
      ("nss" / "d.nss.yml", "wrong extension"),
      ("utw" / "a.utw.yaml", "wrong extension")]
    for (rel, reason) in cases:
      let src = fresh("bad")
      createDir (src / rel).parentDir
      writeFile(src / rel, "x")
      let errs = packErrors(src)
      check errs.len == 1
      check errs[0].startsWith(src / rel)
      check reason in errs[0]

  test "files that are not source-shaped are ignored by pack and left alone by extract":
    let src = fresh("ignored")
    let ignored = ["CLAUDE.md", "nss" / "CLAUDE.md", "utc" / "CLAUDE.md",
                   "dlg" / "notes" / "README.md", "docs" / "guide.md", "utc" / "notes.txt",
                   ".claude" / "x.json", "dlg" / ".claude" / "settings.local.json",
                   "nss" / ".gitkeep", "utc" / ".foo.utc.yml.swp", ".DS_Store",
                   "zzz" / "readme.md", "utw" / "other.txt.tmp"]
    for rel in ignored:
      createDir (src / rel).parentDir
      writeFile(src / rel, "keep " & rel)
    when defined(posix):
      createDir src / "uti"
      createSymlink("../CLAUDE.md", src / "uti" / "CLAUDE.md")
    let mod1 = work / "h.mod"
    check pack(src, mod1, ncsDir, check = false).ok
    check scanSrc(src).problems.len == 0
    discard extract(mod1, src)
    for rel in ignored: check readFile(src / rel) == "keep " & rel
    when defined(posix):
      check symlinkExists(src / "uti" / "CLAUDE.md")
      check readFile(src / "uti" / "CLAUDE.md") == "keep CLAUDE.md"
    check scanSrc(src).problems.len == 0

  test "empty nested directories are fine, next to a nested source that is an error":
    let src = fresh("nested")
    createDir src / "dlg" / ".claude"
    createDir src / "dlg" / "sub"
    createDir src / "zzz"
    writeFile(src / "dlg" / "sub" / "x.dlg.yml", "x")
    let errs = packErrors(src)
    check errs.len == 1
    check "nested directories" in errs[0] and "x.dlg.yml" in errs[0]

  test "symlinks are not followed, and an error when source-shaped or named like a type folder":
    let src = fresh("links")
    createSymlink(src / "utw" / "waypoint002.utw.yml", src / "utw" / "link.utw.yml")
    createDir work / "elsewhere"
    writeFile(work / "elsewhere" / "z.utc.yml", "x")
    createSymlink(work / "elsewhere", src / "utc")
    createSymlink(work / "elsewhere", src / "docs")
    let errs = packErrors(src)
    check errs.len == 2
    check errs.allIt("symlinks are not supported" in it)
    check errs.anyIt((src / "utc") in it) and errs.anyIt("link.utw.yml" in it)

  test "a symlinked source in a type folder is an error":
    let src = fresh("link-src")
    createDir src / "utc"
    createSymlink(src / "utw" / "waypoint002.utw.yml", src / "utc" / "x.utc.yml")
    let errs = packErrors(src)
    check errs.len == 1
    check errs[0].startsWith(src / "utc" / "x.utc.yml") and "symlinks are not supported" in errs[0]

  test "leftover tmp files are ignored by pack and removed by extract":
    let src = fresh("tmp")
    let stale = src / "utw" / "waypoint002.utw.yml.12345.tmp"
    writeFile(stale, "partial")
    writeFile(src / "nss" / "test_hello.nss.999.tmp", "partial")
    writeFile(src / "utw" / "other.txt.tmp", "kept: not devbase naming")
    check pack(src, work / "tmp.mod", ncsDir, check = false).ok
    check extract(work / "tmp.mod", src, dryRun = true).deleted.len == 0
    check fileExists(stale)
    check extract(work / "tmp.mod", src).errors.len == 0
    check not fileExists(stale) and not fileExists(src / "nss" / "test_hello.nss.999.tmp")
    check fileExists(src / "utw" / "other.txt.tmp")

  test "extract leaves unrecognised entries alone":
    let src = fresh("keep")
    writeFile(src / "utw" / "a.utw.yaml", "x")
    let r = extract(work / "tmp.mod", src)
    check r.unrecognised.len == 1
    check fileExists(src / "utw" / "a.utw.yaml")

  test "extract reports a write failure as stopped part-way":
    let src = fresh("fail")
    removeDir src / "utw"
    writeFile(src / "utw", "a file where the folder should be")
    expect ExtractStopped: discard extract(work / "tmp.mod", src)

  test "missing compiled scripts are an error unless --no-ncs semantics are requested":
    let src = fresh("noncs")
    expect UserError: discard pack(src, work / "n.mod", work / "nosuchdir", check = false)
    expect UserError: discard pack(src, work / "n.mod", work / "src-empty", check = false)
    check not fileExists(work / "n.mod")
    check pack(src, work / "n.mod", work / "nosuchdir", check = false, noNcs = true).ok
    check readMod(work / "n.mod").allIt(it.rr.ext != "ncs")

  test "pack --check recognises CRLF-only differences":
    let src = fresh("crlf")
    let f = src / "utw" / "waypoint002.utw.yml"
    writeFile(f, readFile(f).replace("\n", "\r\n"))
    let r = pack(src, work / "crlf.mod", ncsDir, check = true)
    check r.notCanonical == @[f]
    check r.crlf == @[f]
    writeFile(f, readFile(f).replace("\r\n", "\n") & "# comment\n")
    check pack(src, work / "crlf.mod", ncsDir, check = true).crlf.len == 0

suite "normalize":
  test "floats round to 4 decimals, angles fold -PI to +PI":
    let root = newGffRoot()
    root["Bearing", GffFloat] = -3.1415927
    root["Orientation", GffFloat] = 0.95693266
    root["Facing", GffFloat] = -3.14159 # not an angle label: no sign fold
    root["Y", GffFloat] = -0.0
    root["Tiny", GffFloat] = -0.00001
    root["D", GffDouble] = -0.0
    root["Keep", GffFloat] = 3.1
    let inner = newGffStruct(0)
    inner["Bearing", GffFloat] = -3.1416
    root["L", GffList] = @[inner]
    check root.normalize("utc") == 7
    check root["Bearing", GffFloat] == 3.1416'f32
    check root["Orientation", GffFloat] == 0.9569'f32
    check root["Facing", GffFloat] == -3.1416'f32
    check cast[uint32](root["Y", GffFloat]) == 0'u32
    check cast[uint32](root["Tiny", GffFloat]) == 0'u32
    check cast[uint64](root["D", GffDouble]) == 0'u64
    check root["Keep", GffFloat] == 3.1'f32
    check inner["Bearing", GffFloat] == 3.1416'f32
    check root.normalize("utc") == 0

  test "angle cases":
    for (v, want) in [(-3.1415927'f32, 3.1416'f32), (-3.1416'f32, 3.1416'f32), (-3.1415'f32, 3.1416'f32),
                      (3.1415'f32, 3.1416'f32), (3.1414'f32, 3.1414'f32), (-3.1414'f32, -3.1414'f32)]:
      let root = newGffRoot()
      root["Bearing", GffFloat] = v
      discard root.normalize("utc")
      check root["Bearing", GffFloat] == want
      check root.normalize("utc") == 0

  test "doubles are untouched except -0.0":
    let root = newGffRoot()
    root["A", GffDouble] = 0.95693266
    root["Bearing", GffDouble] = -3.1415
    root["Z", GffDouble] = -0.0
    check root.normalize("utc") == 1 # only the -0.0
    check root["A", GffDouble] == 0.95693266
    check root["Bearing", GffDouble] == -3.1415
    check cast[uint64](root["Z", GffDouble]) == 0'u64

  test "NaN and infinity are untouched":
    let root = newGffRoot()
    root["A", GffFloat] = NaN
    root["B", GffFloat] = Inf
    root["Bearing", GffFloat] = -Inf
    check root.normalize("utc") == 0
    check root["A", GffFloat].isNaN
    check root["B", GffFloat] == Inf
    check root["Bearing", GffFloat] == -Inf

  test "Mod_ID and area Version are stripped":
    let ifo = newGffRoot("IFO ")
    ifo["Mod_ID", GffDword] = 5
    ifo["Keep", GffDword] = 1
    let are = newGffRoot("ARE ")
    are["Version", GffDword] = 9
    are["Keep", GffDword] = 1
    check ifo.normalize("ifo") == 0
    check not ifo.hasField("Mod_ID", GffDword) and ifo.hasField("Keep", GffDword)
    check are.normalize("are") == 0
    check not are.hasField("Version", GffDword) and are.hasField("Keep", GffDword)

suite "compiled scripts":
  test "pack adds every .ncs, extract ignores them":
    let work = getTempDir() / "devbase-test-ncs"
    removeDir work
    createDir work
    let nss = toSeq(walkFiles(Fixtures / "nss" / "*.nss"))[0].splitFile.name
    writeFile(work / (nss & ".ncs"), "NCS V1.0B")
    writeFile(work / "stale.ncs", "NCS V1.0B")
    check pack(Fixtures, work / "a.mod", work, check = false).ok
    discard extract(work / "a.mod", work / "src")
    check not fileExists(work / "src" / "ncs" / (nss & ".ncs"))
    let names = readMod(work / "a.mod").mapIt(it.rr.resRef & "." & it.rr.ext)
    check (nss & ".ncs") in names
    check "stale.ncs" in names

proc gffBytes(root: GffRoot): string =
  let io = newStringStream()
  io.write(root)
  io.data

proc entry(name, ext: string, data: string): Entry = (newResRef(name, getResType(ext)), data)

suite "failure modes":
  let work = getTempDir() / "devbase-test-fail"
  removeDir work
  createDir work

  test "pack without sources is an error and leaves the module alone":
    let target = work / "m.mod"
    writeFile(target, "old")
    expect UserError: discard pack(work / "nosuchdir", target, work, check = false)
    createDir work / "empty"
    expect UserError: discard pack(work / "empty", target, work, check = false)
    check readFile(target) == "old"

  test "extract of a module without GFF resources is an error and changes nothing":
    writeMod(work / "empty.mod", @[entry("s", "ncs", "NCS V1.0B")])
    createDir work / "src1"
    writeFile(work / "src1" / "keep.txt", "k")
    expect UserError: discard extract(work / "empty.mod", work / "src1")
    check toSeq(walkDirRec(work / "src1", relative = true)) == @["keep.txt"]

  test "a corrupt GFF is reported and nothing is written":
    let good = newGffRoot("UTW ")
    good["X", GffDword] = 1
    # header says there are 16M structs, but the file ends after the header
    let bad = "UTW V3.2" & "\x38\0\0\0" & "\xFF\xFF\xFF\0" & repeat('\0', 44)
    writeMod(work / "bad.mod", @[entry("ok1", "utw", gffBytes(good))] & @[entry("broken", "utw", bad)])
    let r = extract(work / "bad.mod", work / "src2")
    check r.errors.len == 1 and "broken" in r.errors[0]
    check not dirExists(work / "src2")

  test "extract strips Mod_ID and area Version":
    let ifo = newGffRoot("IFO ")
    ifo["Mod_ID", GffDword] = 5
    let are = newGffRoot("ARE ")
    are["Version", GffDword] = 9
    writeMod(work / "vol.mod", @[entry("module", "ifo", gffBytes(ifo)), entry("a1", "are", gffBytes(are))])
    check extract(work / "vol.mod", work / "src3").errors.len == 0
    check "Mod_ID" notin readFile(work / "src3" / "ifo" / "module.ifo.yml")
    check "Version" notin readFile(work / "src3" / "are" / "a1.are.yml")

  test "pack --check rejects -0.0 and a -PI angle that extract would rewrite":
    for (name, label, v) in [("negzero", "Y", -0.0'f32), ("negpi", "Bearing", -PI.float32)]:
      let src = work / ("src-" & name)
      createDir src / "utc"
      let root = newGffRoot("UTC ")
      root[label, GffFloat] = v
      writeFile(src / "utc" / (name & ".utc.yml"), root.toYaml)
      let r = pack(src, work / (name & ".mod"), work, check = true)
      check r.notCanonical.len == 1

suite "threads":
  test "jobs=4 and jobs=1 give identical modules":
    let work = getTempDir() / "devbase-test-threads"
    removeDir work
    createDir work / "src" / "utw"
    let one = readFile(Fixtures / "utw" / "waypoint002.utw.yml")
    for i in 0 ..< 200: writeFile(work / "src" / "utw" / ("w" & $i & ".utw.yml"), one)
    check pack(work / "src", work / "a.mod", work, check = false, jobs = 4).ok
    check pack(work / "src", work / "b.mod", work, check = false, jobs = 1).ok
    check readFile(work / "a.mod") == readFile(work / "b.mod")
    check readMod(work / "a.mod").len == 200

proc floatRoot(fields: openArray[(string, float32)], ext = "UTC "): GffRoot =
  result = newGffRoot(ext)
  for (label, v) in fields: result[label, GffFloat] = v

proc rulesFrom(name, yml: string): seq[Rule] =
  ## The rules of a devbase.yml with the given text.
  let root = getTempDir() / ("devbase-rules-" & name)
  removeDir root
  createDir root / ".nwnproject"
  writeFile(root / ".nwnproject" / "devbase.yml", yml)
  normalizeRules(root)

suite "normalize rules":
  test "no config keys gives the defaults":
    check rulesFrom("plain", "module: m\n") == DefaultRules
    check rulesFrom("empty-list", "module: m\nnormalize: []\n") == DefaultRules

  test "the documented default yaml is the built-in default":
    let yml = """
module: m
normalize:
  - fields: "*"
    round: 4
  - fields: [Bearing, Orientation]
    wrap: true
  - files: [ifo]
    remove: [Mod_ID]
  - files: [are]
    remove: [Version]
"""
    check rulesFrom("doc", yml.replace("normalize:", "normalize-defaults: false\nnormalize:")) == DefaultRules

  test "defaults: rounding, wrap, -0.0 and idempotence":
    let root = floatRoot({"A": 0.95693266'f32, "Y": -0.0'f32, "Facing": -3.14159'f32, "Bearing": 3.1415'f32,
                          "Orientation": -3.1415'f32, "Keep": 3.1414'f32, "Neg": -3.1414'f32})
    check root.normalize("utc", DefaultRules) == 5
    check root["A", GffFloat] == 0.9569'f32
    check cast[uint32](root["Y", GffFloat]) == 0'u32
    check root["Facing", GffFloat] == -3.1416'f32 # not an angle label: no wrap
    check root["Bearing", GffFloat] == 3.1416'f32
    check root["Orientation", GffFloat] == 3.1416'f32
    check root["Keep", GffFloat] == 3.1414'f32
    check root["Neg", GffFloat] == -3.1414'f32
    check root.normalize("utc", DefaultRules) == 0

  test "per-field round overrides the default":
    let rules = rulesFrom("field", "module: m\nnormalize:\n  - fields: [ZPosition]\n    round: 2\n")
    let root = floatRoot({"ZPosition": 1.23456'f32, "XPosition": 1.23456'f32})
    discard root.normalize("utc", rules)
    check root["ZPosition", GffFloat] == 1.23'f32
    check root["XPosition", GffFloat] == 1.2346'f32

  test "round null keeps full precision, but -0.0 and wrap still apply":
    let rules = rulesFrom("null", "module: m\nnormalize:\n  - fields: \"*\"\n    round: null\n")
    let root = floatRoot({"A": 0.95693266'f32, "Y": -0.0'f32, "Bearing": -3.14152'f32, "Orientation": 3.1414'f32})
    discard root.normalize("utc", rules)
    check root["A", GffFloat] == 0.95693266'f32
    check cast[uint32](root["Y", GffFloat]) == 0'u32
    check root["Bearing", GffFloat] == 3.1416'f32
    check root["Orientation", GffFloat] == 3.1414'f32

  test "round 0 and 9 are accepted":
    let rules = rulesFrom("digits", "module: m\nnormalize:\n  - fields: [A]\n    round: 0\n  - fields: [B]\n    round: 9\n")
    let root = floatRoot({"A": 2.6'f32, "B": 0.123456789'f32})
    discard root.normalize("utc", rules)
    check root["A", GffFloat] == 3.0'f32
    check root["B", GffFloat] == 0.123456789'f32

  test "wrap: false turns the wrap off for a label":
    let rules = rulesFrom("nowrap", "module: m\nnormalize:\n  - fields: [Bearing]\n    wrap: false\n")
    let root = floatRoot({"Bearing": -3.1416'f32, "Orientation": -3.1416'f32})
    discard root.normalize("utc", rules)
    check root["Bearing", GffFloat] == -3.1416'f32
    check root["Orientation", GffFloat] == 3.1416'f32

  test "wrap is applied after rounding":
    let rules = rulesFrom("wrapround", "module: m\nnormalize:\n  - fields: [Bearing]\n    round: 2\n")
    let root = floatRoot({"Bearing": -3.1415'f32, "Orientation": -3.1415'f32})
    discard root.normalize("utc", rules)
    check root["Bearing", GffFloat] == -3.14'f32 # rounds to 3.14, below the wrap threshold
    check root["Orientation", GffFloat] == 3.1416'f32

  test "remove accumulates and files scopes it":
    let rules = rulesFrom("remove", "module: m\nnormalize:\n  - files: [utc]\n    remove: [Comment, Tag]\n  - remove: [Everywhere]\n")
    let utc = newGffRoot("UTC ")
    for l in ["Comment", "Tag", "Everywhere", "Keep"]: utc[l, GffDword] = 1
    let utw = newGffRoot("UTW ")
    for l in ["Comment", "Everywhere"]: utw[l, GffDword] = 1
    let ifo = newGffRoot("IFO ")
    for l in ["Mod_ID", "Comment"]: ifo[l, GffDword] = 1
    discard utc.normalize("utc", rules)
    discard utw.normalize("utw", rules)
    discard ifo.normalize("ifo", rules)
    check toSeq(utc.fields.keys) == @["Keep"]
    check toSeq(utw.fields.keys) == @["Comment"]
    check toSeq(ifo.fields.keys) == @["Comment"] # the default Mod_ID rule is still there

  test "remove only touches top-level fields":
    let rules = rulesFrom("toplevel", "module: m\nnormalize:\n  - remove: [Nested]\n")
    let root = newGffRoot("UTC ")
    let inner = newGffStruct(0)
    inner["Nested", GffDword] = 1
    root["Nested", GffDword] = 1
    root["S", GffStruct] = inner
    discard root.normalize("utc", rules)
    check not root.hasField("Nested", GffDword)
    check inner.hasField("Nested", GffDword)

  test "files scopes round":
    let rules = rulesFrom("scope", "module: m\nnormalize:\n  - files: [git]\n    round: 2\n")
    for (ext, want) in [("git", 1.23'f32), ("utc", 1.2346'f32)]:
      let root = floatRoot({"A": 1.23456'f32})
      discard root.normalize(ext, rules)
      check root["A", GffFloat] == want

  test "normalize-defaults: false drops the built-in rules":
    let rules = rulesFrom("nodef", "module: m\nnormalize-defaults: false\nnormalize:\n  - fields: [A]\n    round: 1\n")
    check rules.len == 1
    let root = floatRoot({"A": 1.2345'f32, "B": 1.2345'f32, "Bearing": -3.1416'f32})
    root["Mod_ID", GffDword] = 1
    discard root.normalize("ifo", rules)
    check root["A", GffFloat] == 1.2'f32
    check root["B", GffFloat] == 1.2345'f32
    check root["Bearing", GffFloat] == -3.1416'f32
    check root.hasField("Mod_ID", GffDword)
    check rulesFrom("nodef2", "module: m\nnormalize-defaults: false\n").len == 0

  test "invalid config is an error naming devbase.yml and the problem":
    let bad = [
      ("unknown", "normalize:\n  - round: 2\n    rond: 3\n", "unknown key `rond`"),
      ("topkey", "normalise: []\n", "unknown key `normalise`"),
      ("range", "normalize:\n  - round: 12\n", "from 0 to 9"),
      ("negative", "normalize:\n  - round: -1\n", "from 0 to 9"),
      ("quoted", "normalize:\n  - round: \"4\"\n", "`round` must be"),
      ("float", "normalize:\n  - round: 2.5\n", "`round` must be"),
      ("noop", "normalize:\n  - fields: \"*\"\n", "does nothing"),
      ("fieldsonly", "normalize:\n  - fields: [A]\n    remove: [B]\n", "`fields` only applies"),
      ("fields5", "normalize:\n  - fields: 5\n    round: 2\n", "`fields` must be"),
      ("fieldsword", "normalize:\n  - fields: Bearing\n    round: 2\n", "`fields` must be"),
      ("emptyfields", "normalize:\n  - fields: []\n    round: 2\n", "non-empty list"),
      ("wrapstr", "normalize:\n  - wrap: yes please\n", "`wrap` must be true or false"),
      ("filetype", "normalize:\n  - files: [nope]\n    round: 2\n", "unknown resource type `nope`"),
      ("notlist", "normalize:\n  round: 2\n", "`normalize` must be a list"),
      ("notrule", "normalize:\n  - 5\n", "must be a mapping"),
      ("defaults", "normalize-defaults: maybe\n", "must be true or false")]
    for (name, yml, problem) in bad:
      try:
        discard rulesFrom("bad-" & name, "module: m\n" & yml)
        checkpoint name
        fail()
      except UserError as e:
        checkpoint name & ": " & e.msg
        check "devbase.yml" in e.msg and problem in e.msg

  test "the error names the rule":
    try:
      discard rulesFrom("which", "module: m\nnormalize:\n  - round: 2\n  - round: 12\n")
      fail()
    except UserError as e: check "normalize rule 2" in e.msg

  test "pack --check and normalizeSources use the rules":
    let work = getTempDir() / "devbase-test-rules"
    removeDir work
    createDir work / "src" / "utc"
    let ncs = work / "ncs"
    createDir ncs
    writeFile(work / "src" / "utc" / "a.utc.yml", floatRoot({"A": 1.2346'f32}).toYaml)
    let two = rulesFrom("check", "module: m\nnormalize:\n  - fields: [A]\n    round: 2\n")
    check pack(work / "src", work / "a.mod", ncs, check = true, noNcs = true).ok
    check not pack(work / "src", work / "a.mod", ncs, check = true, noNcs = true, rules = two).ok
    let dry = normalizeSources(work / "src", two, dryRun = true)
    check dry.written.len == 1 and dry.normalized == 1
    check not pack(work / "src", work / "a.mod", ncs, check = true, noNcs = true, rules = two).ok
    let r = normalizeSources(work / "src", two)
    check r.written.len == 1 and r.files.len == 1 and r.errors.len == 0
    check pack(work / "src", work / "a.mod", ncs, check = true, noNcs = true, rules = two).ok
    check normalizeSources(work / "src", two).written.len == 0
