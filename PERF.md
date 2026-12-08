# Frame-cost profile — Slag Goat on Slag

Where a frame's time actually goes, measured in the running client, and what that
says about optimising the engine. Two engine revisions were compared because the
game lost ~7 fps when it moved to the second one; §6 shows that the loss was the
build rather than the revision, which is itself the most actionable finding here.

## 0. TL;DR

- **The frame is CPU-bound in the scene, not GPU-bound.** The buffer swap
  (`boundary`) costs 0.07–0.08 ms. There is no hidden GPU wait to find.
- **The biggest single cost is the herd: 5.4 ms/frame for 7 goats.** It is
  per-bot CPU skinning (`updateModelAnimation` deforms the mesh) plus one model
  draw per bot. No other phase is close. *(0.5 ms once the client ran on a
  `gpu-skinning` build — §7b.)*
- **The grass is second: ~2.0 ms/frame** (1.76 visible + 0.28 in the shadow pass,
  down from 5.0) for ~370 immediate-mode cube draws — and the shadow pass draws the
  same grass again.
- **Mods cost ~0.9 ms/frame** (`mods_upd` + `mods_draw3d`) with four mods loaded,
  down from 2.0.
- **Rain scales with a count the weather sets, and used to be the third cost**: in a
  full downpour `rain_upd` was 0.89–0.95 ms for ~600 drops; it is 0.08–0.09 now. What
  is left of the rain is `rain2d` (0.62), one `drawLine` crossing per drop.
- **Every small phase in the table carries a ~0.03 ms floor** — `perfMark` is two
  engine calls — which is ~1.1 ms of the reported sum across ~36 phases. `peers_upd`,
  `terrain_upd`, `mod2d`, `goat`, `clouds_upd`, `stars` and `food_upd` are essentially
  all floor.
- **Engine `8a4209fa` is not shown to be slower.** It measured 17% slower, and
  then the *same source* — verified byte-identical — measured as fast as the old
  engine, depending only on how cargo built it. See §6.
- **A ±20% build-to-build spread is larger than anything else found here**, and it
  lives in the engine's compiled code: the pure-JS interpreter loop is identical
  between those two binaries, while every path that enters native code is 13–29%
  slower in the slow one. **`codegen-units = 1` + `lto = "thin"` removes it** and
  lands on the fast side, for ~7× the build time (§6).
- **The scene’s cost is per global *read*, and it is a specific kind of read.**
  §4b’s rule (“a body that names a global is not compiled”) is corrected by §4c:
  the scene’s bodies *do* compile, and what they pay is ~63 ns for every read of a
  script-level `const`/`let`/function *name* inside a loop — 25× the same read from
  a local, and 25× a global *object* property like `Math` or `rl` (2.5–7 ns),
  because the engine’s global-value cell only warms for object records (§4c). Inside
  a **mod** the cell was disabled entirely by an unclean env chain on the pin measured
  here, so a global read there cost ~2.9 µs — which is why `mods/birds` needed its
  `Math` members frozen. **On `7d975c8` that is no longer true**: the same fixture reads
  12–13 ns, so mods compile their global reads too (Appendix D).
- **Removing global reads from four hot bodies recovered 2.1–2.3 ms/frame dry and
  ~0.8 ms more in the rain**: the grass grid 2.88 → 1.76 ms (`shadow_grass` 0.53 →
  0.28–0.36), the goat collision resolve 0.49 → 0.22 ms, the birds mod (0.70 →
  0.47–0.53 update, 0.68 → 0.31–0.37 draw), and the rain drops (0.89–0.95 →
  0.08–0.09 in a held downpour) (§4b, §5b). The arithmetic, the ~1000 draw calls and
  the behaviour of every system are unchanged; only the reads moved.
- **The frame is at vsync, so these wins show up as headroom, not as fps.** The
  sum of the phases went 14.3 → 12.0–12.2 ms dry, and a held downpour still only
  reaches 13.2 ms of a 16.7 ms budget (`boundary`, the swap wait, absorbs the rest);
  fps stayed 59–61 throughout. The budget is what changes; fps only will when the
  *sum* drops under ~16 ms with margin, or on hardware slower than this.
- **The scene side of this is done, and what is left is the engine's interface to
  it.** Every hot loop that could be moved into a parameter-only body has been
  (§5b, “what is left”). The remaining phases are counts of engine crossings — 670
  `drawLine` in rain, ~370 `drawCube` of grass, ~10 key reads a frame — or engine
  cost inside one call. The levers that are left are a batched submission path and a
  batched key read (§7.1).
- **The herd's 5.4 ms was CPU skinning, and it is gone.** With the engine's
  `gpu-skinning` build the scene routes every animated model through a skinned
  shader: `bots` 5.5–5.9 → 0.3–0.8 ms and `goat_pose` 0.79 → 0.04, ~6 ms of a
  16.6 ms budget for 7 goats, with the frame still at vsync (§7b). The grass is now
  the largest phase in the frame, by a wide margin.
- **The lever for the engine is the compile gate, then the crossing.** A frame
  here is also thousands of `rl.*` calls, but the microsecond figures §4 read off
  the probe were mostly the interpreter, not the crossing (§4b): fix the gate and
  the scene's own loops stop paying it.
- **The engine's `b6471e55` (155 commits) is invisible in this frame.** Same scene,
  both pins, 12–13 dry windows each: every phase is within 0.02 ms and both totals
  sit on the vsync cap (9.55 vs 9.59 ms of phases, `boundary` 6.94 vs 6.90). The
  probe is unchanged (a call 4.51 → 4.42 µs, a property read 8.29 → 8.25) and so
  are the scene's loop bodies; the two rows that moved outside the noise are
  object-literal creation, **+5.8%** (`perf loop new`, 143.1 → 151.4 ns/iter), and
  `player.state()`, **−25%** in the mods' corpus (Appendix E). **The JIT cache
  fix on top of it (`1f534297`) is invisible for the same reason it cannot
  apply**: 358 bodies compile against a cap of 1024, so `jit evicted` is 0 — but
  the census reads 134 deopt events a frame, which is where the per-call cost
  §4c left open probably lives (Appendix E).
- **A 30% "regression" from the engine's `master` line was the build, not the engine.** The
  same commit as a `path` dependency measures 10.64 ms of phases and as a `git` dependency
  14.06, with identical verdicts and identical generated code — §6's artifact, which
  `codegen-units = 1` and thin (or fat) LTO no longer suppress. Alignment pins it
  (`-C llvm-args=-align-all-functions=5`: both pins 10.7–10.9), and the engine's actual fix
  — `perf(crux,jit): stop producing inline smi Numbers` — removes it outright: unflagged,
  `509eef06` reads 10.22–10.56 ms against 10.34–10.70 for the old pin, with the bodies it
  refuses down from 202 to 4 and `call-outer` from 32.6 to 19.7 ns/iter (Appendix F).

- **The `ad552a91` splice win was a miscompile, and `0ed9df89` fixes it.** The optimizing tier rewrites
  a callee's env-resolved `IdentLoad` to `GlobalLoad`, but the helper behind `GlobalLoad` read the
  global *object*: a top-level `const`/`let` lives in the global declarative record, so the spliced
  read returned `undefined` and `terrainHeight`'s `if (!TERRAIN_MESH_OK) return 0` drew the herd at
  `y = 0`. The fix resolves at the global environment; the splice, and its win, stay (Appendix G).

## 1. What was measured, and how

| | |
| --- | --- |
| Binary | `cargo build --release -p goats`, the real client (window, vsync, audio) |
| Scene | the game as it stands, 7 bots, 4 mods, default settings, lit shader + shadow map on |
| Run | ~90 s each: load, `perf probe` ×3 after warm-up, `perf on`, 60–70 s of frames |
| Machine | one Windows box, same shell, same protocol for every run |
| Weather | offline and seeded, so the runs follow the same weather timeline and the windows line up |
| Resolution | per phase, ms/frame, averaged over 240-frame windows |

Engine revisions compared:

| revision | what it is |
| --- | --- |
| `2dba2c5e` | what `main` pinned before this work ("move the engine to 2dba2c5e") |
| `8a4209fa` | `feat(raylib): complete the rl surface's blending, textures and images` — the commit M19 needs (M19a), and the one the drop arrived with |

A third configuration was used to isolate the engine from the scene: the M19
scene code on the **old** engine. That runs at the old engine's speed, so the
scene-side changes are not the cause.

| configuration | fps |
| --- | --- |
| `main` (old engine `2dba2c5e`, git dep, no M19) | 56–62 |
| M19 scene, old engine, git dep | 55–61 |
| M19 scene, old engine, **path** dep | 55–60 |
| M19 scene, new engine `8a4209f`, **path** dep | 52–60 |
| M19 scene, new engine `8a4209f`, git dep | 45–49 |
| M19 scene, new engine, git dep, `tune explosions.enabled 0` | 46–54 |

## 2. Instrumentation

A `perf` verb was added to the console (this is a benchmark, not a feature):

```text
perf on          log the phase breakdown every 240 frames
perf             print the breakdown now and reset the window
perf probe       run the micro-probe: 4 loops of 20 000 iterations each
```

Each logged window carries three frame-time numbers beside the phases, because a
phases' average cannot see a stutter (the engine's safe-point collections are one
long frame each — Appendix B):

```text
worst 701.1          the longest frame in the window, ms
slow 5 slowms 1022.6 frames over 30 ms (a dropped 60 Hz frame), and their total
```

The phase marks live in `sceneFrame` (`crates/goats/src/game/goat.js`), in
`renderShadowMap` (`lighting.js`) and in the grass loop (`weather.js`); the block
itself is at the end of `goat.js`. Each mark is two `rl.getTime()` calls, so
turning the probe off leaves one boolean test per mark. `rb_mesh` and `rb_bake`
(water.js) are marks *inside* a rebuild and cost nothing on a frame that does not
rebuild anything -- there is one at most every 24 m of travel, and a crater's own
patches are ~1 ms each (*What a crater costs in the frame*).

Two things to read the numbers with:

- **A phase time is submission plus whatever is synchronous inside the call.**
  The frame is vsynced, so a healthy frame is quantised to 16.7 ms; the
  breakdown decomposes the *budget*, and `boundary` is where the leftover waits.
- **`boundary` being 0.07 ms is the headline fact about the renderer**: the GPU
  keeps up, and the frame is long because our own CPU work is.

## 3. The frame, phase by phase

Representative steady-state window (n=240), ms/frame. Both columns are cargo
**git-dependency** builds — read §6 before reading them as a comparison of
revisions: the same source built as a path dependency lands on the *old*
column's numbers.

| phase | old `2dba2c5e` | new `8a4209fa` | Δ |
| --- | ---: | ---: | ---: |
| food (nearest tuft, each frame) | 0.08 | 0.10 | +0.02 |
| weather (state machine + wind) | 0.17 | 0.23 | +0.06 |
| clouds_upd (volumetric cloud state) | 0.99 | 1.27 | **+0.28** |
| audio | 0.19 | 0.22 | +0.03 |
| food_upd | 0.09 | 0.12 | +0.03 |
| fx_upd (mines + effects) | 0.18 | 0.22 | +0.04 |
| light (ambient + light + shadow state) | 0.20 | 0.23 | +0.03 |
| input (keys, mouse, camera) | 0.16 | 0.23 | +0.07 |
| goat_sim (gait state machine + movement) | 0.35 | 0.50 | **+0.15** |
| goat_pose (player skinning) | 0.78 | 0.80 | +0.02 |
| bots_ai (7 bots) | 0.20 | 0.28 | +0.08 |
| collide (goat vs herd, 2 passes) | 0.60 | 0.80 | **+0.20** |
| mods_upd (mod `update` hooks) | 0.85 | 1.00 | **+0.15** |
| *update subtotal* | *4.93* | *6.11* | *+1.18* |
| sky2d (sky shader or gradient) | 0.23 | 0.32 | +0.09 |
| shadow_grass (grass in the shadow pass) | 0.64 | 0.87 | **+0.23** |
| shadow_goat | 0.05 | 0.07 | +0.02 |
| shadow_bots (7 bots in the shadow pass) | 0.85 | 0.90 | +0.05 |
| stars | 0.07 | 0.10 | +0.03 |
| **tufts (grass, main pass)** | **3.48** | **4.16** | **+0.68** |
| goat (model + eyes) | 0.04 | 0.05 | +0.01 |
| **bots (7 skinned models)** | **5.37** | **5.38** | +0.01 |
| mods_draw3d (mod `draw3d` hooks) | 0.81 | 1.13 | **+0.32** |
| endmode3d | 0.08 | 0.09 | +0.01 |
| hud / mods_hud / ui | 0.32 | 0.40 | +0.08 |
| *draw subtotal* | *12.34* | *13.95* | *+1.60* |
| boundary (buffer swap) | 0.07 | 0.08 | +0.01 |
| **total** | **17.3** | **20.1** | **+2.8** |
| fps | 55–58 | 46–51 | −7 |

Phase times not listed individually (`rain_upd`, `rain2d`, `terrain`, `goat`,
`peers`, `fx`, `clouds`, `mod2d`, `shadow_tail`) are each ≤0.17 ms and weather-
dependent: `rain_upd` and `rain2d` rise to ~1.6 and ~1.0 ms while it rains.

Measured draw volume: **368–380 cube draws per frame** (grass, main and shadow
passes together).

## 4. The engine crossing (micro-probe)

Four loops, 20 000 iterations each, in one function, three consecutive probes
after the JIT has settled. Nanoseconds per iteration *as reported by the probe*.

| loop | old | new | Δ |
| --- | --- | --- | --- |
| `sink += i * 3` (nothing native) | 648 / 769 / 699 | 676 / 676 / 647 | **unchanged** |
| `sink += rl.getFPS()` (a native call) | 3131 / 3138 / 3184 | 3604 / 4141 / 3419 | **+12…+31%** |
| `sink += rl.WHITE` (a property read) | 5639 / 5553 / 5603 | 7713 / 6151 / 6935 | **+10…+37%** |
| `sink += Math.sin(i)` | 3244 / 3192 / 3226 | 3942 / 3679 / 4339 | **+14…+34%** |

**Read the rows relatively, not absolutely.** The arithmetic loop reports ~0.7 µs
per iteration, which no JIT'd loop would; the whole probe function contains
native calls, so it is executed by the interpreter and the absolute numbers
carry that overhead. What survives the caveat is the comparison:

- The **pure-JS floor is identical** on both revisions (0.65–0.77 µs).
- Everything that **touches the engine** — a call, a property read, even
  `Math.sin` — got **10–40% slower**, subtracting the floor: a crossing went from
  ~2.4 µs to ~2.9–3.4 µs, and a property read from ~4.9 µs to ~5.5–7.0 µs.
- A property read on `rl` measuring *more* than a call suggests those constants
  are not plain data. If they are native accessors, every `rl.KEY_W`-style read
  in the scene is a crossing.

**§4b supersedes the reading above.** `Math.sin` is not slow and `rl.WHITE` is not
an accessor: the *loop* is not compiled, because the function holding it names
`rl` and `Math`. The same loop in a function that names neither runs 60× faster.
The relative result (a native-touching loop got slower between the two builds)
still stands — that is a build effect on the interpreted path as well.

## 4b. What the engine actually compiles

> **Corrected by §4c.** Everything below was measured from `mods/jitprobe`, i.e. from
> inside a **mod**, whose env chain is not clean and which therefore disables the
> engine's global fast cell for every global read. The *rule* it states does not hold
> for the scene; the *measurements* are real and describe mods. Read §4c for the
> corrected, cross-engine picture before acting on anything here.

The `perf probe` loop that started this was the interpreter, not the crossing, and
the rule behind it is narrow enough to state, measure and code around.

`perf probe` reports `pureNs` (added during this work): the identical
`sink += i * 3` loop, in a function of its own with no engine call and no global
in it. Measured on the current binary it reports **9.7–56.6 ns** per iteration
(56.6 on the first probe, ~9.7 once the engine has settled) against **646–707 ns**
for the same loop beside the engine calls — a ~60× gap, which is the interpreter's
own per-step cost (~90–200 ns for the ~4 steps a loop iteration takes).

To find the *rule* rather than guess at it, `mods/jitprobe` (a throwaway
measurement mod, `jitprobe` verb) times one body per shape over 200 000
iterations, warm, after the JIT has been consulted. Nanoseconds per iteration;
four runs, same binary, same order as listed (and note these bodies are inside a
*mod* — see §4c):

| body | ns/iter | verdict |
| --- | ---: | --- |
| `sink += i * 3`, parameters only | 9.2–15.4 | compiled |
| `+` a wrapper-scope `const` | 12.8–20.9 | compiled |
| `+` a two-level member chain on that const | 17.3–28.8 | compiled |
| `+` a call to a wrapper-scope function | 55.6–56.8 | compiled |
| `+` a call to a parameter | 13.6–13.9 | compiled |
| `+` `(i + 1) ** 0.5` | 32.1–35.4 | compiled |
| `+` a `continue` | 24.2–25.5 | compiled |
| `+` an `if`/`else` | 20.8–21.7 | compiled |
| nested loops with member reads *and writes* | 30.6–34.4 | compiled |
| **`+` a true global read (`Math.PI`)** | **2830–2913** | **interpreted** |
| **`+` a global object property read** | **3030–3051** | **interpreted** |
| **`+` a call to a global function** | **3030–3032** | **interpreted** |
| **`+` `Math.sqrt(i)`** | **2829–3286** | **interpreted** |

So the gate is: **a body that names a true global is not compiled.** A global read,
not a global *call*, is enough on its own; note the last four rows are ~100× the
rows above them and that swapping `Math.sqrt(i)` for `(i + 1) ** 0.5` moves a row
from the interpreted group to the compiled one. Calls are fine — including calls
to functions the body does not know statically — and so are member reads and
writes on objects reached through a local, a parameter or a captured binding,
nested loops, `continue`, and declarations inside blocks. The engine does have
`load_ident`/`get_global` slow paths for compiled bodies, so what fails is
certification / leaf eligibility rather than the lowering — which is why this is
worth raising upstream: **the scene is written the way JS is normally written,
and normal JS is exactly what does not compile.**

This is not a fixture-only effect. All three of this session’s frame-level wins
are the rule in the scene:

| change | body | phase (ms/frame) |
| --- | --- | ---: |
| three `Math.imul`, one `Math.sin` and a `terrainHeight()` call moved out of the grass grid into parameters | `tuftField` | `tufts` 2.88 → 1.78, `shadow_grass` 0.53 → 0.36 |
| two `TUNING` reads and a `Math.sqrt` removed from the pair loop | `collidePairs` | `collide` 0.49 → 0.22 |
| every `Math.*` member frozen into a module-scope const (same functions, read as locals) | the birds mod’s step, pose and quaternion helpers | `mods_upd` 0.70 → 0.47–0.53, `mods_draw3d` 0.68 → 0.31–0.37 |
| the wind, the seed and `hash` passed in, the seed returned | `rainFall` | `rain_upd` 0.89–0.95 → 0.08–0.09 in a held downpour (§5b) |

The grass change is the cleanest evidence: the grid walks the same 600 cells, does
the same hash, and issues the same ~380 draws — only the reads moved.

There are two forms of the same fix, and which one applies is a judgement about
the call graph. The grass grid, the collision resolve and the rain drops take
**everything as a parameter** (`out, cellH, eaten, imul, sin, groundY, …`); the birds
mod instead **freezes the members at module scope** and reads them as captured
bindings, which needs no change to a signature anywhere. A module-scope `const` in a
mod lives in the mod wrapper’s scope, and reading it from a nested function is a
context-slot read, not a global one — measured at 13–18 ns/iter in the table above.
Prefer freezing when many small helpers each need the same two or three builtins;
prefer parameters when a leaf body needs one or two. **In the scene, only parameters
work**: a top-level `const` in the concatenated scene script is a global lexical
binding, and reading one costs ~63 ns a read (§4c), which is the same order as the
mod’s problem and just as worth hoisting out of a loop.

A kernel that has to hand back state — the rain’s PRNG seed advances once per
wrapped drop — returns it, since it cannot write the module’s global. And one
counter-example is on the record in §5b: precomputing *into* an array for an
interpreted consumer loses more than it saves.

## 4c. Correction: the scene *does* compile, and the cost is per read

§4b’s rule — “a body that names a true global is not compiled” — is wrong, and the
fixture that produced it could not have shown it: those bodies live inside a **mod**,
whose env chain is not clean, so the JIT disables its global fast cell for every
global read there. That is a real effect of its own (a global read costs ~2.9 µs in
a mod function where a script pays 7 ns for the same read), but it is a *mod* fact.
*(On `7d975c8` it is no longer a mod fact either: the same fixture reads 12–13 ns —
see “The mod compile gate has moved” in Appendix D.)*

Re-measured with the engine’s own cross-engine corpus runner (`slag --corpus`, the
same steady-state protocol as node), the picture is per-read rather than per-body:

| workload, 1,000,000 iterations | slag jit | slag jitless | node |
| --- | ---: | ---: | ---: |
| a top-level `const` read in the loop | **63.5 ms** | 96.6 | 0.58 |
| the same value read from a local | **2.5** | 17.2 | 0.59 |
| the same value as `globalThis.K` (object record) | **2.5** | 17.3 | 86.5 |
| the same loop, literal bound (no global read at all) | 1.06 | 10.1 | 0.18 |
| `Math.PI` in the loop body | 2.12 | 16.7 | 25.7 |
| `(i + 1) ** 0.5` / `Math.sqrt(i + 1)` | 5.7 / 8.7 | 15.4 / 20.8 | 0.53 / 25.7 |
| a script-level function called per iteration | 2.33 | 18.7 | 12.6 |
| a parameter-only kernel called 1000× | 11.9 | 69.2 | 0.79 |

The scene is evaluated as a script (`context.eval(SCENE)`), so its chain *is* clean
and its bodies are compiled. What it pays is **~63 ns for every read of a
script-level `const`/`let`/function name inside a compiled loop** — 25× the same
read from a local — because the engine’s global-value cell is only warmed for
global **object-record** properties (`Math`, `rl`, host globals: 2.5–7 ns) and never
for the global **declarative** record, which is what every top-level `const` here
is: `TUNING`, `BOTS`, `CLIP`, `RAIN`, `TUFT_POOL`, `EATEN`, `TERRAIN_CELL_H`, and
every scene function *name*. The engine-side write-up, with the code comment that
gives the soundness reason, is `slag/.notes/global-read-cells.md`; the shapes are now
corpus rows under `tools/corpus/workloads/globals/`.

So §5b’s wins are real and the recipe is unchanged in practice — hoist the reads out
of the loop — but the reason is “~63 ns per declarative read”, not “the body never
compiled”. Two consequences to carry:

- **`** 0.5` for `Math.sqrt` was not the win it looked like in §4b’s table.** `Math`
  is the *cheap* kind of global in a script (2.12 ms vs 1.06 for no read at all),
  and the corpus puts `Math.sqrt` at 30 ns/iter against `** 0.5`’s 20 ns. The
  substitution still matters in a *mod*, where every global read is ~2.9 µs. *(On
  `7d975c8` a mod's global read is ~13 ns and `Math.sqrt` is the cheaper of the two
  — Appendix D.)*
- **The magnitudes are not reconciled yet**, and this is now the most valuable open
  question in the profile: `collidePairs` still measures ~3.4 µs per pair-step, ~40×
  the corpus’s compiled kernel, and a single call to a compiled kernel measured
  ~226 µs once per frame against ~9 µs in a burst (§4b). Both point at how a
  compiled body is *reached*, not at whether it compiles.

**Open, and the next thing to chase:** the absolute cost of a *single* call to one
of these kernels does not match its cost in a burst. In the same process, the same
global-free body costs **~9 µs/call** called 2000 times in a row and **~226 µs/call**
called once per frame from the scene’s own update path (or from a console command),
stable across runs, with the measurement floor at ~2.9 µs. `collide`’s 0.22 ms per
frame matches the per-frame figure almost exactly, which suggests the scene’s
kernels are **still interpreted** and that what this session recovered is the cost
of the global reads that were removed rather than interpreter overhead in general.
What makes the per-call cost depend on the calling pattern — an eviction between
calls, the leaf-inline room check, a first-consult path — is the number to explain
in the engine: 226 µs for a body that measures 9 µs in a burst.
<br>(A second, smaller oddity in the same fixture: within one run the *same* body
measured 4147 ns/iter early and 93 ns/iter later, which is the same
pattern-dependence seen from the other side. Treat any single measurement of a
newly-called body as provisional until it is repeated.)

**Answered (Appendix D, `7d975c8`):** the body is interpreted because it has **two
sibling loop regions** — a player loop and a pair loop in one function. Minimal
bodies measure 9.2 ns/iter for one loop, 5.6 for a nested loop and **538 for two
sequential loops**; nesting is fine, siblings are not. It was never an eviction or
the inline-room check. Splitting the two loops into their own functions takes the
scene’s `collide` from 0.14 ms to 0.04 (the `perfMark` floor). The `226 µs/call`
above is 56 steps of such a body, i.e. the same interpretation, not a different
cost model.

## 5. Where our usage spends the frame

Top items, the slow git build of §3 beside the profile this repo now ships (§6):

| # | item | slow build | shipped | what it is |
| --- | --- | ---: | ---: | --- |
| 1 | `bots` | 5.38 | 5.37 | 7 bots: pose (CPU skinning) + model draw each |
| 2 | `tufts` | 4.16 | 2.77 | the grass field, ~370 immediate-mode cubes/frame |
| 3 | `clouds_upd` | 1.27 | 0.75 | volumetric cloud *state*, in JS, every frame |
| 4 | `mods_upd` | 1.00 | 0.72 | mods' `update` hooks |
| 5 | `mods_draw3d` | 1.13 | 0.68 | mods' `draw3d` hooks (the flock is the big one) |
| 6 | `shadow_bots` | 0.90 | 0.09–2.3 | the herd again, in the shadow pass (very variable) |
| 7 | `goat_pose` | 0.80 | 0.78 | the player's own CPU skinning |
| 8 | `collide` | 0.80 | 0.49 | goat-vs-herd resolution, two passes |
| 9 | `shadow_grass` | 0.87 | 0.49 | the grass again, in the shadow pass |
| 10 | `goat_sim` | 0.50 | 0.28 | gait state machine + movement |
| | *everything else* | ~2.0 | ~1.3 | weather, audio, food, input, hud, sky, stars, fx, terrain |

The order is the same either way; only the scale moves — except `bots`, which does
not move at all. That is the shape of the remaining work: one item is real per-call
work (CPU skinning of the herd) and everything else is the price of crossing into
the engine.

Two things stand out for the near term:

- **The grass is paid for twice.** `tufts` (4.16) + `shadow_grass` (0.87) = 5.0 ms
  for one visual idea, and 5.4 ms for the herd is the same order again.
- **Mods cost 2.0 ms/frame** with four mods, which is more than the shadow pass
  and more than the cloud state. Worth attributing per mod before adding more.

`shadow_bots` is worth a separate look: it ranged from 0.14 to 2.40 ms across
windows in the same run, which is a 17× spread on what should be a constant
amount of work.

## 5b. This session: the compile gate, worked around

Same machine, same protocol, same binary flags — only the bodies named in §4b
changed. A mod change needs no rebuild at all (the client loads `mods/` at
startup), so the birds row is measured in the same binary as the two before it.
All runs are `perf on` windows from a settled client, 7 bots, 4 mods, dry.
ms/frame:

| phase | before | + scene kernels | + birds |
| --- | ---: | ---: | ---: |
| `tufts` | 2.88 | 1.78 | 1.76–1.77 |
| `shadow_grass` | 0.53 | 0.35–0.36 | 0.28–0.36 |
| `collide` | 0.49 | 0.22 | 0.21–0.22 |
| `mods_upd` | 0.69–0.77 | 0.70–0.79 | **0.47–0.53** |
| `mods_draw3d` | 0.68–0.69 | 0.68 | **0.31–0.37** |
| `shadow_tail` | 0.14–0.15 | 0.14 | 0.03–0.13 |
| `endmode3d` | 0.08 | 0.08 | 0.02–0.09 |
| **sum of phases** | **14.31** | **12.78** | **11.99–12.21** |
| `boundary` | 2.22 | 3.55 | 4.24–4.32 |
| frame total | 16.53 | 16.33 | 16.31–16.45 |
| fps | 59 | 60 | 59–60 |

Ranges are run-to-run, and one of them has a known cause: the grass cull follows the
goat, so `tufts`, `shadow_grass` and the two tail spans move with it — the runs
above drew 347–381 cubes/frame. The `mods_*` rows are the ones to read: they are
the flock, they do not depend on where the goat is, and they fell by 0.24 and 0.34
ms/frame.

Two things to read from this. The JS phases fall by 2.1–2.3 ms and `boundary`
(the swap wait) takes exactly that back: the frame was already vsync-limited at
59–60, so the win appears as **headroom** — about a third of the 16.7 ms budget
returned — not as fps. And the phases that did not change are the ones the rule
predicts: `bots` 5.45–5.5 (the herd’s CPU skinning and model draw, inside a single
engine call), `goat_pose` 0.77–0.83 (the same for the player), and the rest of the
scene, which still reads globals.

One earlier attempt in this same phase **did not** pay: replacing the birds’
`update` loop’s four `Number.isFinite` global reads with one call changed
`mods_upd` by nothing measurable. That was the right shape for the wrong body —
the cost was never in the loop, it was in the O(n²) neighbour loop inside
`stepFly` and in the ~10 small helpers each bird calls, every one of which named
`Math` in its own body. Freezing the members (§4b) is what moved it.

### The wet frame, and the rain loop

Rain is the one system whose cost scales with a count the weather sets, so it gets
its own measurement: `weather rain` holds a full downpour (`rain: 1`, ~670 drops)
for as long as the command is re-issued, and `rain2d` — which this session did *not*
change — is the control for how many drops are live.

| phase | before (natural rain, 440–610 drops) | after (held downpour, ~670 drops) |
| --- | ---: | ---: |
| `rain_upd` | 0.89–0.95 | **0.08–0.09** |
| `rain2d` | 0.44–0.61 | 0.62–0.64 |

The update loop is ~10× cheaper and it is handling *more* drops than the run it is
compared with. `rainFall` (`weather.js`) takes the wind, the seed and `hash` as
parameters and returns the advanced seed, so the body stops naming globals; at
0.08 ms for ~670 drops it is ~75 ns a drop, which is machine code (and the phase
floor below is ~0.03 of it).

`rain2d` is where the rain now spends its time: one `rl.drawLine` crossing per drop,
~670 of them. That is not a JS problem — see §7.1.

**One thing that did not work, recorded so it is not retried.** The same split
applied to `drawRain` — hoist the four rounded endpoints into a scratch number pool
in a kernel, then let the interpreted draw loop read them — made the phase **2.4×
worse**: `rain2d` 0.62 → 1.50 ms. Four indexed reads of a shared array cost an
interpreted body more than the arithmetic they replaced (a monomorphic `d.x * w` is
cheaper than `pool[o + 2]` on a 4096-number array). It is reverted, and the comment
in `drawRain` records the numbers. The recipe holds when the *kernel* keeps the work
and the interpreted body gets smaller; it backfires when the interpreted body swaps
arithmetic for indirection.

### The measurement floor

`perfMark` itself costs something, and the M19 work handed us a way to measure it:
`tune explosions.enabled 0` turns the whole explosion system off, and
`updateExplosions` then returns on its first statement.

| `fx_upd` | ms/frame |
| --- | ---: |
| system on | 0.10 |
| `tune explosions.enabled 0` | **0.03** |

A phase that does nothing but be called and marked is **0.03 ms**, and with ~36
phases in the frame that is **~1.1 ms of the reported “sum of phases”** — around 9%
of it. Two consequences for reading the tables above. Small phases are mostly floor:
`peers_upd` 0.02, `terrain_upd` 0.02, `mod2d` 0.03, `goat` 0.04, `clouds_upd` 0.05
and `stars` 0.06 have essentially nothing left to win, and “0.15 ms” for a weather or
lighting phase is ~0.12 ms of work. And the *deltas* are unaffected: both sides of
every comparison carry the same floor.

### What is left in the scene, and why it is not JS work

With the rain loop done, every hot loop in the scene that could be moved into a
parameter-only body has been: the cloud drift, the grass field, the collision
resolve, the rain drops, and — in a mod — the flock. What remains above the floor,
by measured cost:

| phase | ms | what it actually is |
| --- | ---: | --- |
| `goat_sim` | 0.26 | ~10 `rl.isKeyDown` crossings in the gait and state machine |
| `sky2d` | 0.18 | `drawSky`: shader uniform sets |
| `audio` | 0.18 | `rl.updateMusic`/`setMusicVolume` — streaming work inside the engine |
| `hud` | 0.17 | text and rectangle draws |
| `weather` | 0.15 | four small scalar functions, one call each |
| `light` | 0.15 | `updateAmbient`/`updateLight`/`updateShadow` + two `lerpColor` |
| `input` | 0.12 | camera and action key reads |
| `rain2d` | 0.62 in rain | one `drawLine` per drop |
| `goat_pose` + `bots` | 0.8 + 5.5 | CPU skinning and one model draw per goat (0.04 + 0.5 on a `gpu-skinning` build, §7b) |

Every one of those is a count of engine crossings or an engine-side cost, not
arithmetic that can be moved. The lever is submission: a batched line/cube call and
a batched key-state read (§7.1). Optimising the scene further would now
be optimising the engine's interface to it.

## 6. The `8a4209f` "regression" is a build artifact

The first conclusion drawn from §3 was that engine `8a4209f` costs 17% of the
frame. **That does not survive checking.**

The commit touches exactly one code file, `crates/runtime/src/raylib.rs`
(+600/−68); no `Cargo.toml`, no new dependency. Its source is byte-identical to
what cargo's git checkout holds for the same revision — `diff -rq
--strip-trailing-cr` over the whole `crates/` tree reports no difference — so the
only source difference between the two builds is line endings (the git checkout
is LF, a Windows checkout is CRLF).

Building that one source two ways, and alternating the two binaries in a single
session:

| binary (both built from `8a4209f`) | `tufts` | `mods_draw3d` | fps |
| --- | ---: | ---: | ---: |
| cargo **path** dependency | 3.47–3.49 | 0.82–0.84 | 52–55 |
| cargo **git** dependency | 4.48–4.81 | 1.07–1.15 | 45–49 |
| *path again* | 3.48–3.49 | 0.83 | 52–55 |
| *git again* | 4.48–4.81 | 1.07–1.10 | 45–49 |

The micro-probe on those two binaries:

| loop | path build | git build | Δ |
| --- | ---: | ---: | ---: |
| `sink += i * 3` (nothing native) | 654–795 | 611–718 | **unchanged** |
| `sink += rl.getFPS()` | 3154–3167 | 3532–3881 | +13…+23% |
| `sink += rl.WHITE` | 5495–5632 | 6626–6982 | +18…+27% |
| `sink += Math.sin(i)` | 3188–3353 | 4039–4107 | +22…+29% |

And the full matrix for the engine revisions:

| engine source | dependency kind | fps | `tufts` |
| --- | --- | ---: | ---: |
| `2dba2c5e` (old) | git | 55–61 | 3.48 |
| `2dba2c5e` (old) | path | 55–60 | 3.52 |
| `8a4209f` (new) | path | 52–60 | 3.46–3.49 |
| `8a4209f` (new) | git | 45–49 | 4.48–4.81 |

What this says:

- The slow binary is **not** explained by its source: the same source built the
  other way is as fast as the old engine.
- Being a git dependency is **not** the cause either: the *old* source built as a
  git dependency is fast.
- The difference is in what the source was **compiled into**, not in what it does:
  the pure-JS interpreter loop is identical in both binaries, while every path
  that enters native code is 13–29% slower.
- Three of four builds are fast, which is what an unlucky code layout looks like,
  and there is a known mechanism for it: cargo passes a crate hash
  (`-C metadata`) that includes the package's **source id**, and that hash feeds
  codegen-unit partitioning. At the default `codegen-units = 16`, the same source
  is therefore split into different units, inlined differently and laid out
  differently. The two binaries differ by 1,536 bytes — the size of a few embedded
  path strings at these path lengths.

So the earlier attribution is withdrawn: `8a4209f` is not shown to be slower. The
honest statement is that **this engine currently has a build-to-build spread on
native dispatch that is larger than any source change we can measure** — which is
worth acting on in its own right, because it makes a real regression and an
unlucky build indistinguishable from the outside.

Two observations from trying to pin it:

- Adding an inert item to the engine (`fn layout_pad_a() -> u64`) did **not** move
  the fast build (57–60 fps). The sensitivity is real but not triggered by every
  change, which is exactly what makes it hard to control from outside.
- The one build that is consistently slow is reproducible: rebuilding the git
  dependency reproduces 45–49 fps and `tufts ≈ 4.0–4.8`, so it is not noise
  between runs — it is that binary.

### The experiment, run

Adding `codegen-units = 1` to `[profile.release]` and rebuilding the *same* source
(git dependency, `8a4209f`) recovers the whole spread:

| | slow build (16 CGUs) | fast build (path dep) | `codegen-units = 1` |
| --- | ---: | ---: | ---: |
| fps | 45–49 | 52–60 | **51–56** |
| `tufts` | 4.01–4.81 | 3.46–3.49 | **3.49–3.54** |
| `collide` | 0.80 | 0.60 | **0.59–0.60** |
| `goat_sim` | 0.50 | 0.34 | **0.34–0.35** |
| `clouds_upd` | 1.20–1.28 | 0.99 | **0.95–0.96** |
| `mods_draw3d` | 1.07–1.20 | 0.81 | **0.87–0.89** |
| probe `rl.getFPS()` | 3532–3881 | 3154–3167 | **3113–3161** |
| probe `rl.WHITE` | 6626–6982 | 5495–5632 | **5447–5592** |
| probe `Math.sin(i)` | 4039–4107 | 3188–3353 | **3013–3267** |
| probe `i * 3` | 611–718 | 654–795 | **662–714** |

So the mechanism is confirmed in effect even if the exact code movement is not
visible: putting the engine in one codegen unit removes the freedom the crate hash
was exploiting, and the build lands on the fast side, reproducibly.

Both LTO modes were then measured against one codegen unit alone:

| | 16 CGUs | 1 CGU | **1 CGU + thin LTO** | 1 CGU + fat LTO |
| --- | ---: | ---: | ---: | ---: |
| fps | 45–49 | 51–56 | **55–62** | 57–61 |
| `tufts` | 4.01–4.81 | 3.49–3.54 | **2.77–2.82** | 2.85–2.92 |
| `collide` | 0.80 | 0.59–0.60 | **0.49–0.51** | 0.51–0.53 |
| `goat_sim` | 0.50 | 0.34–0.35 | **0.27–0.29** | 0.29–0.30 |
| `clouds_upd` | 1.20–1.28 | 0.95–0.96 | **0.75–0.77** | 0.76–0.82 |
| `bots` | 5.36–5.40 | 5.45–5.48 | **5.37–5.45** | 5.52–5.66 |
| `boundary` | 0.08 | 0.22 | **0.07–0.15** | 0.19–0.81 |
| build | ~30 s | 2 m 35 s | **3 m 27 s** | 6 m 22 s |

The frame lands at ~16.3 ms either way, so the two LTO modes are a tie on frame
time. Thin is kept because its phases are consistently a little lower, it does not
regress `bots`, and it builds in half the time. Note `boundary` in the fat build:
at 0.19–0.81 ms the frame has come close enough to the 16.7 ms budget that the
swap starts absorbing the slack — a different problem from the one this document
opened with.

The profile removes the *disqualifying* spread (the 13–29% one); it does not make
the measurement perfectly stable. Re-measuring the thin build later gave `bots`
6.04–6.09 with `boundary` 0.41–1.08 and 59–63 fps — one phase still varies by
~12% between builds, but the frame is now at the vsync cap, so it no longer shows
in the frame rate.

One thing that did **not** move in any of the four builds: `bots` (5.36–5.66
throughout). The herd's cost is inside `updateModelAnimation` and `drawModelEx` —
real work per call, not crossing overhead — so no build flag can touch it. At
5.4 ms of a 16.3 ms frame it is now the whole game.

## 6b. What survives from the original attribution

Everything in §3–§5: the phase profile is of a *binary*, not of a source change,
and it was measured on a build whose input was unchanged between the phases. The
per-phase shape (herd 5.4 ms, grass 4.2 ms, mods 2.0 ms, shadow pass ~1.9 ms) is
unchanged, and `boundary ≈ 0.08 ms` is unaffected.

What does not survive is the claim that the *engine commit* is the cause. The
table in §3 should be read as "this build is faster than that build", not as
"this revision is faster than that revision".

## 7. Recommendations

### 7.1 Engine

0. **Keep the release profile as it is: `codegen-units = 1` + `lto = "thin"`**
   (§6). Together they recovered the whole build spread and then some: the same
   engine source and the same scene went from 45–49 fps to 55–62, with every phase
   improving except the herd's own work. Cost: ~3 m 27 s per release build.
   `lto = "fat"` is a tie on frame time and twice the build. The iteration profiles
   added later (`dev` and `fast` in the root `Cargo.toml`) drop both settings on
   purpose; no number in this document was taken with either.
1. **Attack the compile gate (§4b) before the crossing.** A body that names a
true global is not compiled at all, and this scene names globals everywhere, so
the interpreter’s ~90–200 ns/step is what most of the frame is actually paying.
The JIT already has the `load_ident`/`get_global` slow paths for it, so the gate
is in certification / leaf eligibility. Whatever is decided there, the number to
beat is measured: 9–35 ns/iter compiled versus ~2900 ns/iter for the same body
with one global read in it. Relaxing it requires no changes to any scene, ours
included.
2. **Then the calling-pattern dependence (§4b).** The same global-free body costs
~9 µs/call in a burst and ~226 µs/call once per frame, in the same process. If a
compiled body can be reached reliably once per frame, the kernels this session
rewrote would go to ~0.01 ms each instead of 0.22 and ~0.9.
3. **A batched immediate-mode path.** The scene’s remaining JSON-side cost is
   almost entirely submission counts: ~670 `rl.drawLine` in a downpour, ~370
   `rl.drawCube` for the grass (twice, with the shadow pass), plus the `hud`
   rectangles and text. Anything that lets the scene submit N primitives in one
   crossing — a line/quad batch, or a mesh it can rebuild — removes most of
   `rain2d`, `tufts`, `shadow_grass` and `hud` at once. The JS round those loops is
   already as small as this engine lets it be (§5b).
4. **A batched key-state read.** `goat_sim` (0.26) and `input` (0.12) are ~10
   `rl.isKeyDown` crossings a frame between them. One call returning the state of
   the keys the scene cares about (or a bitmask) would collapse that to one or two.
5. **GPU skinning. ✅ Landed (§7b).** CPU skinning is what makes the herd cost
   5.5 ms and what forces one model per goat (`updateModelAnimation` deforms the
   mesh itself, so two goats cannot share one). Bone matrices as uniforms collapse
   the first outright -- 5.5 ms becomes 0.5 -- and leave the second as a separate
   step; it was the single largest item left in the frame.
6. **Then the per-crossing cost.** A frame is thousands of `rl.*` reads and calls;
   the two items above remove a large fraction of them by construction, and what is
   left is worth attacking one crossing at a time (argument marshalling, the texture
   registry’s `Mutex`, whether each call allocates).

### 7.2 Scene

1. **Write hot bodies the way the gate wants them (§4b).** Two forms, both in
   use now: **parameters** (`collidePairs`, `tuftField` — the members of `TUNING`
   it needs, the caches it touches, and any builtin it calls are all passed in)
   and **frozen module-scope consts** (`mods/birds`, where `PI`/`SIN`/`COS`/… are
   captured bindings instead of `Math.*`, needing no signature change anywhere).
   Let the caller, which is interpreted anyway, do the global reads and the
   `rl.*` calls. Use `** 0.5` for a square root and `x < 0 ? -x : x` for
   `Math.abs`; both keep a body compiled where the `Math` call would not.
2. ~~The birds mod is the next candidate~~ **done** (§5b): `mods_upd` 0.70 → 0.47–0.53,
   `mods_draw3d` 0.68 → 0.31–0.37. What worked was freezing `Math`’s members; what
   did not was replacing the update loop’s own `Number.isFinite` reads, because the
   cost was never in that loop. `mods/birds` is the template for the rest: the
   helpers are untouched behaviourally, they just stop naming a global.
3. **Draw the grass once.** Build the visible field as a mesh instead of ~370
   immediate-mode cubes, and/or cut the shadow pass's grass (`shadow_grass`,
   0.35 ms after this session, draws the same grass the main pass already drew).
4. **Attribute the mods.** ~0.9 ms/frame for four mods, down from 1.4; measure
   per mod and per hook before adding a fifth.
5. Keep the herd honest: `bots_ai` is 0.16 ms while `bots` (pose + draw) is
   5.5 ms. The AI is not the problem; the rendering of it is, and it is one
   engine call per bot.
6. **This pass is complete.** Every hot loop that could live in a parameter-only
   body now does — the cloud drift, the grass field, the goat collisions, the rain
   drops, and the flock in `mods/birds`. Two things to carry forward: the recipe
   needs the *interpreted* body to get smaller, not to swap arithmetic for
   indirection (the `drawRain` counter-example in §5b cost 2.4×), and in the scene
   only parameters work, because a script-level `const` is a global binding.
   Everything still above the floor is a crossing or an engine cost (§5b), so the
   next move is §7.1, not another scene edit.

### 7b. GPU skinning: the client half, measured

Item 5 above is done. The engine half is a raylib *build* switch (`gpu-skinning` in
`slag`'s feature list, `rl.GPU_SKINNING` to branch on rather than assume, and
`rl.setModelCpuSkinning(model, true)` as the per-model way back for a rig a skinned
program cannot cover). The scene half is each of the three vertex shader families
compiled twice, one routing call per animated model as it loads, and the *plain*
programs kept for the grass and the terrain mesh, which carry no bone data to read
(`slag/.notes/gpu-skinning.md`; the code is `crates/goats/src/game/lighting.js`).

Two release builds of the client differing in that one feature word, the protocol of
§1 (7 bots, 4 mods, `perf on`, 240-frame windows, dry), and the windows compared by
index — the scene's own state makes `bots` drift *within* a run in both builds
(0.39 → 0.83 skinned, 5.61 → 5.90 CPU), so only like-for-like windows are quoted:

| phase | CPU skinning | `gpu-skinning` | Δ |
| --- | ---: | ---: | ---: |
| `bots` (7 goats, lit pass) | 5.49–5.90 | 0.27–0.83 | **−5.2** |
| `goat_pose` (the player) | 0.78–0.80 | 0.04 | **−0.75** |
| `shadow_goat` | 0.10–0.14 | 0.10–0.14 | 0 |
| `shadow_bots` | 0.07–0.18 | 0.02–0.19 | 0 |
| `bots_ai` (the same state machine) | 0.11–0.14 | 0.10–0.14 | 0 |
| `cubes/frame` | 354–367 | 360–367 | 0 |
| fps | 59–60 | 59–60 | 0 |

Three things to read off it:

- **The herd's cost was the deform, not the draw.** `bots` falls 91% while `bots_ai`
  and the drawn volume do not move: what left the frame is
  `updateModelAnimation`'s per-vertex pass over every goat's mesh, which this build
  replaces with a bone-matrix fill.
- **The shadow pass never paid for skinning** — `shadow_bots` does not change either
  way: it draws the pose the lit pass left in the model, which on this path is the
  bone matrices rather than deformed vertices.
- **~6 ms of a 16.6 ms budget, and no fps.** The frame sits at vsync before and
  after (§0), so the win is headroom: it is what lets the *sum* fall further under
  the budget, exactly as the earlier scene-side rounds did.

What it does not fix: the grass (`tufts` + `shadow_grass`, 2.7 + 0.5 ms in these
runs -- this session's grass is above §0's 2.0, in *both* columns, so read those two
together rather than as a delta) is now the largest phase in the frame by a wide
margin, and one model per goat is no longer *required* — one model can serve the whole
herd as long as each instance is updated immediately before it is drawn (the notes'
§3) — though the scene keeps one per bot for now, which on this path only costs the
extra mesh copies and their load time.

The routing rules are pinned by `crates/harness/tests/skinning.rs` (17 checks): the
stub reports `rl.GPU_SKINNING` as a flag, so a case can drive each side of the branch,
and the fallback, without a GL context.

### 7c. The sky as two passes: the celestial bodies behind the clouds

M2b draws the sun and the moon as spheres on the light's own line, and the sky
shader marched its cloud slab *over* them, so a cloud that drifted across the sun
left the sun painted on the cloud. The fix is layering rather than a second march:
the sky shader gained a layer uniform, and the frame draws the air (gradient,
cirrus, glow) first, then the two bodies and the sun's glare, then the clouds alone
-- premultiplied light and the transmittance it leaves, blended
ONE / ONE-MINUS-SRC-ALPHA, which is what "in front of" has to mean for a layer that
attenuates what it covers rather than covering it with sky again. One march, and the
bodies end up under the weather.

The split is what a phase breakdown can see: `sky2d` is now the air pass and
`sky_clouds` the cloud one. Single pass against the split, the same build otherwise,
the protocol of §1 (7 bots, `--no-mods`, `perf on`, 240-frame windows, dry):

| phase | one pass | two passes |
| --- | ---: | ---: |
| `sky2d` (the air, or the whole sky) | 0.33-0.40 | 0.26-0.29 |
| `sky_clouds` (the march) | -- | 0.14-0.15 |
| **sky, together** | **0.33-0.40** | **0.40-0.44** |
| fps | 59-60 | 59-61 |

**~+0.04 ms**: a quarter of a percent of a 16.6 ms frame, and inside the spread the
single pass shows across windows on its own (0.33-0.40), so an fps reading cannot
resolve it either way. The §3 table predates the split -- read its `sky2d` row as the
whole sky.

`crates/harness/tests/celestial.rs` pins what the numbers cannot: which draws land
between the two passes, that the ground lands after them, the premultiplied blend,
and the single-pass fallback, driven by taking the blend mode away from the stub.

## 8. Caveats

- One machine, one scene, one spot in the meadow, vsync on. The numbers are a
  CPU-budget decomposition, not a GPU profile.
- Phase times are the scene's own view: submission plus synchronous work. GPU
  time would appear in `boundary`, and `boundary` is 0.07 ms.
- Weather-dependent phases (`rain_upd`, `rain2d`, cloud state) vary by design;
  the windows quoted here are dry ones, and the runs are seeded so they line up.
- The micro-probe's absolute magnitudes include interpreter overhead (§4); use
  it for the comparison, not the absolute cost of a call. §4b is the reason: the
  probe's own loops are interpreted.
- **Every phase carries a ~0.03 ms measurement floor** (≈1.1 ms of the reported
  sum across ~36 phases), measured with `tune explosions.enabled 0` (§5b). Small
  phases are mostly floor; read the dry table's deltas, not its level.
- **The rain phases only exist when it rains.** `rain_upd` and `rain2d` are 0.02–0.12
  in a dry window and 0.08/0.62 in a held downpour (`weather rain`). Quote the
  weather with any rain number — the natural timeline moves between the two.
- **A kernel’s cost depends on how it is called (§4b).** The same global-free body
  measures ~9 µs/call in a burst and ~226 µs/call once per frame. Any conclusion
  from a single call pattern must be repeated in the other before it is trusted;
  the four-run shape table in §4b was stable, the absolute per-call figure was not.
- The `collide` and `tufts` rewrites were validated with the scene harness
  (`cargo test -p harness --test scene_logic -- --ignored`, 158 checks), which
  asserts the collision invariants and that the grass field is derived rather than
  stored.
- **The engine comparison in §3/§6 is between builds, not between revisions.**
  The same source built two ways differs by 13–29% on native dispatch; treat any
  single-revision comparison as provisional until the build is stabilised.
- `perf on` itself costs two `rl.getTime()` calls per mark (~36 marks/frame);
  it is a measurement overhead of the same order as one crossing per mark.

## Appendix A — raw windows

New engine (`8a4209fa`), `perf on` windows in order (three shown at the start of
the run, then the steady state):

```text
[...] clouds_upd 1.28 collide 0.81 shadow_grass 0.87 tufts 4.20 bots 5.40 mods_draw3d 1.11 cubes/frame 368 fps 48
[...] clouds_upd 1.27 collide 0.80 shadow_grass 0.86 tufts 4.17 bots 5.37 mods_draw3d 1.13 cubes/frame 364 fps 47
[...] clouds_upd 1.20 collide 0.81 shadow_grass 0.89 tufts 4.12 bots 5.43 mods_draw3d 1.12 cubes/frame 371 fps 45
```

Old engine (`2dba2c5e`), same protocol:

```text
[...] clouds_upd 0.99 collide 0.60 shadow_grass 0.63 tufts 3.48 bots 5.37 mods_draw3d 0.81 cubes/frame 369 fps 57
[...] clouds_upd 1.02 collide 0.60 shadow_grass 0.63 tufts 3.47 bots 5.37 mods_draw3d 0.81 cubes/frame 369 fps 57
[...] clouds_upd 0.98 collide 0.59 shadow_grass 0.62 tufts 3.47 bots 5.37 mods_draw3d 0.81 cubes/frame 369 fps 57
```

Probes, three consecutive each:

```text
old  {"callNs":3130.86,"propNs":5639.07,"jsNs":3244.21,"arithNs":648.43,"fps":53}
old  {"callNs":3137.59,"propNs":5552.95,"jsNs":3192.19,"arithNs":768.51,"fps":53}
old  {"callNs":3183.88,"propNs":5603.14,"jsNs":3225.85,"arithNs":698.78,"fps":53}
new  {"callNs":3603.81,"propNs":7713.00,"jsNs":3941.80,"arithNs":675.56,"fps":54}
new  {"callNs":4140.84,"propNs":6151.41,"jsNs":3679.09,"arithNs":676.07,"fps":54}
new  {"callNs":3418.88,"propNs":6934.52,"jsNs":4339.37,"arithNs":646.99,"fps":55}
```

Fps measurements (80 s runs, `frame … fps` log lines):

```text
main, old engine, no M19     56 62 58 58 58 61 62 61 59 59 59 60 61 60 59 59 58
M19 scene, old engine        60 57 61 61 61 61 61 61 60 61 60 61 60 61 59 56 55
M19 scene, new engine        53 50 49 50 50 52 54 53 51 55 56 56 49 48 48 50
```

This session’s stages, `perf on` for 64 s (7 bots, 4 mods), before and after each
rewrite — first and last window of each run, to show the spread:

```text
before  [...] collide 0.50 tufts 2.88 shadow_grass 0.53 bots 5.46 mods_upd 0.72 cubes/frame 381 fps 59
before  [...] collide 0.49 tufts 2.87 shadow_grass 0.53 bots 5.49 mods_upd 0.69 cubes/frame 380 fps 59
after   [...] collide 0.22 tufts 1.78 shadow_grass 0.36 bots 5.48 mods_upd 0.70 cubes/frame 381 fps 60
after   [...] collide 0.22 tufts 1.75 shadow_grass 0.35 bots 5.47 mods_upd 0.79 cubes/frame 375 fps 60
birds   [...] collide 0.22 tufts 1.76 shadow_grass 0.35 bots 5.54 mods_upd 0.51 mods_draw3d 0.37 cubes/frame 372 fps 59
birds   [...] collide 0.22 tufts 1.76 shadow_grass 0.36 bots 5.53 mods_upd 0.53 mods_draw3d 0.36 cubes/frame 366 fps 59
birds2  [...] collide 0.21 tufts 1.77 shadow_grass 0.28 bots 5.45 mods_upd 0.53 mods_draw3d 0.31 cubes/frame 347 fps 60
birds2  [...] collide 0.21 tufts 1.77 shadow_grass 0.28 bots 5.45 mods_upd 0.47 mods_draw3d 0.31 cubes/frame 347 fps 60
```

The held downpour (`weather rain` re-issued every 6 s, so `rain: 1` throughout),
before the rain kernel and after it. The two runs are not the same drop count —
`rain2d` is the control:

```text
before (natural rain)  [...] rain_upd 0.95 rain2d 0.61
before (natural rain)  [...] rain_upd 0.89 rain2d 0.44
after  (held, rain 1)  [...] rain_upd 0.08 rain2d 0.62
after  (held, rain 1)  [...] rain_upd 0.08 rain2d 0.64
rejected precompute    [...] rain_upd 0.08 rain2d 1.50
```

The `birds` runs also sanity-check the flock, since the change was supposed to be
behaviour-neutral: `birds` reported all five flight states in use across the runs
(`{"idle":1,"fly":3,"perch":1,"land":1}` then
`{"fly":2,"takeoff":1,"walk":1,"idle":2}`), with `near`/`far` of 3.5–9.1 and
15.3–23.7 m from whichever anchor the flock had picked — the same ranges as before
the change.

The full shape table from §4b, one run verbatim (`jitprobe` and
`jitprobe-globals` from `mods/jitprobe`, which is a measurement fixture and not
part of the game):

```text
jitprobe N=200000 (10 ns/iter = compiled, 150+ = interpreter)
arith                  9.5 ns/iter
outer-read            13.3 ns/iter
outer-chain           18.1 ns/iter
global-read         2885.3 ns/iter
call-outer            56.3 ns/iter
call-param            13.8 ns/iter
sqrt-global         3286.1 ns/iter
pow-half              35.4 ns/iter
continue              25.5 ns/iter
if-else               21.6 ns/iter
nested-7              34.4 ns/iter
collide-current     4983.3 ns/iter
collide-leaf        4148.3 ns/iter
jitprobe-globals N=200000
outer-fn-call         17.9 ns/iter
global-fn-call      3030.2 ns/iter
global-value        3051.1 ns/iter
```

The next run of the same binary put `arith` at 15.4 and `nested-7` at 31.2 — the
ranges in §4b are the envelope of four runs, and the *grouping* was identical in
all four.

## Appendix B — the collector's share (a baseline for the GC work)

The engine collects at loop back edges: a backward `Step::Jump` and the fused
`FastLoopHead` (`runtime/src/ir.rs`), and `gc_safepoint` in compiled loops
(`jit/src/jit.rs`), each call `Agent::maybe_collect` once the allocation budget is
crossed (`crux/src/heap.rs`, `ALLOC_BUDGET = 1024`); `agent.rs` collects when the
live heap has doubled since the last one, and the collection itself
(`agent.rs::collect_garbage` → `Heap::collect_with_stack`) is a stop-the-world
mark-sweep with a conservative native-stack scan. A generational nursery is being
built for that; this is the baseline it should be measured against, and the protocol
to re-measure it with.

**Why the phase table cannot see it.** A collection is one long frame, so it is
1/240th of a window's average, and it lands in whichever phase the loop was in —
this session saw the same stall attributed to `mods_upd` (144 ms), `hud` (169),
`sky2d` (54) and `boundary` (653). Hence `worst`/`slow`/`slowms` (§2).

**Protocol.** The release client, mods on (7 bots, five mods), `setting fullscreen
off`, `perf on`, 240-frame windows. Eight forced chains four seconds apart, so
craters, effects and flung goats accumulate, then 26 s quiet:

```text
( echo "setting fullscreen off"; sleep 8; echo "perf on"; sleep 16;
  echo "fatguy boom mine"; sleep 4;      # ×8, four seconds apart
  sleep 26 ) | ./target/release/goats.exe
```

**Baseline, two runs of that protocol** (~72 s of `perf on` each, on a machine that
was also running an engine build):

| run | windows | `slow` | `slowms` | `worst` |
| --- | --- | --- | --- | --- |
| 1 | 18 | 81 | 5880 ms | 701 ms |
| 2 | 20 | 38 | 2380 ms | 363 ms |

Read that spread as the floor of what this machine can resolve: 2.4–5.9 s of stalled
time in 72 s, a 2.5× spread between runs of *identical* code. Both runs agree on the
shape: a burst around load, then clusters of stalls as the episodes accumulate, with
fps dipping to 23–50 in the windows that carry them.

**Two caveats that matter more than the numbers.** A later pair of runs measured
*every* phase ~1.6× higher — `food` 0.12 → 0.16, `audio` 0.24 → 0.49, `weather`
0.28 → 0.42 — including phases no scene change can reach: that is contention, not a
result (another build was running here). Re-measure on a quiet machine, three runs,
and compare `slow`/`slowms` — the GC's own footprint — rather than `fps`. And check
`df`: this session also hit a full system drive (`rustc-LLVM ERROR: IO failure on
output stream`), which is its own source of multi-hundred-ms stalls.

**What the scene did about its own share while this was being written** (nothing
below needs the engine's GC to be different):

- A bang used to rebuild the whole 96 m heightfield mesh — 2401 vertices, ~30 µs
each in the interpreter — for 150–650 ms, growing with the crater count. It now hands
the mesh only the box the ground changed in (`world.js`, `terrainPatches`;
`explosions.js`, `terrainDirtyAt`): 5–15 ms, and over the same 100 s chain run the
frames over 100 ms went 12 → 0 and the worst frame 650 → 82 ms. The grid's arrays are
kept and its indices are built once; re-uploading the *same* arrays measured 0.2 ms
against 13 ms for freshly allocated ones.
- A full rebuild still costs ~72 ms — the anchor moving 24 units of travel, or a
blast flinging the player across one — which is the interpreter's price for 2401
vertices. Expect it in `worst` on a run where the player is flung.
- The mods' per-frame API queries were allocating: `bump()` returned a fresh object
per candidate (up to nine a frame), and `contact()` asked `player.state()` twice and
`bots.list()` twice (the latter is a fresh array of fresh handles every call). The
fatguy asks once each now and writes its contact into module scratch
(`mods/fatguy/mod.js`). On this machine the change sits under the noise floor above.

**What to compare once the nursery lands.** `slow` and `slowms` for this protocol
(they are the collector's footprint rather than the scene's) and `worst`. If it does
its job the clusters go and `worst` falls to the scene's own high-water mark —
currently the ~72 ms anchor rebuild, which is the number the scene should then be
held to.

### The nursery landed, and it is measured (engine `58b52dd`)

The engine grew a generational nursery (`58b52dd`, "feat: add a generational nursery
collector": an O(young) minor, in-place promotion, a young-restricted stack scan and
a remembered set, with the minor paced by the young cohort and the major by retained
set growth). The lock moved to it, and the same protocol was re-run.

The end-to-end numbers are ambiguous on this machine — three runs gave `slow` 59 /
110 / 77 and `slowms` 3544 / 3786 / 2835 ms against the baseline's 81 / 5880 and
38 / 2380 — because a cross-session comparison here carries the contention above
(×1.6 on every phase) on top of the change. What is *not* ambiguous is the engine's
own per-collection telemetry, which the client now turns on with `--gc-trace`
(`crates/goats/src/main.rs`, through the embedding context's own `set_gc_trace` —
`slag` stays the only engine entrypoint the client names): 92 s of the same
protocol, 1126 collections:

| level | n | median pause | p95 | max | young (median) |
| --- | --- | --- | --- | --- | --- |
| minor | 1108 | **3.24 ms** | 3.87 ms | 6.23 ms | 8606 |
| major | 18 | 3.59 ms | 5.46 ms | 5.46 ms | — |

Total pause 3614 ms in ~92 s, and **no collection over 6.3 ms**. The baseline's
failures were single stalls of 50–670 ms in `perf`'s windows, which is what the old
full mark-sweep cost; there is nothing of that size left in the collector. Two
consequences:

- **Pause no longer tracks the retained set**, which is what the commit claimed and
  what the numbers show: a minor sweeps ~8.6k young boxes for ~3 ms whether the
  world is a minute or ten minutes old.
- **The stutter that remains is not the collector.** `perf` still reports 59–110
  frames over 30 ms per run, one of them 894 ms, and a collection cannot exceed
  6.3 ms. The scene's own high-water mark is the ~72 ms anchor rebuild (a step, or a
  blast flinging the player across one); everything else of that size is the
  machine (a full disk was measured in this same session, and an engine build ran
  beside these runs). Those are the next two things to chase, and the discipline is
  the same: `slow`/`slowms` for the frame, `--gc-trace` to exonerate the collector.

The allocation rate the nursery is eating is worth recording too: ~8.6k young boxes a
minor, 12 minors a second — **~100k allocations a second** from the scene. That is why
the mod-side allocation diet below measured under the noise: the fatguy's per-frame
scratch is ~1% of it.

### The minor's own cuts, measured (engine `de980d4`)

Eight commits landed after the nursery: the minor's unread passes and its duplicated
function roots (`73c55a9`), a closure's environment tied to its box and try-block
envs elided (`1536367`), retired lexical slots reused and reclaimed (`a3485f6`,
`ca9782d`, `16650e1`, `1a48b91`), a try frame pushed and popped in machine code
(`7a18ef1`), and the derived read caches dropped before a mark (`de980d4`). The lock
moved to `de980d4` and the same protocol ran twice — on a quiet machine this time,
which the stable phases say (`food` 0.12, `audio` 0.20, against the ×1.6 contended
pair above), so these two runs are comparable to each other and to the nursery's:

| | `58b52dd` (nursery) | `de980d4` run 1 | run 2 |
| --- | --- | --- | --- |
| minor, median | 3.24 ms | **1.40 ms** | **1.45 ms** |
| minor, p95 | 3.87 ms | 1.89 ms | 1.89 ms |
| minor, max | 6.23 ms | 3.40 ms | 3.24 ms |
| majors, n | 18 | 11 | 11 |
| major, median / max | 3.59 / 5.46 ms | 3.56 / 6.02 ms | 2.85 / 5.95 ms |
| collection time per second | 39 ms | **18.8 ms** | **18.4 ms** |
| young per minor (median) | 8606 | 8510 | 8695 |
| minors a second | 12.2 | 13.2 | 12.6 |
| `perf` `slow` / `slowms` | 59–110 / 2835–3786 ms | **27 / 1034 ms** | **20 / 785 ms** |
| `perf` `worst` | 894 ms | **90 ms** | **94 ms** |

Read together: the minor is ~2.3× cheaper and the collector's share of the wall
clock is ~2.1× smaller, at the *same* cohort size — young per minor did not move, so
the cuts took cost out of the pass rather than out of what it collects. Majors fell
by a third, which is the same statement one level up (the retained set grows more
slowly, so the trigger fires less often).

**The high-water mark has moved off the collector**, which is what the baseline
asked for. `worst` is now 90–94 ms against the nursery's 894 ms — and that 90 ms is
the scene's own business: the ~72 ms anchor rebuild (a step, or a blast flinging the
player across one) plus this machine's jitter. `slow`/`slowms` fell by ~3.5× on the
same protocol, so what is left has the shape of that rebuild rather than of a
collection. The next thing to chase is therefore scene-side, and it is now the only
thing of its size in the frame.

Two things did *not* move, and they are the record's own next leads: young per minor
(8.5–8.7k) and the allocation rate it implies — ~110k allocations a second from the
scene's own code, unchanged by the slot-reuse work, because that work reuses
*runtime* slots rather than the boxes the scene's own objects and strings make.
`--gc-trace` reports it; the nursery is simply eating it.

### The anchor rebuild, and what a crater costs (scene-side)

The nursery section above names the anchor rebuild as the frame's remaining high-water
mark — "the ~72 ms anchor rebuild (a step, or a blast flinging the player across one)".
It was four times that, and the missing term is the craters: `terrainHeight` scans the
crater list, a full-field rebuild calls it 2401 times (one per vertex), and the list is
capped at 24 (`TUNING.explosions.crater.max`).

A temporary `terrainprobe` verb timed one full-field build piece by piece on a settled
client, second pass of each phase, craters at the cap. ms for 2401 vertices:

| phase | 0 craters | 24 craters | 24, after |
| --- | --- | --- | --- |
| `terrainBuild` (the real thing, upload included) | 61.9 | **721.4** | **36.2** |
| the height pass (`terrainHeightRow`) | 42.7 | **739.1** | **9.4** |
| `terrainHeight` over the grid (the readers' path) | 43.0 | 752.8 | 463.5 |
| the crater term alone (`craterDipAt`) | 30.8 | **713.2** | 458.0 |
| the noise (`terrainShape`) | 19.2 | 20.4 | 18.7 |
| the bowl's arithmetic and `Math.sqrt` | 13.4 | 11.2 | 11.2 |
| the vertex pass (`terrainVertex`) | 28.8 | 29.9 | 36.5 |
| a plain store loop of the same size (the floor) | 25.0 | 25.4 | 23.7 |

So the hitch was a 721 ms frame at the cap, 682 ms of which was the crater scan: 11.8 us
a crater per vertex, which at ~15 operations an iteration is ~0.8 us per *operation*. The
engine interprets a loop that reads a global array and reaches through an object per
crater, and that is the whole of the number.

Three scene-side changes:

1. **The crater term is stamped, not scanned.** A crater reaches `r * 1.45` metres —
   about two cells of the 2 m grid — so it can only move the handful of vertices inside
   its own box. `terrainStampCraters` walks each crater's box and adds `craterDipOne` to
   `T_H`, instead of asking all 2401 vertices about all 24 craters: 57600 iterations
   become ~250 vertex visits. `terrainHeight` split into `terrainBaseHeight` plus the
   crater term, so the row pass writes the base and the stamp adds to it. The heights are
   the same numbers — all 2401 were compared against a fresh scan at the cap and matched
   exactly.
2. **The crater count is hoisted** in `craterDipAt`, the readers' path: re-reading
   `CRATERS.length` once per crater per call was 31% of the function (713.2 → 490.9 ms,
   one run, both shapes side by side).
3. **A vertex may not be stamped twice.** The stamp *adds* where the row pass *assigns*,
   and `terrainPatchRect` widens each patch by a cell so two patches two metres apart can
   share one, so every (build, crater) pass carries a marker in `T_STAMP` and steps over a
   cell it has already had.

At the frame, on the same client with 24 craters live and the debris gone:

| | `perf` |
| --- | --- |
| settled | `worst` 19–21, `slow` 0, `slowms` 0, 60 fps |
| a step rebuild, forced with `pos` | `worst 65.1`, `slow 1`, `slowms 65.1`, 49 fps |

Rejected, and worth the record: flattening the crater list into packed number arrays was
*slower* — 876.0 ms against 713.2 for the shipped object list (934.4 in a second run).
Six globals read per iteration against one cost more than the object fields they save.
What is expensive here is the global binding (~3.9 us inside an interpreted loop), not
the field.

What is left: the vertex pass, 2401 vertices × 11 array stores against a plain store loop
of the same size at ~24 ms, so it is at the interpreter's floor. These edits do not touch
it — the 29.9 → 36.5 spread in that row is this machine's run-to-run noise (see §8), not
a regression -- and it is now crater-count independent: 36.2 ms at the cap against 28.0 ms
with no craters at all. ~~The readers are the next lever: `craterDipAt` is still ~190 us a
call at the cap, and a bucket index would let a point query test the craters near it
rather than all of them.~~ **Done** -- the bucket index landed with the water's rectangle
work, and the whole of what a crater costs a frame is in *What a crater costs in the frame*
below. Below that, a step stops costing 30 ms only by not rebuilding
the field for it -- keeping the mesh in local coordinates and moving it, so a step
computes one band instead of 2401 vertices.

`terrainprobe` was temporary and is not in the tree; the numbers above are its output.

### The anchor step: a band, not a field (scene-side)

The sentence above was the lead, and this is what landed. The anchor snaps to 32 and
every grid's cell size divides it, so the new grid is the old one shifted by whole
cells. The overlapping vertices describe the same world points, so their heights and
attributes are copied and only the strip the shift exposed is sampled -- ~1900 field
calls instead of ~7200. The shift is **in place**: this engine's collector does not
record a write to a global slot, so reassigning a module-level array binding to a fresh
array is a `write-barrier miss` panic, and in-place also costs one less allocation.

Two details the correctness depends on:

* **A move on both axes exposes two strips, not their bounding box.** The dirty set is
  an L: the columns the x shift uncovered (all rows) plus the rows the z shift uncovered
  (all columns). Using the box would rewrite most of the grid; using only the corner
  leaves the rest stale.
* **A moved world point may change edge rule.** A vertex that was on the outer edge (or
a hole rim) and is now interior was shaded with the fixed-step edge slope, and one that
moved onto an edge with the grid's own difference. The rule is `outer(i) or outer(j) or
(rim(i) and hole(j)) or (rim(j) and hole(i))`, so per-axis bit tables answer it for a
whole row; the scan compares each copied vertex's old and new rule and rewrites the few
that differ. `observations.rs`'s `an_incremental_step_is_the_same_ground_as_a_full_rebuild`
walks a diagonal, a negative step and both, then forces the full path and compares all
nineteen arrays -- the step is bit-identical.

Release client, 8 `perf` windows of 240 frames with the goat flying to the mountains:

| | before | after |
| --- | --- | --- |
| `terrain_upd` per step (field, attributes, water, upload) | ~10-14 ms | ~5 ms |
| worst frame over the flight | 200-431 ms | 100 ms |
| `slow` frames per 240 | 3-15 | 1-4 |

The Godot port had the same problem with a bigger multiplier, and it had no JIT to soften
it: one `build()` was 90 ms, 54 of which was 7203 `Terrain.base_height` calls at ~7.5 us
a point. It now shifts and rewrites a band (8-12 ms) **and** samples the field in Rust
(`crates/godot/src/terrain.rs`: a 2401-point grid in 0.4 ms, and the browser build links
the same sampler). `godot/tools/bench_build.gd` measures the step, the diagonal step and
a full resample; `godot/tools/bench_terrain.gd` measures the ground's share of a drawn
frame, which was never the problem -- 0.2-0.3 ms at 1280x720 on a 4090, i.e. under 5%
of the frame.

What is left of a step is the attribute pass (one material noise and one normal per new
vertex), the seam strips, and the water's own full-window bake -- the water still moves
its whole window, because its bake is world-anchored and its index list is cut once for
the grid. Those are the next leads if a browser step is still audible.

### The allocation rate: what the mods read (scene-side)

The collector's section above leaves one number open -- the ~8.5k young boxes a minor,
which is the scene's own allocation rate. It is **61.7k boxes a second** before this
work, and **the two mods are ~60% of it**.

**Protocol, and a pitfall.** `--gc-trace` prints a line per collection. A window is 10 s
of settle and then 24 s, bracketed by two console commands (`ping` answers `ok pong`, so
the trace lines between the two replies are exactly the window, and `state` either side
gives the frame count). The rate is `minors/s x young per minor`, both read from the
window. The pitfall: **a window that follows a config-changing command in the same run
collapses** -- `mod disable` or `setting shadow 0` between windows left the next one with
1 minor in 1363 frames, where the same configuration alone gives ~100. One configuration
per process, applied before the settle, is the only shape that reproduced. (The first
version of this measurement summed `stack_words`, because the last field of a trace line
is not `young`; the numbers here are the corrected ones, and the pre-fix 61.7k agrees with
the 61.8k this appendix recorded before the work started -- which is the check that the
protocol is right.)

| configuration | minors/s | young/minor | boxes/s |
| --- | --- | --- | --- |
| before this work (both mods, herd 7) | 7.08 | 8708 | **61.7k** |
| after (both mods, herd 7) | 4.42 | 8521 | **37.6k** |
| mods disabled | 2.96 | 8411 | **24.9k** |
| mods disabled, `herd.count 0` | 1.04 | 8645 | **8.6k** |

The two mods cost 36.8k a second before and 12.7k after, **-65%**. The scene's own frame
is now the majority: within that 24.9k the **herd is 16.3k** -- the bots' update and draw
-- and 8.6k is everything else the scene does with no mods and no herd at all.

`goats.bots.list()` was the price of admission. With the fix reverted, ten extra calls a
frame (600 a second) took the rate from 6.25 to 13.75 minors/s, so **~105 boxes a call**
for a seven-bot herd. A handle is an object and four closures around a bot, and a closure
that captures a value costs its function, its environment *and* the captured cell: the
closures are ~12 of the 14 boxes a bot, not 4 of 5 as reading the source suggests. The
earlier note in this appendix that "the fatguy's per-frame scratch is ~1% of it" was right
about the scratch and wrong about the mod -- what a mod *reads* is the cost, and
`list`/`get`/`state` are what both mods read every frame.

The changes, in minors/s as measured, against the ~8.5k young a minor:

| change | minors/s | boxes/s | what |
| --- | --- | --- | --- |
| -- | 7.08 | 61.7k | |
| `perchTarget` asks `bots.get` for the one bot it sits on | 6.96 | 60.7k | it asked `list()` -- ~105 boxes -- to index one element, every frame, for every perched bird. Small, because few birds are on a bot at once |
| the flock's pose maths stops allocating | 6.25 | 54.7k | `bodyQuat` built five objects (three axes, two multiplies) and the two wings ten more: 16 a bird a frame. Turning the draw off entirely measured the path at 9.2k of the then-rate, so the quaternions were most of it; they now write into scratch (`qAxisInto`/`qMulInto`/`qRotInto`/`qAxisAngleInto`/`bodyQuatInto`) |
| the herd handles are pooled | 4.25 | 37.1k | one handle per bot, refreshed per read, and the array is the scene's (`APIv1.md` §4.8). `list()` costs nothing after the first read, and its three callers a frame stop paying |
| the flock's entity rows are pooled | 4.42 | 37.6k | 13 boxes a call -- *under* this protocol's resolution (the runs agree to ~3%); kept as the same waste, not as a measured win |

**61.7k -> 37.6k boxes a second, -39%**, and the mods' own share down 65%.

What is left, in the order it is worth chasing: the **herd's 16.3k** (the bots' update and
draw, not yet separated -- that is the next bisect); the mods' remaining 12.7k; and the
8.6k of everything else, which is the scene's own frame with no mods and no herd.

Two caveats, both about the idle goat: the flock anchors to the *herd* when the player is
not moving, so the birds' `updateHome` reads the herd every frame here and would
early-return in play, and a stationary goat also keeps birds perched on bots (the `get`
path) rather than on the player. Every comparison above is inside this one protocol.

### What the herd's collision pass costs, and the engine finding under it

The herd's 16.3k a second was `resolveGoatCollisions` -- one call a frame, the two
relaxation passes of `collidePairs`. Measured at herd 7 with the mods disabled (floor
2.96 minors/s = 24.9k), one configuration per process:

| | minors/s | boxes/s |
| --- | --- | --- |
| floor | 2.96 | 24.9k |
| `resolveGoatCollisions()` not called | 1.62 | 13.5k |
| the same function with `b.spec.scale` replaced by a constant | 3.00 | 25.2k |
| the same function with one relaxation pass instead of two | 2.33 | 19.5k |

The pass was **11.4k boxes a second -- 30% of the scene's whole rate -- for 56
pair-iterations a frame**, and the cost is linear in the iterations and nothing else:
replacing the only nested read in the loop with a constant changed nothing (3.00 against
2.96), and halving the passes halved the cost. ~3.4 boxes an iteration for a body of
about nine operations.

That is not a scene-side allocation. It is the interpreter: **an interpreted loop body
allocates on the order of a box per few operations**, whatever those operations are. The
notes above already say the engine interprets these loops (~730 ns an operation against
~50 compiled, §4b/§7); what this adds is that the same interpreted work *is* the
allocation rate, so the two hunts are one hunt. It is worth handing to the engine side
as its own finding.

The action, measured:

| change | minors/s | boxes/s |
| --- | --- | --- |
| before | 2.96 (mods off) / 4.42 (both mods) | 24.9k / 37.6k |
| the second relaxation pass runs only when the first moved something | 2.38 / 3.79 | 19.9k / **32.2k** |

The pass exists because "shoving a bot off the player can push it into another bot", so a
pass that moved nothing cannot have made a chain -- a chain still settles in the frame it
was made in, and the quiet frame skips half the work. The `collide` phase drops with it,
0.27 -> 0.15 ms.

Two negative results worth keeping:

- **The flock's separation is free.** `separateFlock` is the same O(N^2) shape (15 pairs a
  frame at `COUNT = 6`) and turning it off measured 3.88 minors/s against 3.79, inside
  the noise. Its body mostly `continue`s on the airborne filter, which is the same
  finding from the other side: the *operations* are charged, not the loop.
- **A spatial grid would be the wrong fix here.** The pair loop is n + n(n-1)/2
  iterations a pass (28 at seven, 210 at twenty); a grid needs an insert and a 3x3 query
  per unit, so at least ~9 cell reads each, i.e. ~10n iterations (70 at seven, 200 at
  twenty). It breaks even around twenty units and loses below that -- and the herd is
  clamped to ten. So the quadratic *shape* is bounded by a cap, and the fix that pays is
  the relaxation count; the grid is the shape to reach for if a cap rises, and that
  crossover is the number to check first.

### What the engine actually allocates for, and what is left

An earlier version of this section said ~0.36 boxes an interpreted operation and blamed
interpreter overhead for the scene's remaining rate. **That was wrong.** The tool that
settled it is kept in the tree: `perf loop <kind> <n>` arms one loop of `n` iterations a
*frame* (goat.js), so a single run can be read off both clocks -- `perf loop` replies ns
per iteration, and `--gc-trace` gives boxes per iteration. One variant per process, 200
iterations a frame, sound muted, the usual 24 s window (`bench.sh` drives the sweep):

| body (one operation an iteration) | boxes/s | ns/iteration |
| --- | --- | --- |
| `none` (unarmed) | 32777 | -- |
| `arith` (locals) | 32857 | 47.7 |
| `arithinline` (the same body in the large driver) | 32890 | **17.4** |
| `global` (a global binding read) | 32463 | 71.9 |
| `field` (an object property read) | 32908 | 78.5 |
| `fieldset` (an object property write) | 32543 | 91.9 |
| `index` (an array element read) | 32282 | 97.5 |
| `sqrt` (`Math.sqrt`) | 32850 | 82.5 |
| `call` (a small JS call) | 32162 | 97.7 |
| `mapget` (a `Map.get`) | 32901 | 174.8 |
| `maphas` (a `Map.has`) | 32520 | 179.4 |
| `mapset` (a `Map.set` on an existing key) | 32899 | 177.2 |
| `new` (one object literal) | **44311** | 172.6 |

Twelve thousand iterations a second of every one of those bodies adds **nothing** to what
the collector sweeps. Arithmetic, a global read, an object read and write, an index, a
builtin, a JS call and a Map lookup are all allocation-free, and they run at 17-98 ns an
iteration -- i.e. compiled. Only an object literal allocates, and it allocates **0.96
boxes a literal**, which is the calibration the table needed. So there is nothing in the
engine's loop, call or Map path to fix, and this scene's remaining rate is *real
objects* -- literals, closures, arrays and strings -- not interpreter overhead.

The same sweep prices the engine's operations in time, which is the other half an engine
author wants: arithmetic 48 ns, a global read 72, an object read 79, an object write 92,
an index 98, a small call 98, and a Map lookup 175-179. A Map is twice an index.

What that leaves, honestly. The herd's collision pass was 11.4k a second (measured inside
one build: `resolveGoatCollisions` not called, 24.9k -> 13.5k) and it contains no
allocation at all -- no literal, no closure, not even a builtin -- so its cost is
*indirect*: something its shoves make other code do. Of those paths, each measured inside
one build: the per-unit trap query is 2.5k (17.4k against a 19.9k floor), and the
explosion system it trips is 3.6k (21.3k against 24.9k). About 5k of the 11.4k is still
unattributed, and that is the open question this record leaves.

Two smaller corrections from the same round. `nearestTuft` builds its result object on
every improving cell instead of once, which looked like the trap query's cost -- making it
build once measured nothing at all (19.9k before and after) and was reverted rather than
kept as a tidy-up; at a 0.6 m trigger the scan is 3x3 and only a tuft inside it improves,
so that object was created at most once a call. And `tuftKey` is a *number*, not a string
(both were suspected), so the cell bookkeeping Maps allocate nothing.

### The water's mirror: the protocol, and the number this record does not have (M20e)

M20e gives the water surface a reflection in three tiers (`TUNING.water.reflection`), and
the top one is the only new *draw* M20 added: one more submission of the terrain, the player
and the herd, into a half-resolution render texture, from the camera the water table mirrors
the frame's own into. The middle tier -- the default -- adds **no draw at all**: a 49x49
texture baked from the grid the terrain already has, rebuilt with the mesh, and 24 steps of
raymarch per water pixel. So the A/B is one line of the tree, on the same client:

```
setting reflect ground     # tier 1, the default
perf                       # the phase breakdown since the last print
setting reflect mirror     # tier 2, the second submission
perf
```

What to read is the `mirror` phase, which `perfMark` now reports beside
`terrain`/`goat`/`bots`/`peers`, **and the frame total underneath it**. The phase is a
timer around the pass; the pass draws the same models the main pass draws, so the honest
number is the difference between the two frames rather than the phase alone. Three things
have to be held constant or the comparison means nothing: the **anchor** (a step rebuild is
the frame's own high-water mark and would swamp a pass), the **rain** (the mirror runs only
where there is water to reflect -- a dry field skips it by design, which is a case), and the
**resolution** (the target is half the viewport, so a different window is a different pass).
One term belongs in the difference rather than being held out: the player and the herd are
**posed twice** in a mirror frame -- once for the mirror, once for the main pass -- because
the mirror draws them lit and a pose lives in the mesh. On a CPU-skinning build that is the
deform twice as well as the draw twice, and the depth pass does not pay it (it borrows a
frame-old pose) so no existing phase shows it either.

The measurement is not here, and the gap is named rather than filled: everything in M20 was
designed and asserted on a machine with no GPU in it, and a frame cost that only exists on a
GPU is the one number that machine cannot produce. What *is* known without one, from the
harness (`water.rs`): the pass runs **exactly once a frame** while the tier asks and there is
water, the terrain is drawn **twice** in such a frame against once without it, the target is
half the viewport, and the grass and the shadow pass are not in it. When the A/B is run, the
two frame totals and their difference belong in this section.

### What a crater costs in the frame, and the two fixes that took it out (scene-side)

A play-through found this, not a benchmark: *"it starts at 60 fps, but after a few minutes and
a bunch of explosions it really drops"* -- to ~30. Two costs, both in the *ground change* a
bang makes, and both of them in code that had never been read off a clock: the water's mesh
and its bake were rebuilt **whole** for a crater's 2 m dish, and `craterDipAt` walked the
**whole** crater list for every point anyone asked about.

**The bangs were made on demand.** `mods/fatguy` is loaded by the client and its own verb
teleports it onto a mine -- `fatguy boom mine` -- so a run can dig as many holes as it likes,
one a frame apart (a burst of the command in one frame trips *one* mine: the console drains
what is pending before the frame's trigger test). 24 craters is `crater.max`, and they live
240 s, so a minute of that leaves the field at the cap: the state this section is about.

**The rebuild, before.** `terrain_upd` carries the whole rebuild, and one `pos` step in an
otherwise idle client reads:

```
perf  n=49  terrain_upd 3.72  ...  worst 199.7 slow 1 slowms 199.7
```

A **200 ms frame** -- and with craters healing (a step every ~27 s each, 24 of them) the
storm's windows read `worst 178-230`, `slow` up to 13, `slowms` up to 458 per 240-frame
window, and fps 38-45. Temporary marks inside the rebuild split it, ms in that one frame
(the printed per-frame average x 49):

| part | ms |
| --- | ---: |
| `terrainHeightRow` + `terrainStampCraters` + `terrainAttrRow` (the terrain's own) | 18 |
| the water mesh's vertex fill, 2401 vertices x 10 stores | 42 |
| the water mesh's index cut, 2304 quads | 29 |
| the bake's low/high scan | 4 |
| the bake's hex string, 2401 texels x 4 lookups and 4 concatenations | **87** |
| `makeModel`, `makeTexture`, the filter and the unload | ~1 |

So 162 of the 200 ms was the water, and 87 of it a *string* built one concatenation at a
time -- the interpreter's worst operation, ~0.8 us an operation (§5b).

**Both are now a function of the rectangles that changed.** `terrainBuildRects` already
derives a crater's dish over the couple of cells it reaches; the water now takes the same
`rects` (`waterRebuild(rects)`) and does the same: `waterHeightRow` writes one number a vertex
(the height -- `x`, `z`, the normal and the colour are the anchor's and never move for a
patch), and the index cut is skipped unless a vertex *crossed the ceiling*, which is the only
thing that can change it. `W_CEIL` is one byte a vertex, kept for exactly that question. A
rectangle that covers the grid -- which is what `terrainBuild` makes for a step -- takes the
whole-grid path, and that is the only path that writes `x`/`z`.

The bake is the same idea with one more term, and the term is the interesting one: its alpha
is `(h - lo) / range`, and `lo`/`range` are the *shader's* numbers (`waterMapB`), so a texel
already built stays valid exactly while the span does. The span is therefore **sticky** -- it
only ever widens. A crater healing back up raises the field's low end, and a span that
followed it would re-encode all 2401 texels for a step nobody can see; widening instead costs
some of the alpha's precision and nothing else, because the encode and the decode move
together. A patch then *splices* one contiguous run of the pixel string per row it touched
(`slice` + `+`, native, once per rectangle) instead of building 19 KB of hex.

What that is worth, `perf` on the same client with the field at the cap, raining, the same
protocol before and after:

| ms/frame, 24 craters, rain | before | after |
| --- | ---: | ---: |
| `terrain_upd` (the rebuild) | 3.18-3.86 | **0.01-0.02** |
| `bots` (7 skinned models) | 3.74 | 0.55 |
| `mods_draw3d` | 1.72 | 0.41 |
| `mods_upd` | 2.00 | 0.97 |
| `fx` | 1.25 | 1.66 -> **0.16** with `scorch 0` |
| `boundary` (the swap wait, so the frame's own headroom) | 0.08 | 0.09 |
| `worst` / `slow` / `slowms` | 178-230 / up to 13 / up to 458 | **23-45 / 0-1 / 0-40** |
| fps | 38-45 | **54** (57 with `scorch 0`) |

A rain-only run with no craters is 60 fps on the same build, so the craters' *total* is now
about 3 ms -- of which 1.5 is the 24 scorch quads, the fill-rate item *What the player sees* has
always named (`tune explosions.crater.scorch 0` is its bisect, and turning it off returns `fx`
to the crater-free 0.16).

**The readers, before and after.** The other half was `craterDipAt`, which `terrainHeight`
calls for every goat, every bird, every tuft and every vertex of a rebuild: a linear walk of a
capped list, ~200-450 us a call at 24, and the frame asks dozens of times. The `bots` row above
is 3.4 ms of it -- the herd's own draw reads its ground -- with the birds' two hooks and the
crater decals the rest. It is now a **bucket index** over the ground's own 2 m cells
(`explosions.js`, `craterBucketAt`): a hash rather than a keyed map, because a query this hot
may not allocate, each crater registered in every cell its reach box touches so a query reads
exactly one slot, and the `reach2` test still doing the arithmetic -- which is what makes a
collision a slower answer rather than a wrong one. The index is *rebuilt* on every change to
the set (a bang, a retirement, a mirrored radius) rather than patched in place: 24 craters over
at most nine cells each, on events rather than per frame, and a bucket that is merely rebuilt
cannot drift out of step with the list it indexes.

**Held by cases.** `a_crater_patches_the_water_and_the_bake_exactly` (`harness/tests/water.rs`)
is the one that matters: it digs in the field's lowest ground, where a dish *widens* the span
and the bake has to be whole, and in a middling spot, whose dish bottoms out inside the span
and whose lip stays under the ceiling -- the path a healing crater takes -- and after each it
compares a rolled sum of `W_VERTS`, `W_NORM`, `W_COL`, `W_IDX` and the bake's pixels against a
whole-grid rebuild of the same ground. Equal to the byte in both, and the counters
(`sceneWater().bakeWhole` / `bakeRect`) are what say the cheap path was the one taken. The
reports that make the readers honest are already in the scene: every crater case in
`scene_logic` and the golden-run comparisons read `terrainHeight`, which is the function the
index changed.

Two things were left deliberately. The index and the rect path are **not** measurements of the
*GPU* -- `rb_mesh` and `rb_bake` are `perfMark`s and they are CPU -- and the mirror tier's own
number is still the one above. And the healing steps still rebuild: a crater that heals is a
real ground change a player can see, and the fix was to make it cost the rectangle it touches
(~1 ms) rather than to make it invisible.

## Appendix C — the tuft draw loop's global write

After the `178f92f` engine pin, `tufts` was the largest phase, so `drawTufts` now splits it for
`perf on`: `tuft_setup` (shader mode and the uniform bind), `tuft_field` (hash, `EATEN`, the
height cache) and `tuft_draw` (water test and cube submissions). The shadow pass passes no
marks, so its copy of the work stays in `shadow_grass`.

Steady window (`n=240`, no slow frames) on `178f92f`, before the fix, ms/frame:

| part | ms |
| --- | ---: |
| `tuft_setup` | 0.09 |
| `tuft_field` | 0.64 |
| `tuft_draw` | 6.70 |
| `tufts` (tail: `endShaderMode`) | 0.03 |

The field is not the problem: ~625 cells of hash, `Set.has`, `Map.get` and terrain sampling cost
0.64 ms. Disabling the water check or the two `drawCube` calls in the draw loop saved 2.0 and
1.7 ms, and disabling both left 2.8 ms -- so the floor was the largest single piece, and the
ablations still had it in common: `perfCubes += ...` ran once per tuft.

Moving that write to a local accumulator and assigning `perfCubes` once after the loop takes
`tuft_draw` to **0.50 ms** and `shadow_grass` from 1.26 to 0.40, with identical geometry. The
global *reads* (`TUFT_POOL`, `waterSubmergedAt`, `rl`) are not the cost: the same loop with a
local accumulator and those reads in place still measures 0.50 ms. The write did not merely cost
its own time; with the global reads present it made the engine calls pathological. The lever is
the global write cell, not allocation.

After the change the grass path is ~1.3 ms visible plus ~0.4 ms shadow, and `boundary` grows to
~6.7 ms of a 16.7 ms budget -- the win is headroom, not fps, on this machine.

## Appendix D — the `7d975c8` baseline, and the shadow `bench.sh` was switching off

A fresh profile on engine pin `7d975c8`, the same binary flags and protocol as §1: `cargo
build --release -p goats`, windowed, vsync, sound off, `perf on` after the client settled.
Five mods are enabled now (`birds`, `example`, `fatguy`, `jitprobe`, `wasm`), so `mods_*`
rows are not directly comparable with the four-mod tables above. Weather was clear for
every window.

### The frame

Ten steady `n=240` windows, ms/frame:

| phase | ms | | phase | ms |
| --- | ---: | --- | --- | ---: |
| `food` | 0.32 | | `sky2d` | 0.33 |
| `weather` | 0.45 | | `shadow_grass` | 0.23 |
| `clouds_upd` | 0.06 | | `shadow_goat` | 0.11 |
| `rain_upd` | 0.07 | | `shadow_bots` | 0.15 |
| `audio` | 0.18 | | `shadow_tail` | 0.13 |
| `food_upd` | 0.05 | | `mirror` | 0.03 |
| `fx_upd` | 0.32 | | `stars` | 0.12 |
| `light` | 0.43 | | `sky_clouds` | 0.14 |
| `input` | 0.11 | | `clouds` | 0.00 |
| `goat_sim` | 0.42 | | `tuft_setup` | 0.06 |
| `goat_pose` | 0.06 | | `tuft_field` | 0.17 |
| `bots_ai` | 0.19 | | `tuft_draw` | 0.25 |
| `peers_upd` | 0.02 | | `tufts` | 0.02 |
| `collide` | 0.14 | | `terrain` | 0.01 |
| `portals` | 0.07 | | `goat` | 0.09 |
| `terrain_upd` | 0.02 | | `bots` | 0.40 |
| **`mods_upd`** | **1.03** | | `peers` | 0.02 |
| | | | `water` | 0.01 |
| | | | **`fx`** | **0.72** |
| | | | `mods_draw3d` | 0.39 |
| | | | `endmode3d` | 0.08 |
| | | | `rain2d` | 0.03 |
| | | | `hud` | 0.26 |
| | | | `mods_hud` | 0.04 |
| | | | `mod2d` | 0.01 |

| group | ms |
| --- | ---: |
| update | 3.94 |
| shadow | 0.62 |
| draw | 2.79 |
| rebuild (`rb_mesh` + `rb_bake`) | 0.12 |
| **phases** | **7.47** |
| `boundary` (swap wait) | 8.72 |
| total | 16.19 |
| fps | 59–60 |

**The scene is back to ~7.5 ms of a 16.7 ms budget**; `boundary` is where the rest waits, and
fps is still at vsync. The grass is no longer the shape it was in Appendix C: `tuft_field` is
0.17 against 0.64 and `tuft_draw` 0.25 against 0.50, so the whole grass path is ~0.5 ms visible
plus 0.23 in the shadow pass.

### The shadow `bench.sh` was switching off

`bench.sh` opens every run with `setting fullscreen off`. As a piped command it can be consumed
while the client is still loading, i.e. **before `makeLighting()` has built the shadow map**
(load step 5). `applySettings` handled that with

```js
if (SETTINGS.shadow === 2 && !shadowMapReady) SETTINGS.shadow = 0;
```

which writes the downgrade back into the setting. The next `applyStartupSettings()` then applied
`shadowMode = SETTINGS.shadow` and shadows stayed off for the whole session. Every `bench.sh`
window (and every hand-run `perf` that copied its protocol) therefore had **no shadow pass at
all** -- the `shadow_*` rows in the tables above simply did not exist, and the frame was ~0.62 ms
cheaper than a real one.

The fix keeps the user's choice and downgrades only the mode this build can honour right now
(`shadowModeNow()`, `menu.js`): a later push, and startup after `makeLighting`, see the map ready
and restore it. Verified by running the same protocol with the command at launch: 8 of 8 windows
now carry `shadow_grass`, `shadow_goat`, `shadow_bots` and `shadow_tail`.

### What the top phases are made of

Ablations, same protocol, shadows on, ms/frame:

| | baseline | `mod disable …fatguy` | `tune explosions.enabled 0` |
| --- | ---: | ---: | ---: |
| `mods_upd` | 1.03 | **0.54** | 1.09 |
| `mods_draw3d` | 0.39 | 0.36 | — |
| `fx` | 0.72 | 0.44 | **0.10** |
| `fx_upd` | 0.32 | 0.38 | **0.07** |

- **`mods_upd` is the largest phase and almost all of it is two mods.** Disabling `fatguy`
  removes ~0.49 ms; the remaining 0.54 is `birds` (six birds) plus the dispatch. `fatguy` is a
  single entity spending ~0.5 ms a frame, against ~0.08 ms per bird. The obvious explanation --
  that its bodies read `Math.*` as true globals and pay §4b's ~2.9 µs an iteration -- does not
  hold on this pin: see *The mod compile gate has moved* below. The cost is the work: two fresh
  objects a frame, a handle array, a water crossing and the nearest-goat/contact loops.
- **`fx` is scene state, not a steady cost.** It ran 0.22 → 0.98 over the 45 s window: `fatguy`
  and the birds keep tripping devices, each bang adds a crater (one `drawQuad3D` per crater inside
  the scorch range) and a handful of effect instances. With `explosions.enabled 0` the whole row
  is 0.10 ms, and that 0.10 is `PORTALS.draw()` -- `drawExplosions` returns before it draws
  anything. `fx_upd`'s 0.07 with the system off is mostly `updateCraters`, which keeps running on
  purpose (`enabled 0` is a bisect, not a way to leave a hole in the world).
- Everything else above the ~0.03 `perfMark` floor is a count of engine crossings or work inside
  one: `weather` 0.45, `light` 0.43 (three uniform pushes plus the shadow matrix), `goat_sim`
  0.42 (~10 key reads), `bots` 0.40 (seven model draws on the `gpu-skinning` build), `sky2d` 0.33,
  `food` 0.32, `hud` 0.26, `shadow_grass` 0.23.

### The probe on this pin

`perf probe` ×3, nanoseconds per iteration as the probe reports them:

| | run 1 | run 2 | run 3 |
| --- | ---: | ---: | ---: |
| `rl.getFPS()` (a call) | 4025 | 4079 | 3980 |
| `rl.WHITE` (a property read) | 7295 | 7322 | 7428 |
| `Math.sin(i)` | 4058 | 4229 | 4130 |
| `sink += i * 3` (same function) | 586 | 551 | 667 |
| `pureNs` (own function, no engine) | 52 | 9.6 | 9.5 |

The four engine-touching rows are the interpreter, as §4 says, and the values sit inside the
“new” column measured there; `pureNs` is unchanged at ~10 ns. **This pin did not move the
crossing cost measurably** -- the frame-level gain since `178f92f` is in the scene's own work
(above all the grass field), not in the interface.

### The mod compile gate has moved

`jitprobe` (the `mods/jitprobe` fixture; every body below is measured inside a mod), ns/iter:

| body | run 1 | run 2 |
| --- | ---: | ---: |
| `arith` (parameters only) | 9.4 | 10.8 |
| `outer-read` (wrapper-scope `const`) | 12.7 | 12.8 |
| `outer-chain` | 17.0 | 17.1 |
| **`global-read` (`Math.PI`)** | **12.4** | **13.5** |
| `call-outer` | 31.5 | 31.7 |
| `call-param` | 14.5 | 14.5 |
| `sqrt-global` (`Math.sqrt`) | 13.0 | 13.1 |
| `pow-half` (`** 0.5`) | 32.1 | 31.9 |
| `collide-current` | 3766.6 | 3634.3 |
| `collide-leaf` | 3438.0 | 3321.9 |

§4b measured a true global read inside a mod at **2.8–3 µs**; here it is **12–13 ns** -- the same
as a wrapper-scope read and one `arith` step. **The mod's env chain no longer disables the global
cell, so “a mod body that names a global is interpreted” no longer holds**, and neither does the
~2.9 µs that §4c still quotes for mods. `Math.sqrt` is now *cheaper* than `** 0.5` (13 vs 32 ns),
the reverse of §4b's table.

What has not moved is `collide-current`: 3.4–3.8 µs/iter, ~40× the corpus's compiled kernel and
~300× the `global-read` row. That is §4c's unreconciled “per-call pattern” finding, still open.

Applied to the table above: freezing `fatguy`'s `Math` members -- the fix that helped the birds on
the old pin -- measured `mods_upd` **1.03 → 0.95**, inside the 0.84–1.41 window spread, and the
reads it removes are ~100 × 12 ns, i.e. ~1 µs. It is not the cost, and the change was reverted.
Whatever the 0.49 ms is, it is the work (`player.state()`, `bots.list()`, `water.depthAt()`, the
steer and contact loops over seven bots), not the interpreter.

### The compile gate: two sibling loops

The last body above the floor that looked interpreted for no stated reason was the
collision kernel (§4c). It is interpreted, and the reason is structural. Minimal
bodies in `mods/jitprobe`, ns/iter:

| body | ns/iter |
| --- | ---: |
| one loop (`s one loop`) | 9.2 |
| one loop with a nested loop (`s nested`) | 5.6 |
| **two sequential loops (`s two loops`)** | **538.4** |

Two sibling loop regions in one body is the gate; nesting one inside the other is
fine. The ladder that was built to find this had been passing its arguments wrong:
`timeIt(fn, args, …)` calls `fn.apply(null, args)`, and the rungs were written
`timeIt(rN, [L], …)` with `L = [bots, 7, 0, 0, 1.5, 1.5]` — so the body received the
array as its `count` (`undefined`), ran no iterations, and every "fast" rung was
timing an empty call. With the arguments fixed the ladder agrees with the minimal
bodies:

| body | ns/iter |
| --- | ---: |
| `r1 flat` (one loop) | 63.4 |
| `cd nested-if` / `ce nested-if hoisted` (one loop) | 64.8 / 60.8 |
| `r2 two flat` | 2345.9 |
| `r3 pass+2 flat` | 1897.1 |
| `r5 r4 inline pair` | 3246.3 |
| `cb one-if` / `cc one-if+else-if` | 3504.6 / 3758.6 |
| `collide-current` / `collide-leaf` | 3833.3 / 3492.0 |

The two collide bodies land together, so the global reads and the `Math.sqrt` call
were never the difference — the shape was. (`pad0`–`pad16` stay at 147–174 ns
because `padN` keeps a single loop and calls the pair body, which is the shape the
fix uses.)

`bots.js`'s `collidePairs` had the same shape: one pass loop holding a player loop
and a pair loop. Splitting each loop into its own function (`collidePlayerPass`,
`collideBotPass`, driven by `collidePairs`) takes `collide` from **0.14 to 0.04
ms** — the `perfMark` floor — and leaves the harness's 193 checks unchanged. The
update group falls from 3.94 to ~3.84 ms; the sweep below takes it to 3.66.

### The sweep, and where the gate does not pay

`tools/loop_scan.py` walks the scene and the mods for blocks holding two sibling loop
headers. Twenty-four do once the `jitprobe` fixtures (two-loop on purpose) are
excluded, and most of those cannot be on the frame: load time (`makeSkyTextures`,
`buildBodyModel`, the terrain and water bakes), console-only (`consoleWrap`,
`drawConsole`), or event-time (`applyCraters`, `craterIndexRebuild`).

The gate is about *sequential* regions, not headers as such: two loops in mutually
exclusive branches compile (`s branches`, 9.4 ns), while a loop followed by a
conditional loop does not (`s loop+branch`, 690.6 ns). So the hot targets were the
bodies whose second loop sits on the frame's path:

| body | split into | phase, before → after |
| --- | --- | ---: |
| `updateExplosions` (4 loops) | `updateFuses`, `ageFx`, `trimFxTail`, `tripHerd` | `fx_upd` 0.32 → **0.22** |
| `updateFlashes` (scan + trim) | `ageFlashes`, `trimFlashes` | (inside `fx_upd`) |
| `drawExplosions` (3 loops) | `drawCraterScorch`, `drawFxPool`, `drawFxFirePass` | `fx` 0.72 → **0.50** |
| `updateBots` (two `while`s wrapping `diff`) | arithmetic normalisation | `bots_ai` 0.19 → 0.19 |
| `drawTufts` (pool `while` + draw loop) | `tuftPoolEnsure` | `tuft_draw` 0.25 → 0.25 |
| birds `angleDelta` (two `while`s) | arithmetic | `mods_upd` 1.03 → 0.97 |
| fatguy `contact` + its update callback | `contactBots`/`contactEntities`, arithmetic | (inside `mods_upd`) |

Only the effect pool moved. Both halves shrank: aging 0.10 ms, drawing 0.22. The
others did not, because their iterations are dominated by the engine calls inside
them — `drawCube` in the grass, the API reads in fatguy — so removing the
interpreter's per-step tax does not remove their cost. `tuft_draw` is ~290 cube
submissions either way.

The update group fell 3.94 → 3.66 ms and the draw group 2.79 → 2.58; the total is
unchanged at the vsync cap, so the win is headroom. The lesson is narrower than
“split every body”: a body only pays the interpreter for the steps that are not
engine calls, so it is worth splitting when that remainder is the bulk of the
phase.

### What an API call costs

`jitprobe` priced the calls a mod makes once a frame, in a burst:

| call | ns/call |
| --- | ---: |
| `goats.water.depthAt` | 1064.7 |
| `goats.player.state()` | 848.7 |
| `goats.world.terrainHeight` | **18436.9** |
| `goats.world.terrainHeight` at (100, 100) | 18415.1 |

`terrainHeight` is the outlier, and it is not the craters — a query far from any
device prices the same. It is three octaves of noise, four `hash` calls each, roughly
sixteen JS calls deep, and each call is expensive in this engine even when the body
is compiled (§4c's per-call question, still open).

That price is paid by the scene too. `drawBots` asked `terrainHeight` twice per bot
(the contact blob and the model's `y`) and `drawBotsShadow` once, so up to 21 calls a
frame. `botGroundY` now caches it once per bot per frame, keyed on `sceneFrames` so a
crater dug under a standing bot still moves it. Pricing the calls by replacing the
value with a constant measured `bots` 0.36 → 0.25 and `shadow_bots` 0.22 → 0.12; the
herd's own positions move those two rows by ±0.1 between runs, so read the pair as
~0.2 ms of terrain under the herd, halved by the cache.

`fatguy`'s own traffic is smaller than it looked. By ablation, with everything else
in place: `contact` 0.13 ms (it includes `entities.near`), the two per-frame reads
(`player.state()` + `bots.list()`) 0.04, `trip` 0.04, and `nearestGoat` below the
noise. What remains is the body itself. Its water read is now sampled at 10 Hz
(`waterClock`) instead of 60, which cuts that crossing sixfold for a timer that needs
thirty seconds of standing water.

**A warning from this round.** The first `depthAt` ablation replaced the line with
`wetFor = 0` and left the `else` dangling: the mod failed to load, `mods_upd` looked
0.4 ms cheaper, and the log was the only thing that said why. A mod that does not
load is indistinguishable from one that got fast.

### What is left

By measured cost, and all of it either mod-side or a crossing count:

| | ms | what it is |
| --- | ---: | --- |
| `mods_upd` | 1.03 | `fatguy` ~0.49 (its per-frame API reads and steer/contact loops), `birds` ~0.5 |
| `fx` | 0.72 | one quad per live crater, one billboard per effect instance, portals 0.10 |
| `tufts` + `shadow_grass` | 0.75 | ~290 cube draws across both passes |
| `weather`, `light`, `goat_sim`, `sky2d`, `food` | 0.32–0.45 each | scalar work and a handful of crossings |

The frame has ~9 ms of headroom at vsync, so none of this shows up as fps on this machine. The
largest attributable numbers are `fatguy`'s 0.49 ms and the crater/effect draw inside `fx`, and
both are scene-side work rather than a compile gate: the mod bodies are compiled on this pin
(`jitprobe`), and the effects are a count of live craters and billboards. The next lever is
reducing what is submitted or how often it is rebuilt, not hoisting global reads.

## Appendix E — the `b6471e55` pin: 155 commits, and the frame does not move

The lock moved from `883af3dd` to `b6471e5590cbd48780b130b1a92e632f9a8d6517`, 155 commits. By
subject: 43 `perf`, 26 `fix`, 45 `docs`, 20 `refactor`, 12 `feat`, 3 `test`, 3 `ci`, 3 `build`. What
is in the range, in order of what could reach this binary:

- **The JIT's optimizing tier**: a non-escaping object's mutable field replaced by a scalar
  (`7685ef95`), a loop-carried field promoted to a header phi (`e17a62d3`), a call spliced when the
  callee is declared in the body or built by it (`680c90e9`, `c1c29864`, `ed779781`), and a seam for
  the leaf read guard (`cc5f90c6`).
- **The interpreter and runtime**: the IC value cells, the IC caches, the realm, module, job and
  compiled-body tables moved into `AgentRoots`; the leaf cache turned into a `Cell` table of `Copy`
  records with a cached negative verdict (`f6b9f374`, `3bbc06fa`); `Object.keys`/`values`/`entries`
  enumerated without a per-key lookup (`b53e6d00`, `27770016`); map transitions memoized
  (`b883f9aa`); a declaration site's source texts and a per-iteration capture slot reused
  (`6dc4ef68`, `d9e8eea8`).
- **wasm**: v128 arithmetic lowered to native vector instructions, and the relaxed-SIMD ops
  (`f81bc301` … `b8a68034`). That is the browser export's win, and nothing here measures it.
- **A new engine crate, `stackprobe`**: native recursion bounded by the thread's stack instead of a
  frame count (`d08a165b`, `5d8b91b5`). `crux` gained it and `regexp` swapped `crux` for it, which is
  the whole of the `Cargo.lock` change beyond the revision itself.

Protocol as §1 and Appendix D: `cargo build --release -p goats` (the profile's one codegen unit and
thin LTO), windowed, vsync, sound off, five mods, weather offline and seeded. **Both pins were
measured on the same scene**, which is not the scene Appendix D measured — mountains and the cloud
deck, the terrain tiles and stepping, and the dry-water fix have landed since — so Appendix D's
numbers do not compare with these columns; the two columns here compare with each other.

The pin then moved one commit further, to `1f534297f179b1fbd1888500913d35c480951c63` ("fix(jit): evict
by use, and only the overflow"). That fix is measured at the end of this appendix.

Dry windows only: `mirror` reads 0.06 until the seeded weather turns wet, and at that point
`mirror`, `water` and `tuft_draw` all jump, so the wet windows are excluded (12 windows on
`883af3dd`, 13 on `b6471e55`, `n=240` each).

### The frame

| phase | `883af3dd` | `b6471e55` | | phase | `883af3dd` | `b6471e55` |
| --- | ---: | ---: | --- | --- | ---: | ---: |
| `food` | 0.36 | 0.36 | | `sky2d` | 0.30 | 0.30 |
| `weather` | 0.54 | 0.54 | | `mirror` | 0.06 | 0.06 |
| `clouds_upd` | 0.06 | 0.06 | | `stars` | 0.13 | 0.14 |
| `rain_upd` | 0.09 | 0.09 | | `sky_clouds` | 0.40 | 0.40 |
| `audio` | 0.19 | 0.19 | | `clouds` | 0.00 | 0.00 |
| `food_upd` | 0.07 | 0.07 | | `tuft_setup` | 0.13 | 0.13 |
| `fx_upd` | 0.25 | 0.25 | | `tuft_field` | 0.23 | 0.24 |
| `light` | 0.53 | 0.53 | | `tuft_draw` | 0.27 | 0.27 |
| `input` | 0.12 | 0.12 | | `tufts` | 0.02 | 0.02 |
| `goat_sim` | 0.50 | 0.50 | | `terrain` | 0.07 | 0.07 |
| `goat_pose` | 0.07 | 0.07 | | `goat` | 0.16 | 0.16 |
| `bots_ai` | 0.21 | 0.22 | | `bots` | 0.20 | 0.21 |
| `peers_upd` | 0.02 | 0.02 | | `peers` | 0.02 | 0.02 |
| `collide` | 0.05 | 0.05 | | `water` | 0.01 | 0.01 |
| `portals` | 0.07 | 0.06 | | `fx` | 0.62 | 0.60 |
| `terrain_upd` | 0.02 | 0.02 | | `mods_draw3d` | 0.24 | 0.26 |
| `mods_upd` | 1.35 | 1.36 | | `endmode3d` | 0.06 | 0.06 |
| `shadow_grass` | 0.46 | 0.46 | | `rain2d` | 0.03 | 0.04 |
| `shadow_goat` | 0.13 | 0.13 | | `fxaa` | 0.04 | 0.05 |
| `shadow_bots` | 0.29 | 0.29 | | `hud` | 0.30 | 0.30 |
| `shadow_mods` | 0.61 | 0.62 | | `mods_hud` | 0.05 | 0.05 |
| `shadow_tail` | 0.12 | 0.13 | | `mod2d` | 0.01 | 0.01 |

| group | `883af3dd` | `b6471e55` |
| --- | ---: | ---: |
| update | 4.51 | 4.51 |
| shadow | 1.61 | 1.62 |
| draw | 3.36 | 3.38 |
| rebuild (`rb_mesh` + `rb_bake`, amortised) | 0.08 | 0.08 |
| **phases** | **9.55** | **9.59** |
| `boundary` (swap wait) | 6.94 | 6.90 |
| total | 16.49 | 16.49 |
| fps | 59–60 | 59–60 |

A rebuild is a mark inside a rebuild, so it only lands in one window in four: 0.23/0.26 for `rb_mesh`
and 0.08/0.09 for `rb_bake` *in the windows that carry one*, and ~0.08 a frame amortised, which is
what the group row counts. Every other row is inside the spread a single window shows on this machine
(Appendix D's ablation table moves rows by ±0.1 between runs). `fx` 0.62 → 0.60 and `mods_draw3d`
0.24 → 0.26 are the effect pool and the mods' draw hooks, both count-dependent; `shadow_mods`
0.61 → 0.62 is the five mods' shadow pass. The draw subtotal counts `sky2d`, `mirror`, the HUD rows and
`fxaa`, which the subtotals above do not all do, so read the phase rows rather than the group totals.

**The scene has ~7 ms of headroom at vsync and the new pin does not move a millisecond of
it.** That is the headline: for this workload the 155 commits are invisible.

### The probe

`perf probe` ×3 after warm-up, nanoseconds per iteration as the probe reports it:

| loop | `883af3dd` | `b6471e55` |
| --- | ---: | ---: |
| `rl.getFPS()` (a call) | 4542 / 4495 / 4478 | 4423 / 4398 / 4427 |
| `rl.WHITE` (a property read) | 8155 / 8381 / 8339 | 8128 / 8333 / 8301 |
| `Math.sin(i)` | 4650 / 4652 / 4563 | 4489 / 4541 / 4542 |
| `sink += i * 3` (same function) | 656 / 801 / 725 | 508 / 600 / 666 |
| `pureNs` (own function, no engine) | 52 / 9.7 / 9.8 | 53 / 12.9 / 9.7 |

The crossing reads 2% cheaper and a property read 0.5%, both inside the probe's own spread (§4b, §6).
Nothing in the interface moved.

### The loop benchmark (`bench.sh`)

One process per body, 200 iterations armed a frame, the reply after the 24 s window; ns per
iteration, every sample taken (a single value means one process ran that body):

| body | `883af3dd` | `b6471e55` | Δ |
| --- | ---: | ---: | ---: |
| `arith` | 63.6 (65.2, 62.0) | 64.1 (65.7, 62.6) | +0.8% |
| `arithinline` | 21.0 (21.9, 20.0) | 21.1 (20.9, 21.3) | +0.6% |
| `global` | 105.5 | 105.3 | −0.2% |
| `field` | 112.4 (112.3, 112.9, 114.2, 110.3) | 112.0 (117.3, 109.1, 111.7, 109.7) | −0.4% |
| `fieldset` | 126.5 | 122.9 | −2.9% |
| `index` | 115.8 (117.1, 114.6) | 111.3 (112.5, 110.5, 110.8) | −3.9% |
| `sqrt` | 78.9 | 79.0 | +0.2% |
| `call` | 125.3 | 125.3 | 0 |
| `new` | **143.1** (147.0, 139.9, 141.1, 144.3) | **151.4** (152.8, 150.8, 149.7, 152.4) | **+5.8%** |

`arith` and `arithinline` are the scene's own small bodies, `global`/`field`/`fieldset`/`index`/`sqrt`
its shapes, `call` a parameter-only callee, and `new` the calibration row — one object literal is one
box, so it should be pure allocation. Only `new` and `index` separate: `new`'s four samples on the new
pin (149.7–152.8) sit entirely above the four on the old (139.9–147.0), and `index`'s do the reverse
(110.5–112.5 over three samples, against 114.6–117.1 over two). Everything else, including two
repeats of `field` on each pin, is inside the ±5–9% that two samples of one pin show against each
other.

A 6% cost on object-literal creation is consistent with the range's own additions to the creation
path — a per-site closure source, a memoized map-transition lookup, certification of methods and
accessors on a literal — and it does not show up in the frame, where `mods_upd` (the row that
allocates) is flat. Worth re-checking on the engine's own corpus rather than here.

### The `jitprobe` corpus

Two consecutive `jitprobe` commands per process, ns/iter, every body inside a mod. Read the two
columns at the same position: a second probe in the same process drifts, by a few per cent on most
rows and by 35–47% on `player.state()` here:

| body | `883af3dd` run 1 / 2 | `b6471e55` run 1 / 2 |
| --- | ---: | ---: |
| `arith` (parameters only) | 9.4 / 9.8 | 9.1 / 10.2 |
| `outer-read` (wrapper-scope `const`) | 12.8 / 13.3 | 12.3 / 12.5 |
| `outer-chain` | 17.5 / 21.6 | 17.3 / 18.8 |
| `global-read` (`Math.PI`) | 12.6 / 12.5 | 12.8 / 12.9 |
| `call-outer` | 33.4 / 32.6 | 33.0 / 33.5 |
| `call-param` | 15.7 / 14.7 | 15.3 / 15.4 |
| `sqrt-global` | 14.0 / 14.0 | 13.7 / 14.2 |
| `pow-half` (`** 0.5`) | 32.5 / 32.4 | 33.1 / 33.6 |
| `s one loop` | 9.3 / 9.3 | 9.2 / 9.3 |
| `s two loops` | 543.0 / 678.2 | 494.7 / 588.9 |
| `s loop+branch` | 550.0 / 591.5 | 520.2 / 499.9 |
| `collide-current` | 3994 / 4356 | 3890 / 4018 |
| `collide-leaf` | 3689 / 4012 | 3596 / 3640 |
| `water.depthAt` | 1204 / 1250 | 1201 / 1193 |
| `player.state()` | **1879 / 2770** | **1486 / 1999** |
| `terrainHeight 0,0` | 23036 / 24166 | 23268 / 23745 |
| `r1 flat` (one loop, compiled) | 60.5 / 62.6 | **66.2 / 70.0** |
| `r2 two flat` | 2657 / 2313 | 2753 / 2142 |
| `r5 r4 inline pair` | 3751 / 4011 | 3683 / 3662 |
| `pad0` / `pad16` | 164 / 140, 180 / 177 | 154 / 136, 170 / 168 |

What survives the drift, because both positions agree:

- **`player.state()` is 21–28% cheaper** (1879 → 1486 and 2770 → 1999), and it is the one API call
  whose body builds a fresh object per call — which is what scalar replacement and the phi promotion
  are for. `water.depthAt` and `terrainHeight`, which return a number, are flat.
- **The interpreter-bound bodies are 5–13% cheaper**: `s two loops` 543/678 → 495/589,
  `s loop+branch` 550/592 → 520/500, `collide-leaf` 3689/4012 → 3596/3640, `collide-current`
  3994/4356 → 3890/4018, and the `r5`–`r8` ladder rungs. This is the IC and `AgentRoots` work; it is
  real but it is the part of a frame that the scene has already moved out of (see §5b).
- **`r1 flat` is 9–12% dearer** (60.5/62.6 → 66.2/70.0) — the compiled single-loop body, the same
  direction as the `new` row above.
- **The compile gate is unchanged**: `global-read` 12.6/12.5 → 12.8/12.9 ns, one `arith` step, so
  mods still compile their global reads (Appendix D's finding holds), and `s two loops` is still the
  gate at ~500–590 ns whether it is measured there or here.

### What it means

- **This pin is a wash on this game.** The frame is the same to the millisecond, the probe is the
  same, the scene's loop bodies are the same, and the two differences that are outside the noise
  point in opposite directions: literal creation +6%, `player.state()` −25%.
- **The parts of the range that matter for shipping are not in this frame.** The wasm SIMD lowering
  is the browser export's; the `stackprobe` dependency bounds native recursion, which §4c's
  per-call question and the `terrainHeight` 23 µs row would notice only if it changed the depth a
  body can recurse to.
- **The scene side is where the headroom still is** (Appendix D's *What is left*): a 16.7 ms frame
  with ~7 ms of headroom means the engine's remaining interface cost — a batched submission path,
  a batched key read — is the only engine lever that would show up as fps here.

### The cache fix, measured (`1f534297`)

`1f534297` is one commit on top of the pin above: the JIT body cache's eviction was ordered by a
clock that only advanced on a *compile* (so "least recently used" was "least recently compiled") and
removed half the cache at the cap, and the fix evicts only the overflow, by a per-body use count. The
failure it describes is a mass eviction taking the startup bodies, which then re-earn the compile
threshold while the frame runs at 40–45 fps. Two checks, both from the client:

- **The body set never reaches the cap.** The engine's census (printed by `dump_refusal_census`, which
  only the engine's CLI calls: the `slag` facade re-exports no JIT counter, so a local checkout with
  one line added to `jit_cache_drop` produced these numbers, and the line is not in the pin) over 8
  `fatguy boom mine` bangs four seconds apart: **358 bodies compiled, `jit evicted` 0**, in 3225
  frames. The pre-fix pin compiled **360** in 3232 frames — if the mass eviction had ever run, that
  number would be above the body set, because every evicted body recompiles. Against a cap of 1024
  (`EVICT_TO_ENTRIES` 512, on both pins) nothing is within a factor of three of the cache filling, so
  neither the eviction policy nor `SLAG_JIT_CACHE_CAP=4096` can move this frame, and the 4096 run
  measured the same as the default: `worst` 35–51 ms, `slow` 0–3 per 240, fps 59–60.
- **The drop did not reproduce.** Eight bangs with a `perf` print every second, so the window is one
  second and a 0.4 s fall to 40 fps would read ~52 fps: 58–60 fps in every window on both pins,
  `worst` 41–51 ms after warm-up, `slow` 0–5 per 240 frames. The one large frame in either run was
  warm-up, not a bang (388 ms on the pre-fix pin, 17–51 ms on the fixed one, one sample each).

What the census did show is `jit deopts` at **134 events a frame**, identical on both pins (431,520 in
3225 frames; 432,892 in 3232). That counter is bumped where a compiled leaf body's guard fails and the
rest of the body finishes interpreted (`runtime/src/ir.rs`), which is the per-call shape §4c left
open — `collide-current` at 3.6–4.0 µs a call, ~40× the corpus's compiled kernel. It is the number
the next instrument should carry, not the cache.

## Appendix F — the `master` line: a 30% build lottery, and the smi fix that ended it

`2669b9a1` is 110 commits of register-lane and call-path work (the same-stack call, smi Numbers, the
`Object.keys` cache, the leaf-env lane), `d1df5e2c` adds four correctness fixes and brings the
body-cache fix as `0475fd0e`, and `509eef06` removes inline smi Numbers again. None is a descendant of
`1f534297` (the merge base is `8bc1f77b`), master dropped `dump_refusal_census`, and the facade grew
`slag::jit_stats()` at `d703d187` — which is what the verdict columns below read, through the client's
`jit-report` feature and `SLAG_JIT_REPORT`.

### A 30% "regression" that was the build

Measured as a `git` dependency, which is how the manifest ships, the master line looked 1.5× slower:
13.60–13.92 ms of phases against 10.34–10.70 for `1f534297`, and `boundary` 2.5 against ~6. One
experiment settles it — the **same commit** (`d703d187`) built twice in one session, once as a `path`
dependency and once as a `git` dependency on the local repository (`file:///…/slag`), with
`Cargo.lock` otherwise identical:

| `d703d187`, one source | phases | `boundary` | probe call | corpus `arith` | compiled / refused |
| --- | ---: | ---: | ---: | ---: | --- |
| `path` | **10.64** | 5.78 | 4.61 µs | 11.8 | 357 / 4 |
| `git` | **14.06** | 2.35 | 6.94 µs | 11.8 | 357 / 4 |

Same verdicts, identical generated code, and every path that enters native code ~1.5× dearer in the
`git` build. That is §6's signature — and §6's remedy, `codegen-units = 1` with `lto = "thin"`, is set
in this manifest already and no longer suppresses it.

### The lottery is layout, and alignment pins it

Both pins, `git` dependency, sixteen windows each:

| build | `1f534297` | `d1df5e2c` |
| --- | ---: | ---: |
| `lto = "thin"` (shipped) | 10.57 | 13.60–13.92 |
| `lto = "fat"` | 10.30 | 14.09 |
| `-C llvm-args=-align-all-functions=5` | 10.92 | **10.73** |

Fat LTO is live — the image goes 52.1 → 49.0 MB — and moves neither pin, so it is not optimisation
amount (it also costs a ~5 m 45 s build). Alignment does pin it: the pair lands 0.19 ms apart instead
of 3.3, which is the property a pin comparison needs. But it is a stabiliser, not a win — the fast draw
pays 3% for it — and the mechanism it names is the final layout, which is the shape the engine's own
manifest warns about ("the interpreter's dispatch loop is a single 100 KB function").

### The fix: inline smi Numbers

`509eef06` (`perf(crux,jit): stop producing inline smi Numbers`) as a `git` dependency, thin LTO,
**no flags at all**, is back in the good pin's band:

| | `1f534297` | `d1df5e2c` | `509eef06` |
| --- | ---: | ---: | ---: |
| phases (`git`, no flags) | 10.34–10.70 | 13.60–13.92 | **10.22 / 10.56** |
| `boundary` | 5.8–6.5 | 2.5 | 5.9–6.2 |
| probe: a call / a property read | 4.47–4.85 / 8.49–8.81 µs | 6.0–7.2 / 10.7–12.0 | **4.39–4.59 / 8.27–8.45** |
| corpus `arith` | 10.1 | 11.8 | **9.9** |
| corpus `call-outer` | 32.6 | 22.1 | **19.7** |
| `compiled` / `refused` | 374 / **202** | 357 / 4 | 367–371 / **4** |
| `evicted` / `deopted` | 0 / 555,335 | 0 / 557,387 | 0 / 522k–556k |

Three things fall out of that table:

- **The frame regression was smi.** Unflagged, `509eef06` is equal to the best pin ever measured here
  (10.22–10.56 against 10.34–10.70) with `boundary` restored to ~6 ms; the alignment flag is not
  needed, and shipping it would cost the good draw 3%.
- **So was the generated-code cost.** The 17% on `arith`, `s one loop`, `continue` and `if-else` was
  all inline smi, not the register lane: they are 9.9, 9.9, 14.3 and 14.9 again.
- **The wins survive.** Refusals stay at 4 against 202 — 50× fewer bodies interpreted — and the call
  lane ends up 40% cheaper than the old pin (`call-outer` 32.6 → 19.7 ns/iter, and it was 22.1 on
  `d1df5e2c`, so the smi removal helped it further).

One provenance note on the corpus columns: the `1f534297`/`d1df5e2c` pair above is path-built (both
sides controlled); the `509eef06` column is a `git` build. The corpus does not move with provenance —
`arith` read 11.8 in both builds of `d703d187` — which is what makes that column comparable.

### What this cost, and the rules it leaves

- **Before attributing a frame delta to an engine rev, build the same rev two ways.** A 30% artifact is
  larger than anything this file has measured, and it looks exactly like a regression: same phases up,
  same `boundary` down, same "every native path is slower".
- **A pin comparison must hold provenance fixed.** Both sides of every comparison that survives in this
  appendix were built the same way; the two that were not are labelled, and its one cross-provenance
  reading (path `d1df5e2c` 10.64 against `git` `1f534297` 10.57) should be treated as indicative only.
- **Measure on a quiet machine.** At 94% CPU load (`powershell` reported it mid-session) the *same*
  `509eef06` binary read 11.5–12.7 ms; at 4% it read 10.22 and 10.56. A 1 ms swing is the size of the
  thing being measured.
- **The phase table cannot see a verdict, and the cache policy never runs here.** 202 bodies refused
  versus 4 is invisible in the frame, and `evicted` is 0 on every pin — ~360 bodies against a cap of
  1024 — so the eviction policy is not this game's cost.

## Appendix G — the spliced lexical-global fix (`0ed9df89`)

`0ed9df89` is one commit on top of `ad552a91`, and it is the only pin move here that changes a
*result* rather than a speed. The inline-record win Appendix F measured was real, but it was
miscompiling the scene: the frame was faster because a spliced `terrainHeight` returned 0 and the
herd was drawn at `y = 0`. `the_observations_cover_the_run` (the bots-on-the-terrain check) caught
it; `9fee0baf` passes it.

### The bug

The optimizing tier rewrites a callee's env-resolved `IdentLoad` to the env-independent `GlobalLoad`
once `Callee::globals_unshadowed` proves the names resolve at the global environment. But
`load_global_value`, the helper behind `GlobalLoad`, resolved through `global_reference`, which
builds a reference on the global *object*. A top-level `let`/`const` lives in the global
**declarative** record, not on the object, so the spliced read returned `undefined`; the scene's
`terrainHeight` is `if (!TERRAIN_MESH_OK) return 0`, so every bot's ground came back 0.

The standalone repro (now `opt_tier_spliced_lexical_global_branch_matches_the_interpreter` in
Slag's `crates/jit`) is a callee with that early return behind a top-level `const`, spliced into a
one-loop caller: default **22.533** against the interpreter's **310.8**; `SLAG_INLINE=0`,
`SLAG_OPT=0` and `SLAG_INLINE_RECORD=0` pass. (`SLAG_TIER_GATE=0` fails too; on the goats scene it
is the terrain grid's `TypeError: Cannot set properties of null` rather than the herd.) The same
test with the flag as a `var` passes — the trigger is the **lexical** binding, not the branch.

### The fix

`load_global_value` now resolves the name at the **global environment record** (object or
declarative) and warms the JIT cell the way `load_ident` does: an object binding records its
property slot, a declarative binding its binding index (load-only, invalidated by the global env's
generation bump). The inliner's rewrite is unchanged, so the splice — and the win — stay.

### The frame

Interleaved, release, git dependency, thin LTO/1 CU, dry 48 s windows, 240-frame windows:

| build | phases ms r1 / r2 | `boundary` r1 / r2 | fps |
| --- | ---: | ---: | ---: |
| `9fee0baf` | 15.90 / 15.46 | 1.18 / 1.23 | 59 |
| `ad552a91` (miscompiled) | 11.61 / 11.65 | 5.04 / 5.11 | 59–60 |
| **`0ed9df89`** | **11.12 / 10.20** | 5.61 / 6.18 | 59 |

Old against fixed is the pair to read: both draw the herd on the terrain. `ad552a91`'s bots are at
`y = 0`, so its scene diverges (and a comparison including it is indicative only). The groups move
together: `update` 8.2–8.6 → 5.3–5.7 ms, `shadow` 2.2–2.4 → 1.6–1.7, `draw` 4.86 → 3.4–3.6. This
session's machine read the old pin ~1.5 ms slower than the pair in Appendix F (15.5–15.9 against
~14.0), so the absolute level is not comparable across sessions; the interleaved direction is. The
frame is at vsync throughout — the win is headroom, not fps.

### What it leaves

- **A spliced read is exact only if the helper reads what the callee's env reads.** `GlobalLoad`
  means "the global identifier", not "a global-object property"; a top-level `let`/`const` is the
  case that separates them. The standalone test is the gate.
- **The inline-record win is now correct.** `0ed9df89` keeps the ~2 ms the splice bought and the
  herd stands on the terrain.
