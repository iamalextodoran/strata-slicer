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
| 1 | Calibration prints: temperature, flow, pressure advance, retraction, top speed | App | The usual first step with a new filament. Strata has none |
| 2 | Pressure advance per filament | Engine | Sharper corners on Klipper and newer Marlin printers |
| 3 | Seam painting | App | Today it's one choice for the whole print or model |
| 4 | Cut a model, with connectors | App | The usual way to print something bigger than the bed |
| 5 | Variable layer height that follows the shape | App | Ranges by hand are there, a smooth curve isn't |
| 6 | Several plates, and saving a project as a file | App | Strata keeps one bed, and can't hand it to someone else |
| 7 | STEP files | App | What CAD programs export |
| 8 | Fuzzy skin, one wall on top, precise outer wall, brim ears, tree support styles | Engine | Small jobs, and people ask for them by name |

## Files and projects

| Orca | Strata | Where |
|---|---|---|
| Opens STEP, AMF, SVG, Draco, glTF, FBX and more | STL, OBJ and 3MF | App |
| Saves the bed, plates and settings as a 3MF project | Restores the last bed by itself. No file to save or share | App |
| Exports models as STL, OBJ or 3MF | Exports G-code only | App |
| Opens a G-code file to look at | Shows only its own slices | App |
| Reads a project's settings and painting from a 3MF | Reads only the shapes | App |
| Imports and exports profiles, and syncs them through an account | Profiles are JSON files in Strata's folder, with no import or export button | App |

## Working on models

| Orca | Strata | Where |
|---|---|---|
| Several plates in one project, each with its own settings | One bed | App |
| Cut by a plane, with pegs, dowels and dovetails | None | App |
| Paint seams | One seam position per print or model | App |
| Paint supports on and off | Blocker and enforcer boxes | App |
| Paint fuzzy skin | None | App |
| Color brush with fill, height range, triangles and gap fill | Round brush only. The AI can paint by height and direction | App |
| Variable layer height, automatic or drawn by hand | Ranges with a fixed height each | App |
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
| **Walls:** one wall on top or on the first layer, extra or alternating walls, printing direction, reversed overhang walls | Number and order of walls | Engine |
| Precise outer wall, precise layer height | None | Engine |
| Line width for each kind of line | One width, and one for the first layer | Engine |
| Fuzzy skin, with thickness, spacing and noise types | None | Engine |
| Scarf seam length, height, speed and angle | On or off, outside or everywhere | Engine |
| Staggered inner seams, seam gap, wipe speed | None | Engine |
| **Infill:** TPMS, 3D and lateral honeycomb, quarter and support cubic, zigzag types, Hilbert and more | 11 patterns | Engine |
| Infill printed every few layers, in several lines, with its own angle for each layer | One angle | Engine |
| Infill anchors, small areas filled solid, dense skin over a thin core | None | Engine |
| Top and bottom by thickness, and how dense they are | By number of layers | Engine |
| Hilbert, Archimedean and octagram surface patterns | 4 patterns | Engine |
| **Supports:** grid, snug, organic, slim, strong and hybrid styles | Tree or normal | Engine |
| Branch angle, width, tip size and walls of trees | Spacing only | Engine |
| Support pattern, roof pattern and spacing, ironing, raft gap | Number of roof and floor layers | Engine |
| Only critical places, first layers only, independent layer height | None | Engine |
| **Bridges:** flow, density, angle, thick bridges, bridged counterbores | Speed | Engine |
| **Brim:** automatic, inside, ears | Outside | Engine |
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
| Pressure advance, also changing with speed | None | Engine |
| Fan speed that depends on layer time, extra and exhaust fans | One fan speed and one for bridges | Engine |
| Shrinkage, retraction and z hop per filament | Per printer | Engine |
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
| Several nozzle sizes per printer, with profiles for each | One nozzle size, profiles for 0.4 mm | App |
| Firmware retraction, z hop types | Retraction in the G-code, straight lift | Engine |
| Input shaping values, resonance speeds to avoid | None | Engine |
| Bed mesh only where the print is | Whatever the start G-code does | Engine |
| Object names in the G-code, so one failed part can be skipped | None | Engine |
| Time-lapse moves | None | Engine |
| Scripts that run on the finished G-code | None | App |
| Belt printers | None | Out |

## Calibration

None of these are in Strata. All are **App**, on settings the engine has.

- Temperature tower
- Flow rate, in two passes
- Pressure advance: tower, lines and pattern
- Retraction tower
- Most plastic per second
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

All **Out** for now: Strata saves a file and never talks to a printer.

- Sends to OctoPrint, Klipper (Moonraker), PrusaLink, Duet, Flashforge, Creality, Elegoo, Bambu Lab and others
- Shows the printer's own web page, camera, temperatures and progress
- Reads which filaments are loaded
- Sends to several printers at once

## The app itself

| Orca | Strata | Where |
|---|---|---|
| Windows and Linux | Mac only | Out |
| About 24 languages | English | App |
| Plugins | None. Any AI app can drive Strata through MCP | App |
| Compares two profiles side by side | Marks what changed from the profile | App |

## The other way around

For fairness, what Strata has that Orca's own app doesn't: setups suggested for a goal and compared by real slices, control by any
MCP app with limits the AI can't change, a chat with Claude, and pre-flight checks that say what to do about each problem.
