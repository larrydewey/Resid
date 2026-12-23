# Plan: showing a frame

**Status (2026-12-23): a plan, not reviewed by the owner, nothing built.**
It answers finding F18 of `PLAN-gpu-host.md`: no phase there shows a frame.
It covers Linux with Wayland; Android (§8A.3 there) has the same shape and
its own plan, and what Hafen offers a program is an open question.

## 1. Who does what

Three processes. The **program** holds the window (`display`) and never maps
GPU memory. The **host** renders and never speaks to the window server: its
sandbox gains no socket. The **compositor** shows.

| Way | What crosses | When |
|---|---|---|
| **Direct** | The host exports each of its three window images as a dma-buf. The descriptor goes once through the program to the compositor (`zwp_linux_dmabuf_v1`) and then only "frame n is ready" per frame | A driver and compositor that agree on a format, on the same GPU |
| **Copied** | The host copies the finished image into a sealed shared mapping the program made; the program gives that mapping to the compositor as `wl_shm` | Everything else: lavapipe, two GPUs, X11, a compositor without dma-bufs |

The copied way is built first. It works everywhere, it can be tested in the
cloud, and it is the way back when the direct one is refused. At 1920x1200 a
frame is 9.2 MB; G1a's copies suggest about 1 ms for it, which is too much of
a 60 Hz game's time to be the only way and little enough to be a fallback.

`g.info()` says which way a window uses. A change to the copied way is
reported to the program, never silent.

## 2. The program's side

```resid
Swap s = g.swap(window, SwapOpts { .images = 3, .hdr = false })?;
Frame f = g.next_image(s)?;           // waits for a free image, with a deadline
Ticket t = g.submit(a, [.., Cmd.Draw(.., f)])?;
Bool shown = g.present(s, f, t)?;     // f is consumed
```

- `gpu` makes the image, `display` sends it. A program needs both, and a
  dependency holding one cannot do the other's half.
- The window and the Wayland protocol stay in `resid-gui`, which today
  attaches only `wl_shm` buffers. It gains one entry, to attach a buffer
  made elsewhere, so a game and an ordinary window share the same input,
  resize and pacing code.
- `resid_disp_send` passes only the descriptor of a live shared mapping
  today. It gains exactly one more kind: a frame of a live `Swap`, by handle.
  A program still cannot pass a number of its choosing.

## 3. What is not trusted

| From | Could | Answer |
|---|---|---|
| Host | Send a descriptor that is not a dma-buf, such as a socket or a file it opened in phase A | The runtime checks the file system type and the size before the handle exists, accepts a descriptor only in reply to a `swap` request, only as many as asked for, and closes the rest |
| Host | Lie about stride, offset or modifier | Checked against the size asked for and the descriptor's real size, without overflow. The modifier must be one the program offered |
| Host | Say a frame is ready when it is not | A torn picture, inside that window. Not a memory fault |
| Host | Write to an image while the compositor reads | The same. The compositor's own driver must already survive this from any client |
| Compositor | Send a hostile format table | Size bounded, read once into private memory, pairs parsed totally; unknown formats dropped |
| Compositor | Never release an image, or stop asking for frames | `next_image` has a deadline and answers `Timeout`; the program goes on ticking. A hidden window is the ordinary case of this |

**A stuck GPU job cannot freeze the desktop.** The host tells the program a
frame is ready only once the GPU has finished it, and only then is it
committed. The compositor never waits on our work.

## 4. Synchronization

- **Finished before shown:** by the CPU, as above: the timeline value is
  reached, the host rings, the program commits. G1a's wake-up cost, p99
  33-40 us, is paid once a frame. Passing GPU fences to the compositor would
  save that and give it something of ours to wait for; not in this plan.
- **Released before drawn on again:** `wl_buffer.release` alone is not enough
  where the compositor's GPU may still be reading. The host waits for the
  dma-buf's own fences (`poll` for writing), with a deadline, before an image
  is free. Phase B's filter must allow `poll` on it; no new `ioctl`.
- **Drivers without fences on the buffer** (NVIDIA's, historically) use the
  copied way until explicit sync (`linux-drm-syncobj-v1`) has a plan and a
  card to test on.
- **Pacing:** one frame per frame callback, at most two in flight, so a
  picture is at most two refreshes old. The clock of the simulation does not
  come from here.

## 5. Changes while running

| Event | What happens |
|---|---|
| Resize, or a move to another scale | A new set of images; the old ones live until the compositor releases them. At most two sets at once, both counted in the GPU memory budget |
| Compositor's preferred formats change | The same path as a resize |
| `DeviceLost` | The window stays and keeps its last picture. The program opens a new host and a new `Swap` for the same window |
| Compositor gone | The window's error, from `resid-gui`; the GPU side is closed in order |

## 6. Phases

| Phase | Work | Done when | Where |
|---|---|---|---|
| **W1 Copied** | `Swap`, the shared mapping as a window buffer, `resid-gui`'s entry, resize | A triangle in a headless Weston matches the expected picture; resized 1,000 times without growth; every row of §3 that applies has a hostile test | Cloud |
| **W2 Descriptors** | The dma-buf handle, its checks, passing it on | A fake host sending sockets, files, short and surplus descriptors is refused every time | Cloud |
| **W3 Direct** | Modifiers, choosing the GPU, waiting for release | 10 minutes at the ThinkPad's refresh rate without a tear or a missed frame that is ours; a stuck shader leaves the desktop alive | ThinkPad |
| **W4 Gate G2** | Whole frames, including showing them | `PLAN-gpu-host.md` §11 | ThinkPad |

W1 needs P5. W2 needs only P4.

## 7. What the cloud cannot tell us

lavapipe here exports dma-bufs but has neither format modifiers
(`VK_EXT_image_drm_format_modifier`), nor the extension naming its GPU, nor
sync descriptors, and the container has no `/dev/udmabuf`. So **nothing of the
direct way can be shown to work before the ThinkPad.** The facts about dma-buf
fences and modifiers above are from the kernel's and Wayland's documents as
remembered, and W3 starts by confirming them on that machine.

## 8. For the owner

1. **The copied way first, then direct** (proposed). The other order gives the
   fast way sooner, but nothing to test in the cloud.
2. **`resid-gui` owns the window** (proposed), so Phenom depends on it. The
   other choice is a small window layer in Phenom, with its own input code.
