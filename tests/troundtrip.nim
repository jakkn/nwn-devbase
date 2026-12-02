import std/[os, unittest, algorithm, math, sequtils]
import neverwinter/gff
import neverwinter/resref
import devbase/[extract, pack, normalize, modfile, layout]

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
