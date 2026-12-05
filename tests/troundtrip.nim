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
    for (v, want) in [(-3.1415927'f32, 3.1416'f32), (-3.1416'f32, 3.1416'f32), (3.1414'f32, 3.1414'f32)]:
      let root = newGffRoot()
      root["Bearing", GffFloat] = v
      discard root.normalize("utc")
      check root["Bearing", GffFloat] == want
      check root.normalize("utc") == 0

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
