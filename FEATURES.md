# What Strata Slicer does

Everything in version 0.17.0. **Not tried yet** marks what hasn't been used with a real printer or service.

Strata's G-code is checked by automated tests and by Strata itself, and one test print is recorded on a real printer: a 20 mm PLA cube on an Ender-3 V2, which came out well. Watch your first one.

## Models

- Opens STL, 3MF, OBJ and STEP, up to 200 models on each plate. A STEP file's solids become models of their own with their names, or one model past 60.
- Adds a box, cylinder, sphere, cone, tube or wedge, at any size.
- Opens G-code from any slicer to look at, with its time, filament, layers and what your printer wouldn't like in it. Not binary G-code.
- Up to 36 plates, each with its own profile, filaments and slice. What doesn't fit on the bed moves to new plates with one click. Slice and save one plate, or all of them in one go, with the time, filament and cost of each and in total.
- Plates in a 3MF from Bambu Studio or OrcaSlicer open as plates, with everything where it stood if it fits this printer's bed.
- 3MF files from Bambu Studio and OrcaSlicer bring the head of each part, the colors, and painting that covers whole triangles. Finer brush strokes are left out, and Strata says so.
- Move, rotate, scale, mirror, lay flat, duplicate and arrange, by mouse, keys or typed numbers.
- Merge models, split one into its separate parts, replace one with a newer file, or simplify one with too many triangles.
- Cut a model in two, straight across or upright, with pegs or loose dowels that Strata places. The fit is not tried yet on a real print.
- Undo and redo, up to 100 steps. Saved files, profiles and printers aren't part of it.
- Every plate comes back after a restart. The last 20 files open again even if the originals are gone.

## Getting it ready

- **Suggest** gives up to three ways to print for a goal: balanced, strong, looks or fast. Each says why, and is sliced for its time and grams. A simple shape may get only one.
- 83 print settings and 15 for the filament, with search. Simple shows the common ones, Expert all of them.
- Other settings for one model, or between two heights.
- **Follow the shape**: thin layers where the model curves, thick ones where it's straight.
- Paint where the seam goes and where it doesn't, and where supports grow, even with supports off, or never do. With a brush, or by an AI.
- 11 infill patterns, ironing, fuzzy skin, scarf seams and vase mode.
- Tree or normal supports, with boxes that block them or add them. Skirt, brim, brim only at the corners, or raft.
- Pauses and filament changes before any layer but the first.
- A check before printing: overhangs without supports, little hold on the bed, models that may tip, thin walls and more, most with what to do about it.

## Slicing and the preview

- OrcaSlicer 2.5.2's engine, in its own process: if it crashes, Strata stays open.
- Go through it layer by layer or line by line, or play it at up to 500 times the speed.
- Colors by kind of line, speed, flow, fan, layer time or filament.
- Print time, grams, and the cost with your own prices for filament and electricity.
- G-code is refused when it asks for more than 300 °C at the nozzle, 120 °C at the bed or your printer's own limits, moves before homing, goes into the bed, above the top or more than 10 mm past the edge, or leaves a heater on. Up to 10 mm past the edge is a warning. What a printer's own macros do can't be checked.

## Printers and filaments

- Seven printers: Ender-3 V2, Ender-3 S1, Ender-3 V3 SE, Creality K1, Flashforge Creator 5 Pro, Original Prusa MK3S+ and MINI+. Or your own, by size, with a rectangular bed: you type its heat limits, and the start and end G-code are fitted to it. Check them before the first print.
- Seven filaments: PLA, PLA High Speed, PETG, TPU, ABS, ASA and PA-CF.
- Five profiles to start from, all for PLA, and as many of your own as you like.
- Nozzles from 0.1 to 2 mm. The profiles are made for 0.4 mm.
- Test prints for temperature, flow, pressure advance, retraction and top speed, saved to the filament. Not tried yet on a real printer.

## Several heads

- A filament and color for each head, on printers with a nozzle per filament. Not tried yet on a real printer.
- Print a model with any head, or paint parts of it with a round brush.
- A different nozzle size in each head, a prime tower, and supports from another head.
- No filament switchers that feed one nozzle, like Bambu Lab's AMS.

## Saving and sending

- G-code to disk, or straight to an SD card or USB stick, with Eject.
- A picture for the printer's screen, made for the Ender-3 V2's. Other printers may not show it.
- **Profiles:** export one with its printer and filament, and import it on another Mac. Importing never replaces one of yours.
- **Projects:** ⌘S saves all plates in one 3MF, with profiles, settings, filaments, painting, support boxes and layer changes. Opening it takes the place of what's there, and ⌘Z brings that back.
- Models as a 3MF for another slicer, with their plates, places, heads and painting. No colors, print settings, layer changes or support boxes.
- Each connection knows which printer it is, and G-code made for another one isn't sent.
- Send, or send and print, through OctoPrint, Klipper (Moonraker) or PrusaLink. Tested with simulated printers. Not tried yet with a real one.
- **Monitor**: state, progress, time left, temperatures and camera, with Pause and Stop. The layer shows only with Klipper, when the printer reports it. Not tried yet with a real printer.

## AI

- 24 tools for AI apps on this Mac that can use local MCP servers. Set up for Claude Code, the Claude app and Codex. Whole sessions with Claude Code and Codex are not tried yet.
- An AI can open and change models, suggest, compare, change settings, slice, look at the result, and save G-code or 3MF files.
- It can find flat faces by their place and size, paint along a line or where several places meet, see painted seams and supports, open G-code to look at, and see which kinds of line take the time.
- It has to ask you in Strata before it replaces a file, or changes or deletes a saved profile, printer or filament. No answer in a minute is a no.
- It can't send anything to a printer, or save a slice that's out of date.
- Off until you switch it on, with a Stop button. An orange frame shows while it changes things.
- Chat with Claude in Strata, with your own Anthropic API key. Not tried yet with the real service.

## Help

- Nine animated tutorials, a welcome that sets up your printer, tips, and guides to infill, supports and adhesion.
- Light and dark mode, and stronger colors with Increase Contrast in System Settings.
- Works with the keyboard alone when Keyboard navigation is on in System Settings: Tab goes from button to button, Space presses.
- Strata's own settings (⌘,): appearance, update checks, tips and prices.
- Checks for updates once a day and installs them when you quit, or when you say so. **Update automatically** switches that off. Each download's checksum is checked first.
- A bug report you see in full before you send it.

## Command line

- Slices one STL at a time, suggests setups, and lists profiles and settings.

## Not in Strata

English only, no binary G-code, and seam and support painting covers whole triangles, which the brush makes small. The full comparison is in [ORCA-GAPS.md](ORCA-GAPS.md). You need a Mac with Apple silicon and macOS 26.
