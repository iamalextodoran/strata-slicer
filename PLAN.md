# Strata Slicer: the plan

**The AI-driven slicer for Mac.** Drop in a model and say what it's for. Strata works out the orientation, supports,
placement and settings, shows you why, and you approve the print. Every control is still there when you want it.

Status: M0 and M1 are done. M2 to M6 are built and tested, except for live sessions with Claude Code and Codex (M2), two of the three
real prints on the Ender-3 V2 (M3), runs of the AI test set with real AI apps (M4), a week of real use instead of Kiri (M5), and
someone else installing it and printing (M6). 0.6.0, 0.7.0 (M7), 0.7.1, 0.7.2, 0.7.3, 0.8.0 (M8a and most of M8b), 0.8.1 (the welcome), 0.8.2 (the installer window), 0.9.0 (SD cards and sending to printers), 0.10.0 (calibration, cutting and layers that follow the shape), 0.11.0 (tutorials, the Monitor and nozzles per head), 0.12.0 (heads and exact painting for AIs, heads from 3MF files), 0.13.0 (export for another slicer, exact places to cut), 0.13.1 (printer safety, clear warnings, no OpenSSL), 0.13.2 (says why a model on its tip can't be sliced), 0.13.3 (shows the printer's acceleration limit, a clearer update check), 0.13.4 (follows Apple's Mac guidelines), 0.13.5 (a simpler About, rounder corners) and 0.14.0 (several plates, sliced and saved together), 0.15.0 (project files), 0.16.0 (seam and support painting, STEP files, profiles as files, G-code to look at, and shapes), 0.17.0 (AI tools that reach what the buttons do) are out on GitHub; M8 hasn't been printed yet. The chat
hasn't talked to the real API yet. Sending and the Monitor have only been tried with pretend print servers. Last updated 2026-12-24.

## 1. What we decided

| Topic | Decision |
|---|---|
| Platform | macOS only, direct download, no App Store |
| Main idea | AI-driven. Any AI app can drive it through a local MCP server |
| Price and license | Free and open source (AGPL-3.0), maybe donations later |
| Engine | OrcaSlicer's, behind an adapter so it can be swapped |
| Look | Custom, carried over from the Kiri fork. Not native macOS styling |
| First printer | Ender-3 V2, 220 × 220 × 180 mm. More printers later |
| Updates | Same way as Loadie and the Kiri fork: a public releases repository |

**Not in scope:** CNC, laser, resin, belt printers, Windows, Linux, a web version. (Sending over the network was on this list until OctoPrint, Moonraker and PrusaLink were added in 0.9.0.)

## 2. The AI-driven part

### What it feels like

1. You drop `bracket.stl` and tell your AI: *"This holds a shelf, make it strong, I don't care how it looks."*
2. The AI asks Strata to analyze the part and gets ranked setups back, with real numbers for each.
3. Strata shows a **setup card**: orientation, supports, the settings that change, time, filament, cost and the reason.
4. You press **Use this**, change something, or ask for another option. One ⌘Z undoes the whole setup.
5. You save the G-code to the SD card with one click, or send it to the printer.

### Strata does the geometry, the AI does the judgment

Language models are good at understanding what you want and poor at 3D geometry. If the AI has to guess rotation angles,
it will be as painful as doing it by hand. So Strata does the measuring and the AI chooses.

| Strata calculates | The AI decides |
|---|---|
| Overhangs, bed contact, thin walls, tipping risk, fit on the bed | What matters for this part: strength, looks, speed or fit |
| Best orientations, scored | Which trade-off matches what you asked for |
| Time, filament, cost and support amount, from real slices | How to explain it, and what to ask you |
| Whether the print passes the safety checks | What to try next when it doesn't |

The same calculations power a **Prepare** button, so Strata is useful with no AI connected, offline and for free.

### The tools the AI gets

The Kiri fork has 40 tools, one for nearly every button. Strata gets 17 that work at the level of a task.
Fewer tools means less for the AI to get wrong, especially smaller models.

| Tool | What it does |
|---|---|
| `get_workspace` | Printer, profile, models, problems, and whether the slice is current |
| `look` | A picture from any angle, of the models or the sliced preview |
| `add_models` | Opens STL, 3MF, OBJ or STEP files, or adds a simple shape |
| `analyze_models` | Overhangs, bed contact, thin walls, stability, size |
| `suggest_setups` | Takes a goal, returns ranked setups with reasons |
| `compare_setups` | Slices 2–4 setups in the background without touching the bed, returns the numbers side by side |
| `apply_setup` | Uses one, as a single undo step |
| `edit_models` | Move, rotate, scale, lay on a face, copy, remove, arrange, support blockers |
| `find_settings` / `change_settings` | Every setting, searchable, also per model or layer range |
| `manage_profiles` / `manage_printers` | Switch, save, copy, reset |
| `manage_plates` | Lists, opens, adds, copies, names, orders and deletes plates, moves models between them, and spreads what doesn't fit |
| `slice` / `cancel` | Starts or stops a slice |
| `check_print` | Pre-flight check: pass, warnings, or blocked, with reasons |
| `save_gcode` | Writes the file |
| `undo` | Undo and redo |

### Works with any AI

The server sticks to the MCP basics every client supports.

- **stdio first.** A small `strata-mcp` program inside the app talks to the running app over a private Unix socket. This is
  the kind of server AI apps commonly run locally.
- **Local HTTP second, off by default.** Streamable HTTP on `127.0.0.1` only, with an access token and Origin checks, for
  apps that prefer an address.
- **Old and new protocol versions.** MCP dropped its opening handshake in the 2026-07-28 revision. The official Swift SDK 1.0
  serves both the new and the older versions, so we use that and pin its version.
- **Tools only.** Nothing important depends on optional or deprecated features (sampling, roots, logging, tasks).
- **Plain inputs.** Flat JSON schemas, units in the names (`layer_height_mm`), clear errors that say what to do next.
- **Text always, pictures as a bonus.** Every image comes with the same facts in words, for AIs that can't see.
- **No long waits.** `slice` answers within about 20 s: finished, or "still running", and `get_workspace` has the progress. AI apps
  give up on slow tools at different times.

| AI app | How it connects |
|---|---|
| Claude Code, Claude desktop | stdio |
| Codex, and the ChatGPT desktop app's shared MCP settings | stdio |
| Other MCP apps (editors, local models) | stdio or local HTTP |
| ChatGPT in the browser | **Not directly.** It only reaches servers over public HTTPS or OpenAI's tunnel, and custom servers are listed for Business and Enterprise/Edu plans |

Still to confirm on a real install (neither Codex nor ChatGPT is on the Mac M2 was built on): whether ordinary chats in the ChatGPT desktop app can use local servers, or only its
Codex side. OpenAI's pages aren't clear on this. **Until it's tested, don't advertise "works with ChatGPT" without saying which app.**

A **Connect an AI** screen has the copy-paste command or config for each app, plus a Test button.

### Proving it works

"Works with any AI" and "AI-driven" are claims, so we test them.

- **Test set:** about 20 models with known good answers (bracket, figurine, phone stand, thin vase, part that needs no
  supports, part that can't fit).
- **Scored on:** does it print, support material used, number of tool calls, and did it respect the request.
- **Run on:** at least Claude, an OpenAI model, and one small local model. Before every release that touches the tools.
- **Baseline to beat:** the Prepare button with no AI. If an AI doesn't beat it, fix the tools.

### Limits that the AI can't change

- AI control is off until you switch it on, and only you can.
- An orange frame shows while an AI is working, with a Stop button.
- Nozzle above 300 °C or bed above 120 °C is refused, in settings, in printer G-code and in the saved file.
- It can't overwrite files, profiles or printers unless you agree in Strata's own window, and it can't save an outdated slice at all.
- It can't send anything to a printer.
- File names and text inside model files are passed on as data, never as instructions.

### Later: AI inside the app

Built in M7: a chat panel in Strata itself, on the user's own Anthropic API key (kept in the Keychain). It runs the same
tools as the MCP, in the same process, through the same gate, so every limit below holds for it too. Apple's on-device model
is still an option for later.

### What Strata refuses to save

Since 23 December 2026, after a check of every printer's numbers and G-code:

- More heat than the printer or the global limits allow, also in Klipper's named commands, with line numbers or with spaces.
- Moves before homing, into the bed, above the top, or more than 10 mm past the bed. Up to 10 mm is a warning: skirts do that.
- A nozzle, bed or chamber that's still heating at the end.

What a printer's own macros do can't be seen: one with START or HOME in its name counts as homing, one with END or OFF as turning the
heaters off. The Creator 5 Pro homes by itself (`homesItself`). `SafetyTests` reads the real engine's G-code without this check.

**Still open:** the K1 and the Creator 5 Pro run Klipper, which ignores the way acceleration is written now, so they keep their own.
There are no warnings yet for abrasive filaments, enclosures, or filaments that want very different beds.

## 3. The full stack

| Part | Choice | License |
|---|---|---|
| App | Swift 6, SwiftUI with custom-drawn controls, AppKit for mouse and trackpad | |
| 3D view and preview | Our own Metal renderer | |
| Engine | OrcaSlicer 2.5.2, pinned, built without its UI | AGPL-3.0 |
| Engine adapter | C++17 (what Orca uses), in a separate process | |
| MCP | Official Swift SDK 1.0 | Apache-2.0 / MIT |
| Opening STL, 3MF and OBJ | Our own readers, no library needed | |
| Opening STEP | The engine's reader, in a process of its own (`strata-engine read-cad`) | |
| Mesh cuts | Our own, in Swift | |
| Mesh repair | Manifold | Apache-2.0 |
| Lighter display models | meshoptimizer | MIT |
| Icons | Lucide | ISC |
| Saved data | Profiles and printers as JSON, projects as 3MF | |
| Updates | Our own updater, ported from Loadie | |
| Builds | Xcode and Swift packages for the app, CMake for the engine | |
| Tests | Swift Testing, G-code comparisons, speed checks | |

Apple silicon, macOS 26 or later.

## 4. How it fits together

```text
   You ──► Buttons, shortcuts ─┐
                               ├─► Commands ──► Workspace (models, settings, undo)
Any AI ──► strata-mcp ─────────┘       │                 │
                                       │                 └─► Metal 3D view
                                       ▼
                              SlicingEngine (our interface)
                               ├─ Orca adapter     separate process
                               ├─ Fake engine      tests
                               └─ Strata engine    maybe later
```

**One command layer.** Every action is a command with inputs, a result, an undo step and a description. Buttons and the AI
call the same ones, so the AI can never fall behind the UI. A test fails if a command is missing from either side.

### The engine interface

```swift
protocol SlicingEngine: Sendable {
    func capabilities() async throws -> EngineCapabilities   // which settings and features it supports
    func validate(_ job: SliceJob) async throws -> [PrintWarning]
    func slice(_ job: SliceJob) -> AsyncThrowingStream<SliceEvent, Error>   // progress, warnings, result
    func cancel(_ id: SliceJob.ID) async
}
```

- **In:** meshes, positions, support blockers, layer ranges, pauses, printer, and Strata's own settings.
- **Out:** G-code, toolpaths in our format, time per layer, filament, warnings.

Rules that keep the swap realistic:

1. Only the adapter knows Orca exists. No Orca types, setting names or files anywhere else. `tools/check-engine-boundary.sh` enforces it.
2. Settings use our names and units. The adapter translates them.
3. If an engine lacks a feature, its setting hides itself.
4. Orientation, arranging, analysis, overhang colors, pre-flight checks and costs are ours, not the engine's.
5. The fake engine is written before the Orca adapter, and every engine must pass the same contract tests.

Swapping would be easy for the app. Writing the new engine would still be a big job, and profiles would need retuning.

### Why a separate process

- A crash in the engine doesn't take the app down.
- Cancel asks nicely first (Orca has a cancel flag), then ends the process after 200 ms.
- It stays running for a while so small changes re-slice faster (Orca keeps finished steps), then exits to free its memory.
- `compare_setups` can slice in the background. At most two at once, since a big slice can use over 1 GB.

Messages are small JSON over pipes. Meshes and toolpaths go through shared memory so nothing big gets copied around.

### The preview

Kiri feels slow because toolpaths become heavy 3D geometry in JavaScript. Strata keeps one compact record per point, 24 bytes:

| Position | Width, height | Type, flags, tool, fan | Speed, flow |
|---|---|---|---|
| 12 bytes | 4 bytes | 4 bytes | 4 bytes |

- 1 million points is 24 MB, shared with the GPU without a copy.
- Each line is a flat strip shaded to look like a round tube, so it costs 2 triangles.
- Scrubbing layers only changes which range is drawn. Nothing is rebuilt.
- Changing colors (type, speed, flow, fan, layer time) only changes a shader setting.
- Frames are drawn only when something changes, so an idle window uses no GPU.

## 5. Speed targets

Measured on the M1 Pro (16 GB) on 2026-12-20. Settings were similar, not identical.

| Test | Kiri fork | Orca command line | Strata target |
|---|---|---|---|
| Textured column, 320k triangles, 0.12 mm | 4.8–7.8 s | 1.4 s | 1.6 s |
| Mushroom, tree supports, 0.2 mm | about 10 s | 3.1 s | 3.5 s |
| Memory while slicing (mushroom) | 2.5 GB | 1.2 GB | 1.3 GB, freed afterwards |
| Memory with an empty bed | 1.27 GB | not measured | under 300 MB |
| Open the app | not measured | not measured | under 1 s |
| Slice finished to preview visible | 1–2 s | not measured | under 0.2 s |
| Pan, rotate and scrub layers | not measured | not measured | 60 fps minimum, aiming for 120 |
| Cancel | not measured | not measured | under 0.2 s |

Kiri times include building the preview and G-code. The speed checks run on every change, and getting more than 10 % slower fails.

## 6. Settings

Simple mode shows about 8: profile, layer height, strength (walls and infill), infill pattern, supports, build plate only,
adhesion and material. Expert mode shows the rest. Orca has nearly 900 settings. We start with about 80 of ours and add more
only when there's a reason.

| Strata | Orca |
|---|---|
| Layer height, first layer | `layer_height`, `initial_layer_print_height` |
| Walls, top and bottom layers | `wall_loops`, `top_shell_layers`, `bottom_shell_layers` |
| Infill amount and pattern | `sparse_infill_density`, `sparse_infill_pattern` |
| Supports, type, build plate only | `enable_support`, `support_type`, `support_on_build_plate_only` |
| Support gap, roof, floor | `support_top_z_distance`, `support_interface_top_layers`, `support_interface_bottom_layers` |
| Adhesion | `brim_type`, `brim_width`, `skirt_loops`, `raft_layers` |
| Thin walls | `wall_generator` (Arachne) |
| Seam, ironing | `seam_position`, `ironing_type` |
| Combing | `reduce_crossing_wall`, `max_travel_detour_distance` |

**Known gaps against the fork:** Orca's "avoid crossing walls" is close to the fork's combing, but has no exact match for
"not in skin". "Avoid printed parts" also needs checking. We compare prints in M3 before deciding whether to add anything.

Measured in M3 (12 pegs on a plate, and the mushroom): with "avoid crossing walls" on, travels cross an outer wall 244 times instead
of 1,442, and every crossing that remains retracts first. No travel slides over a top surface without retracting. So nothing is
added for now; the real prints decide.

### The Ender-3 V2 profile

Start from `grid-apps/profiles/make-ender3v2.mjs`, which was built from the printer's firmware. Its start G-code uses a plain
`G28`, and the firmware switches the bed mesh on after homing. Don't copy the stock "Creality Ender 3 v2" G-code: it has Prusa
commands and ends with a move to Z210, above the 180 mm limit.

Kiri's profiles are converted by hand. Flow factors are **not** copied, because the two engines calculate extrusion
differently. Print a flow test first.

## 7. Milestones

Each one ends with something you can use or measure.

### M0: Prove the risky parts
- Build Orca's engine on its own for Apple silicon, without its UI (`SLIC3R_GUI=OFF`, `SLIC3R_CAD=OFF`).
- Prototype the preview in Metal with 3 million points.
- **Done when:** a small test program slices both benchmark models within 10 % of Orca's command line, and the prototype holds 60 fps.
- **If it fails:** engine won't build alone → run Orca's own command-line program behind the same interface. Too slow to draw → add level
  of detail before building any UI.

**Result: passed on 20 December 2026** (M1 Pro, 16 GB). No fallback needed.

| Test | Orca command line | Our engine build |
|---|---|---|
| Column, 0.12 mm, 499 layers | 1.21–1.36 s, 619 MB | 1.21–1.23 s, 591 MB (first run 1.90 s) |
| Mushroom, 0.2 mm, tree supports, 350 layers | 2.95–3.01 s, 1.20 GB | 2.95–3.04 s, 1.18 GB |
| G-code | | same on every line except the timestamp |
| Cancel, tried at 7 moments | | stops in 1–115 ms |
| Change infill, engine still open (column / mushroom) | | 0.74 s / 1.22 s |
| Change temperature, engine still open (column / mushroom) | | 0.61 s / 1.17 s |

- Quick re-slices give the same G-code as slicing from scratch.
- The test program is 62 MB and needs nothing but macOS. Orca's files are unchanged; our own `engine/CMakeLists.txt` replaces its top level.
- Writing G-code is about half of a full slice and nearly all of a quick re-slice, so that is where to look for more speed.

| Preview, 3.5 million points, 3024 × 1964 | Frames per second |
|---|---|
| Rotate, whole print | 153 |
| From above, whole print | 148 |
| Zoomed in 6× | 165 |
| Drag the layer bar | 475 |

- Drawing every line reached only 46 fps for the whole print (the Mac was busy then). Leaving out infill and inner walls that the outside
  hides fixed it. The picture is the same for a whole print, and 0.03 % of pixels differ when it is cut open.

Not tested in M0: how the preview feels in a window, drawing straight from the engine's own points, Orca's profile files (the test
reads its settings from G-code that Orca saved), and a real print.

### M1: Interface, fake engine, command line
- Engine interface, contract tests, fake engine, Orca adapter, engine process with cancel.
- `strata slice model.stl --profile "PLA 0.2"` works in Terminal.
- **Done when:** both engines pass the same contract tests, and killing the engine mid-slice does no harm.

**Result: passed on 20 December 2026.**

- **Same rules for every engine:** the same contract tests pass on the fake engine, the fake engine as its own process, and the real one.
- **Same G-code:** going through our interface gives the same file as calling Orca directly, except the timestamp. It costs about 0.1 s.
- **Settings:** 59 of them, each with its name, unit, range and help text in one list that the app and the AI tools will share. A test
  proves that every one changes what the printer does, not just a comment in the file.
- **Killed engine, killed Strata, Ctrl-C:** no process, temporary file or half-written G-code stays behind. The next slice just works.
- **Speed with the real profiles:** column 0.12 mm in 1.6 s, mushroom with supports in 3.4–3.5 s. Both just meet their targets.

`strata slice model.stl --profile "PLA 0.2"` works, with `--set`, `--pause` and `--json`. The four profiles come from the fork's presets.

The tests caught four settings where Orca does something unexpected: the part fan stays off on slow layers, the skirt ignores the
first-layer speed, overhangs don't slow down, and extra top layers get added. The adapter handles all four.

Not done in M1: a real print, and trying the pause code (`M25`) on the printer. Support blockers and layer ranges work in the engine, but
the command line has no option for them yet.

### M2: App and AI control together
- Window, 3D view, design system, opening files, move / rotate / scale, undo.
- Command layer and `strata-mcp` from the first command. Connect an AI screen.
- **Done when:** Claude Code and Codex can each open a model, turn it and look at it, and you can undo it.

**Result: built on 20 December 2026. Two real AI sessions are still to do.**

- **Done:** an AI app opens a model, turns it and looks at it, and ⌘Z undoes it. `tools/check-app.py` proves it each time, through the
  real `strata-mcp` and the real window, with four older versions of the protocol (the official SDK also handles the 2026 one).
- **Claude Code:** its own connection check says "Connected". A real conversation isn't tested, because its sign-in had expired.
- **Codex:** not tested, because it isn't installed. The command on the Connect screen is from its documentation.
- **Limits:** AI control is off until you switch it on in the window, and no tool can do that. Orange frame, name and Stop button while an
  AI changes things. After Stop, nothing works until you allow it. Only STL, 3MF, OBJ and STEP files can be opened, and profiles imported.
- **Same actions for you and the AI:** one list of actions drives both. A new one doesn't compile until it has a button and an AI version.

| Measured on the M1 Pro | Result |
|---|---|
| Opens | 0.25 s |
| Empty bed | 62 MB, no processor use when idle |
| 320,000 triangles | opens in under 0.1 s |
| 1.28 million triangles | 119 frames per second while turning, 215 MB |
| App | 12 MB, without the engine |

Changed from the plan: our own 3MF reader instead of lib3mf. It opened about 660 files from Cura's and Orca's collections. The only ones
that failed were broken on purpose, held no surfaces, or were one OBJ file in an unusual text format.

### M3: Slice, preview, print
- Settings (Simple and Expert), profiles, printer, slicing, preview with layer bar and colors.
- Export with the printer-screen picture, time, filament and RON cost. File names like `0.2mm_15pct_gyroid`.
- **Done when:** three real prints come out right on the Ender-3 V2, and the speed targets are met.

**Result: built on 20 December 2026. One of the three real prints is done:** a 20 mm cube in PLA 0.2 on the Ender-3 V2, on
23 December 2026. It came out well and took 26:34, where Strata said 23:09. Two are still to do.

- **Done:** settings panel (Simple with 7 groups, Expert with every setting, search with /), profiles (save, save as, reset, delete or
  restore), material and printer lists, printer settings with start, end and pause G-code, Slice / Stop, preview with layer bar, a
  slider through the top layer, colors by kind of line, speed, flow, fan and layer time, hiding kinds of lines, travels, the nozzle,
  and export with the printer-screen picture, time, filament and cost in RON (prices can be changed). Arrow keys move through layers.
- **The same for an AI:** 12 tools now. It can change settings, slice, look at any layer of the slice, save G-code and manage
  profiles and printers. Replacing a file, profile or printer, or saving an outdated slice, needs a yes in Strata's window; no
  answer in a minute is a no. Over 300 °C at the nozzle or 120 °C on the bed is refused in settings, printer G-code and saved files.
- **Same G-code as the engine on its own:** the mushroom with tree supports and the reference file's settings comes out identical,
  every line end in the same place.
- **The engine ships inside the app**, with the licenses of everything built into it. The app is 63 MB.
- **End of a print:** the nozzle now lifts to `{end_z}`, 10 mm above the print but never past 180 mm. Before, a 178 mm print would
  have lifted to 188 mm.
- **File names** put the numbers first, like the fork: `0.2mm_15pct_gyroid_cube.gcode`.
- **Starting points to check:** PETG and TPU are typical values, not tested on this printer. Prices: 100 RON for a 1 kg spool,
  1.58 RON per kWh, 110 W.

| Measured on the M1 Pro | Target | Result |
|---|---|---|
| Column, 320k triangles, 0.12 mm | 1.6 s | 1.5 s (1.3 s slicing again) |
| Mushroom, tree supports, 0.2 mm | 3.5 s | 3.4–3.6 s (2.0 s slicing again) |
| Memory while slicing (mushroom) | 1.3 GB | 1.14 GB at most, freed 2 minutes later |
| Slice finished to preview visible | under 0.2 s | 25–71 ms |
| Turning the view / scrubbing layers | 60, aiming for 120 fps | 119–120 / 101–104 fps |
| Stop | under 0.2 s | at once; the engine is idle within 60 ms |
| Open the app | under 1 s | 0.9 s |
| Empty bed | under 300 MB | 80 MB |

Big prints (over 1.2 million lines) draw the 40 layers under the top in full and, further down, only what shows from outside plus
every fourth layer inside, four times as high. Tests check that the picture stays the same. Slicing a model five times in a row
leaves the app at about 290 MB, so nothing is kept that shouldn't be.

### M4: AI-driven setup
- Model analysis, orientation scoring, `suggest_setups`, `compare_setups`, setup cards, pre-flight check, Prepare button.
- The AI test set.
- **Done when:** for at least 16 of the 20 test models, one sentence to the AI gives a setup you'd print without changes.

**Result: built on 20 December 2026. No real AI app has run the test set yet; the baseline without AI has.**

- **Analysis** (`packages/Core/.../Setup/Analysis.swift`): for each model, every way it could lie (big flat faces plus the six sides,
  up to 40): what hangs past the support angle, roughly how much support that takes and how much of it would stand on the model,
  how much lies on the bed, whether the weight is over the base, the narrowest base width, slopes that show as steps, walls thinner
  than two lines, and whether it fits, turned on the bed if needed. Kept until the model or printer changes.
- **Setups:** a goal (balanced, strong, looks, fast) ranks the ways to lie and picks the settings: strong is 5 walls and 40 %
  gyroid; looks is 0.12 mm layers (0.16 above 80 mm); fast is 0.28 mm, 2 walls, 10 % lightning. Supports, tree type, brim and thin
  walls follow from the measurements. Up to three different setups, each with its reasons and what could still go wrong. Using one
  is one undo step.
- **Compare:** each setup is sliced on the side by the real engine, after the slice that's running, without touching the bed. The
  cards show the time, filament and cost; the support share is counted from the tool path.
- **Pre-flight check:** blocked (outside the bed, too tall, overlap, settings that don't go together), or warnings (hangs in the air
  with supports off, barely touches the bed, leans, thin walls, slicer warnings, not sliced or outdated), each with what to do. It's
  in the Export window and is the `check_print` tool.
- **In the window:** **Suggest** (⌘K, also in the Print menu) opens the setup cards with goal tabs. The plan called it the Prepare
  button, but Prepare is already the name of the mode, so it's Suggest.
- **For an AI:** 17 tools now. New: `analyze_models`, `suggest_setups`, `compare_setups`, `apply_setup` (more settings can go in
  the same undo step, with the same heat limits) and `check_print`. The AI sees the same cards as the user.
- **The test set** (`tests/setups/`): 20 models made by `make.py`, with the allowed answers in `answers.json` and a sentence for
  each, from a cube to a part that can't fit. `score.py` checks Suggest's first setup against them: **20 of 20 without any AI**,
  1–53 ms of analysis each. That's my own set with my own answers, so it shows the logic does what I meant; it isn't proof on real
  models. Real STLs and real prints are the next check.
- **Support estimate:** before slicing, Suggest guesses the grams of tree supports. Against 10 real slices it was within a factor of
  2 for 9 and 4 times too low for one with tall, thin trees. The ranking was always right: every setup it said needs no supports
  sliced with none. The cards and `compare_setups` show the real numbers.

| Measured on the M1 Pro | Result |
|---|---|
| Analysis, 320k-triangle column (file read included) | 0.29 s |
| Analysis, test models | 1–53 ms |
| Suggest to three cards with real numbers (mushroom) | 4.6–5.1 s |

**Not done yet:** the test set run by Claude, an OpenAI model and a small local model. No AI app is signed in on this Mac, so
those runs wait for you. The sentences are in `answers.json`. Every app check passes, the ones that need the window on screen
included (run again on 21 December with the screen unlocked). That run found one bug: after a slice, the first / didn't put the
keyboard in the settings search. Fixed.

### M5: Everything the fork does
- Support blockers, build-plate-only warning, pauses and filament changes, settings per layer range.
- Auto-arrange, overlap and bed-limit checks, merge / split / replace, simplify on import, recent files, workspace restore.
- **Done when:** you stop opening Kiri.

Result (21 December):
- **Support blockers:** B is the blocker tool. A click on a model puts a box there (10 mm, or the size in its card), a click on a
  box takes it away. They're see-through red, move with their model, and go to the engine as support blockers.
- **Build-plate-only warning:** the pre-flight check warns when supports only grow from the bed but the model hangs over itself.
  Also: blockers with supports off, and pauses or ranges above the print.
- **Pauses and filament changes:** two buttons under the preview's layer bar put one before the layer shown and slice again,
  staying on that layer. A second click takes it away. They show as marks on the bar and in the settings panel's **Partway up**
  list. The G-code is `M117` with the message, then `M125` to park and wait for the knob, or `M600` to change filament. Both are
  in the printer profile. The fork's pause G-code was M125 too; M25 doesn't park, so M125 it is.
- **Settings per layer range:** **Partway up**, under the settings. Layer height, walls, top and bottom layers, infill and its
  pattern and angle can change from one height to another. 20 ranges at most, no overlaps.
- **Follow the shape:** layers go from thin on slopes to thick on straight walls, per print or model. Orca's measure of the shape
  is used, with our own smoothing: at most 1/6 mm thicker or thinner for each mm up. Not with organic trees, or with a prime
  tower and several models; the job check says so.
- **Cut:** straight across an axis, closed with a flat face. Pegs and holes are part of that face, so no mesh addition or
  subtraction is needed. A connector only goes where its hole has a wall around it all the way down.
- **Merge, split, replace, simplify:** in the Model menu. Merge ⌘G, split ⇧⌘G (into the pieces that don't touch), replace with a
  file (keeps the place and turn), simplify (halves the triangles). All of them are one undo step, which the fork couldn't do.
- **Simplify on import:** a file over 1,000,000 triangles brings a question: simplify to 400,000? The method is Fast Quadric Mesh
  Simplification (Sven Forstmann, MIT), in Swift.
- **Recent files:** File > Open Recent, and the last five on the empty bed. Strata keeps its own copy of each, so they open even
  after the file is moved or gone. At most 20.
- **Workspace restore:** the bed, with blockers, pauses and ranges, comes back after a restart. It's saved a second after each
  change, in the background.
- **For an AI:** 19 tools now. `edit_models` gained merge, split, replace, simplify and block_supports. New: `layer_changes` and
  `recent_files`. Forgetting a recent file asks you first.

| Measured on the M1 Pro | Result |
|---|---|
| Open a ball with 1,036,800 triangles | 0.57 s |
| Simplify it to 400,000 | 2.1 s |
| Slice it after that | 1.9 s |
| Simplify 19,200 triangles (debug build) | 0.47 s |

Checks: 73 Core tests (10 new for M5, one of them an AI using every new tool), 33 engine tests (pauses and filament changes land
between the right layers), and 15 new steps in the app checks: blockers by clicking, split and merge, a pause and a filament change
from the layer bar, the G-code they make, the bed after a restart, and the simplify question. All pass.

**Not done yet:** the "done when". Only you can tell when Kiri stays closed. Settings per model are still M7.

### M6: First public release
- Updater, releases repository, website or README, licenses screen, bug report button.
- **Done when:** someone else installs it, connects their own AI and prints something, with no help from you.

Result (21 December), version 0.6.0:
- **Updater:** ported from Loadie, with the Kiri fork's checksum check. It asks GitHub once a day (or from **Check for
  Updates…**), takes only a release whose disk image GitHub lists a SHA-256 for and that downloads from the releases repository,
  checks the checksum, the size, the app id, the version and the signature (and the signer, once there's a Developer ID), and keeps
  the new app ready. An **Update** button shows in the top bar. It goes in when you quit, or with **Restart to update**, which waits
  while a slice runs. Where it can't replace itself (run from the disk image, or a folder it can't write), the disk image goes to
  Downloads. **Skip this version** is there too, and the daily check is a switch in **Settings…**. Each install is logged in
  `~/Library/Logs/Strata Slicer/update.log`.
- **Release:** `tools/dmg.sh` makes `Strata-Slicer-<version>.dmg` (27 MB, the app is 64 MB). `tools/release.sh` checks that the
  source is a clean checkout of the public source repository and both repositories are public, runs every check, builds, tags,
  publishes, then makes sure GitHub lists the same SHA-256, since the app installs nothing else. Developer ID signing and
  notarizing are there for when there's a certificate. `-n` shows what's missing and what it would publish.
- **Licenses screen:** Help > Licenses and Source Code: Strata's AGPL notice, a link to the exact source of this version, and
  the licenses of everything inside (7,300 lines). The simplifier's MIT license was missing, and is in now. `LICENSE` is the AGPL.
- **Bug report button:** Help > Report a Bug…: what happened, plus the version, macOS, chip, memory, printer, settings, models,
  AI state and the last message, shown in full before it goes. It opens a filled-in GitHub issue and copies it too. Paths are
  taken out, since they show the user's name.
- **README:** for people installing it first: install, first print, connecting an AI, keys, bug reports, license. Building it
  comes after. `tools/releases-readme.md` is the README for the releases repository.
- **Test builds** go to `build/test/`, with their own app id and no file types, so macOS never opens one for a model file.

Checks: 5 new Core tests (parsing releases and refusing drafts, prereleases, missing checksums and downloads from elsewhere;
versions; real disk images with a good checksum, a wrong one, the wrong version, the wrong app and a short download; the swap,
and putting the old one back). `tools/check-update.py` updates a copy of the app from a server on this Mac: it refuses a wrong
checksum, downloads and checks 0.6.0 → 0.6.1 in about 1 s, puts it in with Restart and on quit, and the new copy runs. The window
checks gained the bug report and licenses. All pass.

**Published:** the source is at `github.com/iamalextodoran/strata-slicer`, and 0.6.0 is a release of `strata-slicer-releases`
(28 MB disk image; GitHub's SHA-256 matches the local one). A copy set to 0.5.9 found it, downloaded and checked it in 2.9 s, and
put it in with Restart. The first release run stopped at the tests, so nothing went out until they were fixed:
- The AI connection's socket was made under `umask(0o177)`. That's for the whole process, so a folder another thread made at the
  same moment lost its permissions, and writing into it failed. The socket is now made normally and limited to this user between
  `bind` and `listen`, before anyone can connect.
- The engine cancel test sometimes canceled before the engine had the job. That's allowed, and the engine rightly stays for the
  next job, so the test now waits for the first progress.
- Found after the release: the installer's search for what still runs from the app also found itself, because `ps` shows `awk`'s
  arguments differently from how they were given. Every update waited 5 s for nothing. Fixed for the next version, and
  `check-update.py` now fails if the installer waits on anything.

**Not done yet:** someone else installing and printing (the "done when"). No Developer ID, so first-time users need the Terminal
line.

### M7: Past the fork
- Ironing, seam control, speeds and acceleration per feature, variable-width walls, lightning infill: mostly exposing what the
  engine already has.
- Per-model settings, support enforcers, playback of the print, more printers, in-app AI chat.

**Result (released as 0.7.0 on 21 December):**
- **New settings:** ironing (flow, spacing, speed), scarf seams, wipe at the seam, and acceleration for inner walls, top and
  infill (0 means the same as printing). "Thin walls" became **Varying line width**, and lightning infill is in the list.
  On the 20 mm cube with the V2's 800 mm/s² limit: plain 3242 s and 11.2 g. Ironing: 3637 s. Lightning with varying width:
  2349 s and 7.5 g. Scarf seams: 2384 extrusions that move in z, against 0. Each feature's M204 never goes past the limit.
- **Settings for one model:** "Whole print / Only <name>" next to Simple and Expert. Settings that can't differ per model
  (first layer, skirt, travel, acceleration, vase) are hidden there and refused from the AI. Undo, merge, saving the bed and
  quick reslice all keep them. Test: a second cube with 60 % infill and 0.1 mm layers gets about 3× the infill and 200 layers.
- **Support enforcers:** the support tool has Block and Add. Enforcers are green and stick to the model. With supports off,
  they're the only places supports grow: 50 to 80 % of the full support in the test.
- **Playback:** play, pause (P) and 1× to 500× under the preview, with "0:12 of 6:01:40". Times come from the engine's own
  layer times, so the end of playback matches the print time. Any other change to the layers stops it.
- **Five more printers:** Ender-3 S1, Ender-3 V3 SE, Creality K1 (Klipper macros), Original Prusa MK3S+ and MINI+. Sizes and
  limits come from the engine's profiles. The start and end G-code follow the engine's profiles, some closely (credited in the licenses). A printer can let the nozzle go a few mm past
  the bed (`beyondBed`) for purge lines. Each one slices a cube with no warnings. Not printed on any of them.
- **Chat with Claude (⌘J):** a panel on the right. Opus 5.5 by default, with Sonnet and Haiku to choose. It uses adaptive
  thinking at medium effort and the server-side fallback when Claude declines (not on Haiku, which has none). The system
  prompt and tools are cached, and busy answers are tried again. Stop leaves the conversation valid. Tests use a pretend
  Anthropic. **Not done yet:** a session against the real API. That needs your key, in the panel.

Checks: Core 85 tests, EngineKit 35, Render 18, the window checks and the update checks all pass. The engine boundary check
now skips the printers folder, so printer makers' names can go there.

### M8: Multi-material
Strata slices one material at a time, so a printer with several heads uses only the first. M8 makes all of them useful, the
Flashforge Creator 5 Pro's four heads first. The engine already handles tool changers, painted colors and prime towers, and
every preview point already carries the head it was printed with. What's missing is all on Strata's side: the job carries
one material, the adapter sets up one extruder, and the app has nowhere to pick or paint filaments. Three steps, each
released on its own.

**M8a: A filament for each part (0.8.0)**
- **Printers:** a number of heads (1 to 16) and what they are: a tool changer or, later, one nozzle with a filament switcher.
  New G-code for a head change, with `{tool}`, `{previous_tool}` and `{temp}`; offsets per head, 0 when the firmware handles
  them (the Creator 5 Pro does). The Creator 5 Pro gets 4 heads.
- **Filament slots:** the one material becomes a slot per head, each with a material and a color. They sit in a row under the
  material dropdown. A click on one changes it. With one head, nothing looks different from today.
- **A slot per model or part:** every model prints with slot 1 unless picked otherwise, and is drawn in its slot's color in
  Prepare. Keys 1 to 9 put the selected models on that slot; the objects list shows a swatch. Split a model and give its
  parts different slots. Saved with the bed, one undo step each.
- **Engine:** the job gets a list of materials and each object a slot. The adapter sets the per-head values (temperatures,
  retraction, colors), the head change G-code, and a lower standby temperature for heads that wait. Skirt, brim and supports
  print with any head that's already hot, or a chosen one. No prime tower on tool changers unless asked for.
- **Checks:** every slot that's used needs a material the printer allows; the head change G-code may only use its names.
- **Preview:** a new color mode, **Filament**, from each point's head, and the default when more than one slot is used. The
  folded colors show the slots.
- **Numbers:** time, length, grams and cost for each filament, from the engine's volume per head. The slice card gets a line
  per filament.
- **Partway up:** next to pause and filament change, **switch head** before a layer.
- **AI:** tools to set the slots and put models on them; the workspace and Suggest know about slots.
- **Tests:** a two-head contract test (the G-code changes head where it should, at each head's temperature, and the preview
  points carry the right head), slots and keys in the window checks.
- **Done when:** a model split into four parts prints on the Creator 5 Pro with each part from its own head, without purging,
  and the print time is within 10 % of the estimate.

**M8b: Painting colors with a brush (0.9.0)**
- **Paint tool:** a brush with a size, fill (spreads over faces until the angle between them is too big), color between two
  heights, and erase. It works on the selected model in Prepare. Each stroke is one undo step.
- **Painted data:** Strata's own format, a slot per triangle with finer pieces where a stroke cuts across a triangle, saved
  with the bed. The adapter turns it into the engine's painted regions. Nothing outside engine/ learns the engine's format.
- **Drawing:** painted models are drawn in their slot colors, with a brush outline under the pointer. Target: painting a
  1 million triangle model stays at 60 fps.
- **Painting supports:** the same brush paints support blockers and enforcers, which settles "Painting supports by hand".
- **AI:** geometric tools rather than freehand: "faces pointing up in red", "above 40 mm in white", "this part in slot 3".
- **Done when:** a figure painted in three colors prints on the Creator 5 Pro with clean borders between the colors.

**Built in 0.8.0 (not printed yet)**
- Heads: a filament and color per head in a row under the printer, keys 1 to 9, a swatch per model, models drawn in their
  filament's color, saved with the bed. Skirt and supports print with any head that's hot, or the one picked in the Heads
  settings. The preview's **Filament** colors are the default once a slice uses several heads; the slice card and the export
  window give grams per filament.
- Engine: one Orca extruder per head, each heated before it's needed (Flashforge's standby of 80 °C cooler, 20 s ahead), no
  ramming, no purging between separate nozzles. Orca needs a prime tower whenever more than one head prints, so there always
  is one, as a cone, in a free corner. Painted triangles go to the engine as its painted regions; nothing outside engine/ knows.
- Painting: the **Paint** tool (P) paints with a brush of any size, each stroke one undo step, and a model's own head erases.
  Painting splits triangles until they're small enough for the brush, without cracks. The AI paints a height range (cut exactly
  there), the flat face at a point, the sides that face one way, or everything, with `paint` in `edit_models`. It picks heads
  with `set_head` there, and loads and colors them with `set_head_filament`.
- 3MF files from Bambu Studio and OrcaSlicer bring the head of each part and the filament colors along.
- **Export for Another Slicer** (`save_3mf` for AIs) writes the models, heads and painting as a 3MF without any settings, because Orca
  would swap the user's printer for the one in the file. Checked with OrcaSlicer 2.5.2: `--inspect-paint` finds each painted band, and it
  slices the emblem with its own Creator 5 Pro profile.
- The Creator 5 Pro: a heated chamber, warmed with M141 and M191 for filaments that want it (ABS, ASA and PA-CF at 60 °C, at
  most 65 °C), new filaments (ABS, ASA, PA-CF, PLA High Speed), and **PLA 0.2 Fast** with Flashforge's own speeds and
  accelerations. Strata still never goes past 300 °C, though the printer allows 320 °C.
- Not built yet: switch head before a layer, fill and colors between heights in the brush, a brush outline under the pointer,
  painting supports with the brush, and offsets per head (the Creator 5 Pro's firmware handles those).
- Not done yet: the prints on the Creator 5 Pro that the "done when" lines ask for.

**M8c: One nozzle, many filaments (later)**
- For printers with a filament switcher on one nozzle (Bambu AMS, Prusa MMU): a prime tower, how much to purge between each
  pair of filaments, purging into infill or supports, and the change G-code with ramming. Only when someone with such a
  printer asks: your printers don't need it.

### M9: Several plates, and projects

A plate is one bed full of models that's printed on its own. The printer is the same for all plates. The profile, material, filaments
per head, pauses, layer ranges and calibration test belong to each plate. The engine doesn't know about plates: each one is an
ordinary job. At most 36 plates, with 200 models each.

**M9a: Plates (0.14.0, together with M9b)**
- `Scene` still means one bed. The workspace has a list of them with one open, and `workspace.scene` is the open one, so
  the renderer, the tools and the settings panel stay as they were.
- **Done when:** 30 parts spread over 3 plates, survive a restart, and each plate slices to the same G-code as it would alone.

**M9b: All plates at once (0.14.0)**
- **Slice All**, one plate at a time, with progress on each picture. A plate that fails doesn't stop the rest.
- **Save All G-code**, a numbered file per plate, each through the usual safety checks.
- Time, filament and cost per plate and in total. Sending to a printer stays one plate at a time.
- **Done when:** one bad plate out of five still leaves four good files and a clear reason for the fifth.

**M9c: Project files (0.15.0)**
- **Save Project** writes a 3MF with all plates, plus a Strata file inside for settings, support boxes and pauses.
- 3MFs with several plates from OrcaSlicer and Bambu Studio open on their own plates, and **Export for Another Slicer** writes them.
- ⌘S goes to the project, and saving the profile gets another shortcut.
- **Done when:** a project looks the same after saving and opening it, and OrcaSlicer 2.5.2 shows the right models on each plate.
- **Built.** Seven models on three plates, saved by Strata, were sliced by OrcaSlicer 2.5.2's command line as 1, 4 and 2 models in the right
  places, and the file it saved opened in Strata on the same plates. Its command line only takes plates from a file that calls itself
  OrcaSlicer's, so that test changed that line. Its window hasn't been tried with the file as it is.
- Opening a project takes the place of what's here, as one step. Profiles and materials that aren't on this Mac become changes to one that is.
- A saved project is under Recent, and opens from its file. If the file is gone, its models still open from Strata's copy.

**M9a is built (released as 0.14.0)**
- A strip at the top with a picture of each plate, seen from above, and a mark for slicing, sliced or needs attention. With one
  plate it's only a **+**. The open plate's name has a list: rename, copy, move, delete. There's a **Plate** menu, with ⇧⌘N, ⌘] and ⌘[.
- **Move to new plates**, next to **Arrange**, when something stands outside the bed that would fit on an empty one. What's on the bed
  stays where it is, and so does what's bigger than the bed. Nothing moves to another plate by itself.
- Undo covers all plates and opens the one that changed. Opening a plate isn't a step. Deleting a plate frees its slice, so undo
  brings back the models and it has to be sliced again.
- Each plate keeps its last slice. A slice that's running finishes when you open another plate, and the next one waits its turn. Only
  the open plate has its preview drawn. File names end in `_plate2` when there are several plates.
- `bed.json` keeps every plate. The open one is where the only one used to be, so older files open, and an older Strata finds that plate.
- AI: `manage_plates`, and an optional `plate` on every tool that works on one. Model numbers are unique across plates, so `edit_models`
  finds the right one. If you open another plate, an AI that doesn't say which one it means is refused before it changes anything.

**M9b is built (released as 0.14.0)**
- **All plates** sits under the open plate's slice as soon as two plates have models: how many are sliced, the totals, which ones
  failed and why, **Slice all** (⇧⌘R), **Stop all** and **Save all**. Slice all skips empty plates and slices that still fit.
- **Save all** asks once before replacing files, saves the rest if one can't be written, and names the plates it left out. It also
  saves straight to an SD card.
- AI: `all` on `slice`, `cancel_slice` and `save_gcode`.
- Checked with one plate out of five off the bed: four good files, and "Plate 3: mushroom is off the bed (220 × 220 mm)".

### M10: The gaps people notice first (0.16.0)

Built and tested, not tried on a real print yet:

- **Seam and support painting:** the color brush, for printers with one head too. A byte for each triangle, 1 for here and 2 for not here,
  goes to the engine next to the colors. Supports painted here grow with supports off. The marks stay through cutting, merging,
  copying, projects and the 3MF for another slicer, and an AI paints them with `what` and `mark` in `edit_models`.
- **STEP files:** the engine's own reader makes the triangles, at most 0.003 mm off the real curve, in a process that ends afterwards. So a
  file that crashes it, or never ends, can't take the app along.
- **G-code to look at:** Strata's own reader, so any slicer's file works. Compared with the engine's own numbers for the same print: the same layers,
  and time, filament and line lengths within 5 %. The bed isn't touched, and it can't be sent to a printer.
- **Profiles as files** (`.strataprofile`), with their printer and filament. What comes in is checked like something typed by hand,
  gets a number if its name is taken, and never replaces anything.
- **Shapes:** box, cylinder, sphere, cone, tube and wedge.

### M11: AI tools that reach what the buttons do (0.17.0)

Compared with the app, an AI couldn't see or do six things. Now it can:

- **See paint:** `look` with `painted` shows the seam in blue, supports in green, and red where neither goes.
- **Find faces:** `analyze_models` with `faces` lists the 12 biggest flat ones, each with its area, direction, extent and a point on it. `paint` and
  `lay_flat` take that point.
- **Paint precisely:** heights, `facing`, `point` and `line` work together, and paint only where all of them agree.
- **Read G-code:** `open_gcode` opens a file from any slicer in the window, and `look` with `gcode` shows its layers.
- **Where the time goes:** each slice says what share of the printing time every kind of line takes.
- **Rename models and delete filaments.** Strata asks before a filament goes.

Still off limits on purpose: sending to a printer, controlling a print, and switching AI control on.

## 8. Updates and releases

Same method as Loadie and the Kiri fork. We port Loadie's `Updater.swift`, since it's already Swift.

1. `tools/release.sh` builds `Strata-Slicer-<version>.dmg` and publishes it to the public **`strata-slicer-releases`** repository.
2. The app asks GitHub once a day for the latest release.
3. It downloads the disk image, checks it, and swaps itself in when you quit, or right away with Restart to update.

Checks before installing: app id, version and signature (as Loadie does), **plus the SHA-256 checksum from GitHub**, which the Kiri
fork checks and Loadie doesn't.

- It never restarts on its own, and never during a slice.
- The engine and `strata-mcp` ship inside the app, so everything updates together and AI connections keep working.
- Until there's a Developer ID certificate, the app is ad-hoc signed and first-time users need the same Terminal command as Loadie.
  `release.sh` already supports notarizing once there is one.
- AGPL needs the source available too, so the source repository must be public by the first release, and each release links to its
  exact source tag.

## 9. License, name and donations

- **Strata Slicer, © Alex Todoran, AGPL-3.0.** Credits for OrcaSlicer, Bambu Studio, PrusaSlicer, Slic3r and every library in the app.
- If any Kiri:Moto code is ported, its MIT notice goes along with it.
- Say "uses the OrcaSlicer engine", and don't use their logo or suggest they endorse it.
- Donations are fine under AGPL. A GitHub Sponsors or Ko-fi link is enough to start.
- Closed source is only possible later if Orca's engine is fully replaced **and** every contributor agrees. If you want to keep that
  door open, ask outside contributors to sign an agreement before merging their code.

## 10. Project layout

```text
strata-slicer/
├─ app/            Swift app: UI, design system
├─ packages/
│  ├─ Core/        workspace, actions, undo, files, settings, profiles, setups (analysis, orientation, pre-flight checks),
│  │               AI tools and limits
│  ├─ Render/      Metal view and preview
│  ├─ EngineKit/   engine interface, fake engine, contract tests
│  └─ MCP/         strata-mcp, the program that AI apps start
├─ engine/
│  ├─ orca/        the only folder that knows Orca
│  └─ vendor/      OrcaSlicer, pinned
├─ tests/setups/   20 test models with good answers, and the score script
└─ tools/          build and check scripts
```

## 11. Risks

| Risk | What we do about it |
|---|---|
| ~~Orca's engine is hard to build alone~~ | Solved in M0: it builds alone, with 21 libraries |
| The download gets big (Orca's own is 360 MB for two processor types) | Apple silicon only, strip unused parts. Aim for under 150 MB |
| AI gives confident but bad setups | Real measurements, pre-flight check, you approve, the AI test set |
| AI apps change how they connect | Official SDK, basics only, tested on several apps per release |
| Orca updates break the adapter | Pinned version. Upgrade only when all contract and G-code tests pass |
| Custom UI takes longer than native controls | Build the design system once in M2, from the fork's colors and sizes |
| Tool changers behave differently per firmware | Each printer's own head change G-code; the first real print on each one is watched |
| Painting is slow or makes huge files on big models | Pick with the existing triangle index, store strokes compactly, measure on a 1M-triangle model |
| Multi-material clutters the simple case | With one head, the app looks exactly as it does now |

## 12. Still open

None of these block M0. The default is used unless you say otherwise.

| Question | Default |
|---|---|
| SVG, DXF and picture import, which the fork has | Leave out of version 1 |
| Painting supports by hand | Blocker and enforcer boxes in M7; painted with the color brush in M8b |
| Order of multi-material work | A filament per part first (M8a), then painting (M8b); one nozzle with a switcher only when asked |
| App language | English only. The text is written straight into the code, so another language needs a translation file and shared controls that read from it first |
| AI chat inside the app | Built in M7, on your own API key |
| Filament flow test | Print one with the M3 prints before comparing quality |

## Sources

- [OrcaSlicer 2.5.2 source](https://github.com/OrcaSlicer/OrcaSlicer/tree/v2.5.2)
- [MCP changes in 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/changelog) and
  [transports](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports)
- [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk)
- [Codex and ChatGPT desktop MCP settings](https://learn.chatgpt.com/docs/extend/mcp?surface=cli)
- [Custom MCP servers in ChatGPT on the web](https://help.openai.com/en/articles/12584461-developer-mode-and-full-mcp-connectors-in-chatgpt-beta)
