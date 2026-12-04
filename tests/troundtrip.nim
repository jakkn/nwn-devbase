import std/[os, unittest, algorithm, math, sequtils, strutils, streams, options, tables]
import neverwinter/[gff, gffyaml, resref, restype]
import devbase/[extract, pack, normalize, modfile, layout, project]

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

suite "normalize":
  test "float sign noise":
    let root = newGffRoot()
    root["Bearing", GffFloat] = -3.1415
    root["Orientation", GffFloat] = 3.1416
    root["Facing", GffFloat] = 3.1416 # not an angle label
    root["X", GffFloat] = -3.1416
    root["Y", GffFloat] = -0.0
    root["D", GffDouble] = -0.0
    root["Near", GffFloat] = 3.1
    let inner = newGffStruct(0)
    inner["Bearing", GffFloat] = -3.1416
    root["L", GffList] = @[inner]
    check root.normalize("utc") == 5
    check root["Bearing", GffFloat] == GffFloat(PI)
    check root["Orientation", GffFloat] == GffFloat(PI)
    check root["Facing", GffFloat] == 3.1416'f32
    check root["X", GffFloat] == -3.1416'f32
    check cast[uint32](root["Y", GffFloat]) == 0'u32
    check cast[uint64](root["D", GffDouble]) == 0'u64
    check root["Near", GffFloat] == 3.1'f32
    check inner["Bearing", GffFloat] == GffFloat(PI)
    check root.normalize("utc") == 0

  test "angles snap only to +-PI":
    let root = newGffRoot()
    for v in [4.0'f32, -7.5, Inf, -Inf, 0.5, 3.1]: root["Bearing", GffFloat] = v; check root.normalize("utc") == 0
    root["Bearing", GffFloat] = NaN
    check root.normalize("utc") == 0
    root["Bearing", GffFloat] = -3.1415927
    check root.normalize("utc") == 1

  test "angle snapping boundary":
    let pi = newGffRoot()
    pi["Bearing", GffFloat] = GffFloat(PI) # already canonical
    check pi.normalize("utc") == 0
    for v in [3.1415'f32, -3.1415, -3.14159265, 3.1416, -3.1416]:
      let root = newGffRoot()
      root["Bearing", GffFloat] = v
      check root.normalize("utc") == 1
      check root["Bearing", GffFloat] == GffFloat(PI)
    for v in [3.1414'f32, -3.1414, 3.1413, -3.1413]:
      let root = newGffRoot()
      root["Bearing", GffFloat] = v
      check root.normalize("utc") == 0
      check root["Bearing", GffFloat] == v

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
