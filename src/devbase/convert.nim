import std/[streams, atomics, cpuinfo]
import neverwinter/[gff, gffyaml, util]
import normalize

type Converted* = object
  data*: string
  err*: string
  roundTripDiffers*: bool
  normalized*: int ## float fields rewritten by normalize

# The gff and yaml procs are not annotated gcsafe but touch no shared state.
proc gffToYaml(data, ext: string): Converted {.raises: [].} =
  try:
    {.cast(gcsafe).}:
      setNativeEncoding("utf-8") # gff strings are windows-1252 (the default) on disk
      let root = readGffRoot(newStringStream(data), lazyLoad = false)
      let n = root.normalize(ext)
      Converted(data: root.toYaml, normalized: n)
  except Exception as e:
    Converted(err: e.msg)

proc yamlToGff(text: string, check: bool): Converted {.raises: [].} =
  try:
    {.cast(gcsafe).}:
      setNativeEncoding("utf-8")
      let root = gffRootFromYaml(text)
      let io = newStringStream()
      io.write(root)
      Converted(data: io.data, roundTripDiffers: check and root.toYaml != text)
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

proc parallel(count: int, ctx: pointer, run: proc(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].}) =
  ## Calls `run(ctx, i)` for every i in 0 ..< count on all cores. Workers receive only a
  ## pointer to data the caller keeps alive and write results into their own slot, so no
  ## heap object is ever handed from one thread to another (taskpools' argument and result
  ## passing raced under ORC and corrupted strings).
  var job = Job(count: count, ctx: ctx, run: run)
  var threads = newSeq[Thread[ptr Job]](max(1, min(countProcessors(), count)))
  for t in threads.mitems: createThread(t, worker, addr job)
  joinThreads(threads)

type
  GffCtx = object
    items: ptr UncheckedArray[tuple[data, ext: string]]
    results: ptr UncheckedArray[Converted]
  YamlCtx = object
    texts: ptr UncheckedArray[string]
    results: ptr UncheckedArray[Converted]
    check: bool

proc gffAt(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].} =
  let c = cast[ptr GffCtx](ctx)
  c.results[i] = gffToYaml(c.items[i].data, c.items[i].ext)

proc yamlAt(ctx: pointer, i: int) {.nimcall, gcsafe, raises: [].} =
  let c = cast[ptr YamlCtx](ctx)
  c.results[i] = yamlToGff(c.texts[i], c.check)

proc gffsToYaml*(items: seq[tuple[data, ext: string]]): seq[Converted] =
  result = newSeq[Converted](items.len)
  if items.len == 0: return
  var c = GffCtx(items: cast[ptr UncheckedArray[tuple[data, ext: string]]](unsafeAddr items[0]),
                 results: cast[ptr UncheckedArray[Converted]](addr result[0]))
  parallel(items.len, addr c, gffAt)

proc yamlsToGff*(texts: seq[string], check: bool): seq[Converted] =
  result = newSeq[Converted](texts.len)
  if texts.len == 0: return
  var c = YamlCtx(texts: cast[ptr UncheckedArray[string]](unsafeAddr texts[0]),
                  results: cast[ptr UncheckedArray[Converted]](addr result[0]), check: check)
  parallel(texts.len, addr c, yamlAt)
