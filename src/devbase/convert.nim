import std/[streams, atomics, cpuinfo, os, strutils]
import neverwinter/[gff, gffyaml, util]
import normalize

type Converted* = object
  data*: string
  err*: string
  roundTripDiffers*: bool
  crlfOnly*: bool ## with roundTripDiffers: the source equals the canonical yaml except for CRLF line endings
  normalized*: int ## float fields rewritten by normalize
  unchanged*: bool ## gffsToYaml: the yaml equals the file at `current`, so `data` was dropped

type GffItem* = tuple[data, ext, current: string]
  ## A gff to convert, and the path of the yaml file it replaces (or "").

type YamlItem* = tuple[path, ext: string]

# The gff and yaml procs are not annotated gcsafe but touch no shared state.
proc gffToYaml(item: GffItem, rules: openArray[Rule]): Converted {.raises: [].} =
  try:
    {.cast(gcsafe).}:
      setNativeEncoding("utf-8") # gff strings are windows-1252 (the default) on disk
      let root = readGffRoot(newStringStream(item.data), lazyLoad = false)
      let n = root.normalize(item.ext, rules)
      result = Converted(data: root.toYaml, normalized: n)
      if item.current != "" and fileExists(item.current) and readFile(item.current) == result.data:
        result = Converted(normalized: n, unchanged: true)
  except Exception as e:
    result = Converted(err: e.msg)

proc yamlToGff(item: YamlItem, check: bool, rules: openArray[Rule]): Converted {.raises: [].} =
  try:
    {.cast(gcsafe).}:
      setNativeEncoding("utf-8")
      let text = readFile(item.path) # read here, not upfront, so only `jobs` texts are in memory
      let root = gffRootFromYaml(text, item.path)
      # extract would normalize the file, so a source that normalize changes is not canonical
      let normalized = check and root.normalize(item.ext, rules) > 0
      let canonical = if check: root.toYaml else: ""
      let differs = check and (normalized or canonical != text)
      let io = newStringStream()
      io.write(root)
      Converted(data: io.data, roundTripDiffers: differs,
                crlfOnly: differs and not normalized and text.replace("\r\n", "\n") == canonical)
  except Exception as e:
    Converted(err: e.msg)

proc yamlToYaml(item: YamlItem, rules: openArray[Rule]): Converted {.raises: [].} =
  ## The canonical yaml of a source after normalizing it; `unchanged` if the file already is that.
  try:
    {.cast(gcsafe).}:
      setNativeEncoding("utf-8")
      let text = readFile(item.path)
      let root = gffRootFromYaml(text, item.path)
      let n = root.normalize(item.ext, rules)
      let data = root.toYaml
      if data == text: Converted(normalized: n, unchanged: true)
      else: Converted(data: data, normalized: n)
  except Exception as e:
    Converted(err: e.msg)

type
  Job = object
    next: Atomic[int]
    count: int
    ctx: pointer
    run: proc(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].}

proc worker(job: ptr Job) {.thread.} =
  while true:
    let i = job.next.fetchAdd(1)
    if i >= job.count: break
    job.run(job.ctx, i)
    GC_runOrc() # the gff and yaml trees hold cycles; without this, memory grows by ~1 GB per module

const DefaultJobs* = 4 ## more threads barely speed up a module but each holds its own heap

proc parallel(count, jobs: int, ctx: pointer, run: proc(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].}) =
  ## Calls `run(ctx, i)` for every i in 0 ..< count on all cores. Workers receive only a
  ## pointer to data the caller keeps alive and write results into their own slot, so no
  ## heap object is ever handed from one thread to another (taskpools' argument and result
  ## passing raced under ORC and corrupted strings).
  var job = Job(count: count, ctx: ctx, run: run)
  var threads = newSeq[Thread[ptr Job]](max(1, min([jobs, countProcessors(), count])))
  var started = 0
  try:
    for t in threads.mitems:
      createThread(t, worker, addr job)
      inc started
  finally: # workers use `job` and the caller's data, so never leave without joining them
    for i in 0 ..< started: joinThread(threads[i])

type
  GffCtx = object
    items: ptr UncheckedArray[GffItem]
    results: ptr UncheckedArray[Converted]
    rules: ptr seq[Rule]
  YamlCtx = object
    items: ptr UncheckedArray[YamlItem]
    results: ptr UncheckedArray[Converted]
    check: bool
    rules: ptr seq[Rule]

proc gffAt(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].} =
  let c = cast[ptr GffCtx](ctx)
  c.results[i] = gffToYaml(c.items[i], c.rules[])
  c.items[i].data = "" # not needed any more; keeps the peak low

proc yamlAt(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].} =
  let c = cast[ptr YamlCtx](ctx)
  c.results[i] = yamlToGff(c.items[i], c.check, c.rules[])

proc normAt(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].} =
  let c = cast[ptr YamlCtx](ctx)
  c.results[i] = yamlToYaml(c.items[i], c.rules[])

proc gffsToYaml*(items: var seq[GffItem], rules: seq[Rule], jobs = DefaultJobs): seq[Converted] =
  ## Empties the `data` of `items` as they are converted.
  result = newSeq[Converted](items.len)
  if items.len == 0: return
  var c = GffCtx(items: cast[ptr UncheckedArray[GffItem]](addr items[0]),
                 results: cast[ptr UncheckedArray[Converted]](addr result[0]),
                 rules: unsafeAddr rules)
  parallel(items.len, jobs, addr c, gffAt)

proc yamlsToGff*(items: seq[YamlItem], check: bool, rules: seq[Rule], jobs = DefaultJobs): seq[Converted] =
  result = newSeq[Converted](items.len)
  if items.len == 0: return
  var c = YamlCtx(items: cast[ptr UncheckedArray[YamlItem]](unsafeAddr items[0]),
                  results: cast[ptr UncheckedArray[Converted]](addr result[0]), check: check,
                  rules: unsafeAddr rules)
  parallel(items.len, jobs, addr c, yamlAt)

proc yamlsToYaml*(items: seq[YamlItem], rules: seq[Rule], jobs = DefaultJobs): seq[Converted] =
  ## Normalizes each source and returns its canonical yaml (see `yamlToYaml`).
  result = newSeq[Converted](items.len)
  if items.len == 0: return
  var c = YamlCtx(items: cast[ptr UncheckedArray[YamlItem]](unsafeAddr items[0]),
                  results: cast[ptr UncheckedArray[Converted]](addr result[0]),
                  rules: unsafeAddr rules)
  parallel(items.len, jobs, addr c, normAt)
