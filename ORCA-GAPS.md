# What OrcaSlicer can do that Strata can't

Compared with OrcaSlicer 2.5.2, the version whose engine Strata uses, by reading its source (`engine/vendor/OrcaSlicer`) next to
Strata 0.8.1's. Last checked 2026-12-22.

- **Engine** means the slicing engine inside Strata already does it: it needs a setting, a line in the adapter and a test.
- **App** means it's ours to build.
- **Out** means [PLAN.md](PLAN.md) rules it out for now.

## The ones worth doing first

My pick, by how often they'd be missed against how much work they are.

| | What | Where | Why |
|---|---|---|---|
| 1 | Seam painting | App | Today it's one choice for the whole print or model |
| 2 | Saving a project as a file | App | Strata has plates since M9a, but can't hand them to someone else |
| 3 | STEP files | App | What CAD programs export |

## Files and projects

| Orca | Strata | Where |
|---|---|---|
| Opens STEP, AMF, SVG, Draco, glTF, FBX and more | STL, OBJ and 3MF | App |
| Saves the bed, plates and settings as a 3MF project | Restores the last plates by itself. No file to save or share | App |
| Exports models as STL, OBJ or 3MF | Exports G-code only | App |
| Opens a G-code file to look at | Shows only its own slices | App |
| Reads a project's settings and painting from a 3MF | Reads only the shapes | App |
| Imports and exports profiles, and syncs them through an account | Profiles are JSON files in Strata's folder, with no import or export button | App |

## Working on models

| Orca | Strata | Where |
|---|---|---|
| Shows all plates side by side | Shows one plate at a time, with a picture of each | App |
| Cut by a plane at any angle, with dovetails, snaps and connectors placed by hand | Cuts straight across an axis, with pegs or dowels placed by itself | App |
| Paint seams | One seam position per print or model | App |
| Paint supports on and off | Blocker and enforcer boxes | App |
| Paint fuzzy skin | None | App |
| Color brush with fill, height range, triangles and gap fill | Round brush only. The AI can paint by height and direction | App |
| Variable layer height drawn by hand | Automatic, and ranges with a fixed height each | App |
| Modifier parts: other settings inside any shape | Settings per model and per height range | App |
| Negative parts that cut a hole | None | App |
| Add, subtract and intersect meshes | Merge only, which keeps the shapes as they are | App |
| Raised or sunken text and SVGs, textures as relief | None | App |
| Basic shapes and test models to add | None | App |
| Measure distances and angles, assemble parts | Shows a model's size | App |
| Mesh repair | None as a command | App |
| Place brim ears by hand | None | App |

## Print settings

Strata has about 80 settings, Orca has several hundred. These are the ones that change what comes out of the printer.

| Orca | Strata | Where |
|---|---|---|
| **Walls:** one wall on the first layer, extra or alternating walls, printing direction, reversed overhang walls | Number and order of walls, one wall on top | Engine |
| Precise layer height | None | Engine |
| Line width for each kind of line | One width, and one for the first layer | Engine |
| Fuzzy skin on inner walls and the first layer, and other noise types | On the outside or holes too, with depth and spacing | Engine |
| Scarf seam length, height, speed and angle | On or off, outside or everywhere | Engine |
| Staggered inner seams, seam gap, wipe speed | None | Engine |
| **Infill:** TPMS, 3D and lateral honeycomb, quarter and support cubic, zigzag types, Hilbert and more | 11 patterns | Engine |
| Infill printed every few layers, in several lines, with its own angle for each layer | One angle | Engine |
| Infill anchors, small areas filled solid, dense skin over a thin core | None | Engine |
| Top and bottom by thickness, and how dense they are | By number of layers | Engine |
| Hilbert, Archimedean and octagram surface patterns | 4 patterns | Engine |
| **Supports:** grid and snug styles | Tree (organic, slim, strong, hybrid) or normal | Engine |
| Branch angle, width, tip size and walls of trees | Spacing only | Engine |
| Support pattern, roof pattern and spacing, ironing, raft gap | Number of roof and floor layers | Engine |
| Only critical places, first layers only, independent layer height | None | Engine |
| **Bridges:** flow, density, angle, thick bridges, bridged counterbores | Speed | Engine |
| **Brim:** automatic, inside | Outside, all around or at the corners | Engine |
| Draft shield, skirt height and minimum length | Loops and distance | Engine |
| Ironing pattern, angle and inset | Flow, spacing and speed | Engine |
| Flow for each kind of line | One flow per filament | Engine |
| Round holes turned into polygons that measure right, overhangs made printable | Hole size | Engine |
| Elephant foot over several layers | First layer | Engine |
| Jerk for each kind of line | The printer's own | Engine |
| Speed for each overhang step, and for small loops | On or off, with fixed steps | Engine |
| Arcs (G2 and G3) in the G-code | Straight lines | Engine |
| Smooth vase mode | Plain vase mode | Engine |
| One object at a time, with clearance checks | Layer by layer | Engine, and checks in the app |
| Parts that interlock where two materials meet | None | Engine |
| Z contouring (layer lines that follow gentle slopes) | None | Engine |

## Filaments and several colors

| Orca | Strata | Where |
|---|---|---|
| Pressure advance that changes with speed | One value per filament | Engine |
| Fan speed that depends on layer time, extra and exhaust fans | One fan speed and one for bridges | Engine |
| Shrinkage and z hop per filament | Per printer (retraction can be per filament) | Engine |
| Bed temperature for each kind of plate | One bed temperature | Engine |
| Start and end G-code per filament | Per printer | Engine |
| One nozzle with a filament switcher: purge amounts, purging into infill or supports, ramming | Printers with a nozzle per filament | Engine and app |
| A head for walls, infill or top surfaces | A head per model, painted area or supports | Engine |
| Prime tower size, shape, brim and place by hand | On or off, and how much. Strata picks the place | Engine |
| Mixed colors from alternating layers | None | Engine |
| A filament library with many brands | 7 filaments | App |

## Printers

| Orca | Strata | Where |
|---|---|---|
| About 450 printer models from 72 vendor files | 7, or your own by size | App |
| Marlin, Klipper, RepRapFirmware and other G-code | Marlin style, also for the Klipper printers | Engine |
| Round and odd-shaped beds, areas to stay out of | Rectangles | Engine and app |
| Profiles for each nozzle size | Every head can have its own size (0.1 to 2 mm); the built-in profiles are made for 0.4 mm | App |
| Firmware retraction, z hop types | Retraction in the G-code, straight lift | Engine |
| Input shaping values, resonance speeds to avoid | None | Engine |
| Bed mesh only where the print is | Whatever the start G-code does | Engine |
| Object names in the G-code, so one failed part can be skipped | None | Engine |
| Time-lapse moves | None | Engine |
| Scripts that run on the finished G-code | None | App |
| Belt printers | None | Out |

## Calibration

Strata has a temperature tower, flow tiles, a pressure advance tower, a retraction tower and a top speed tower, and saves the result in the filament. The rest is missing. All are **App**, on settings the engine has.

- Pressure advance as lines or a pattern, which take minutes instead of half an hour
- Ringing and speed bands (VFA)
- Input shaping: frequency and damping
- Cornering: jerk and junction deviation

## Looking at the slice

| Orca | Strata | Where |
|---|---|---|
| Colors by line height, line width, temperature, acceleration, jerk and pressure advance | By kind, filament, speed, flow, fan and layer time | App |
| Real speed, with speeding up and slowing down | The speed asked for | App |
| Time and plastic for each kind of line, in a table | Totals, and grams per filament | App |
| The G-code text next to the picture | None | App |

## Sending prints and watching printers

Strata saves to SD cards and sends to OctoPrint, Klipper (Moonraker) and PrusaLink. The rest is **Out** for now:

- Sends to Duet, Flashforge, Creality, Elegoo, Bambu Lab and others
- Shows the printer's own web page, camera, temperatures and progress
- Reads which filaments are loaded
- Sends to several printers at once

## The app itself

| Orca | Strata | Where |
|---|---|---|
| Windows and Linux | Mac only | Out |
| About 24 languages | English | App |
| Plugins | None. AI apps that use local MCP servers can drive Strata | App |
| Compares two profiles side by side | Marks what changed from the profile | App |

## The other way around

For fairness, what Strata has that Orca's own app doesn't: setups suggested for a goal and compared by real slices, control by any
MCP app with limits the AI can't change, a chat with Claude, and pre-flight checks that say what to do about each problem.
