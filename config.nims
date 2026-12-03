import std/[os, strutils]

# Path dependency on the local neverwinter.nim checkout (branch `gff-yaml`, adds gffyaml).
# Override with NWN_NIM_DIR. Its dependencies come from its nimble.paths.
let nwnNim = getEnv("NWN_NIM_DIR", thisDir() / ".." / "neverwinter.nim")
switch("path", nwnNim)
for line in readFile(nwnNim / "nimble.paths").splitLines:
  if line.startsWith("--path:"):
    switch("path", line["--path:".len .. ^1].strip(chars = {'"'}))

switch("path", thisDir() / "src")
switch("mm", "orc")
switch("threads", "on")
switch("passC", "-Wno-array-bounds")
switch("warning", "HoleEnumConv:off")
switch("hint", "Processing:off")
switch("outdir", "bin")
switch("define", "nwnNimDir=" & nwnNim)
