# Strata Slicer

The AI-driven 3D-print slicer for Mac. Drop in a model and say what it's for: Strata works out the orientation, supports,
placement and settings, shows you why, and you approve the print. Every setting is still there when you want it. Your AI app
(Claude, Codex, or any app that can use local MCP servers) can drive it too, with limits you control.

Free and open source, under the AGPL 3.0. Made by Alex Todoran.

## Before you print

Strata Slicer is free software and comes with no warranty, to the extent the law allows. It writes instructions that heat and move a
real machine. Check the printer's size, temperatures and start G-code, look through the preview, and stay with the printer, above
all for the first print with a new printer, material or version. A wrong setting can damage a printer or cause burns or fire.

Strata is new. Automated tests check its G-code, and one small print is recorded on a real printer so far: a 20 mm PLA cube on an
Ender-3 V2, which came out well. No other printer or material is recorded yet. Sending and the Monitor
were only tested with pretend printers. Calibration, cut connectors and prints with several heads haven't been tried on a real
printer, and the chat hasn't been tried with the real service.

## Install

You need a Mac with Apple silicon and macOS 26.

1. Download `Strata-Slicer-<version>.dmg` from the [releases](https://github.com/iamalextodoran/strata-slicer-releases/releases/latest).
2. Open it and drag **Strata Slicer** onto **Applications**, as its window shows.
3. Strata isn't notarized by Apple yet, so the first time, paste this in Terminal:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Strata Slicer.app"
   ```

4. Open Strata Slicer.

It updates itself: it checks GitHub once a day, downloads a new version in the background, checks it, and puts it in when you
quit, or right away with **Restart to update**. Never during a slice. **Strata Slicer > Check for Updates…** checks now.

## Your first print

1. The first time, Strata asks which printer you have: pick it, or type in the size of one that isn't listed. The rest of the
   welcome (filaments, a short tour, connecting an AI) can be skipped, and **Help > Welcome to Strata** brings it back. Change
   the printer later in **Print > Printer…**, or **Duplicate** it as a new one.
2. Drop an STL, 3MF, OBJ or STEP file on the window.
3. **Suggest** (⌘K) shows three ways to print it for a goal (balanced, strong, looks or fast), with real times and grams. **Use this** sets
   everything in one step, and ⌘Z takes it back.
4. **Slice** (⌘R), look through the layers, then **Save to** your SD card (⇧⌘E) and **Eject**. Without a card or USB
   stick in the Mac, the button saves to disk. The arrow next to it has the other ways, and so does **Export G-code** (⌘E).

### A new filament

**Print > Calibrate a Filament…** makes test prints for temperature, flow, pressure advance, retraction and top speed, with the values printed on them. Print one,
pick the part that looks best, and Strata keeps it in the filament, or in a new one with the brand's name. Pressure advance needs a printer whose firmware knows it: Klipper, or Marlin with Linear Advance.

### Bigger than the bed

**Cut** (C) slices a model in two, level or upright, with pegs or loose dowels that Strata places where there's enough material
around them. Drag the slider, type a place in mm, or pick 1/4, 1/3, 1/2, 2/3 or 3/4. Cut a piece again if it's still too big.

### Over the network

**File > Connect a Printer…** connects OctoPrint, Klipper (Mainsail or Fluidd, through Moonraker) or PrusaLink. The export window
then has **Send**, and **Send and print**, which asks first. Pick which printer in Strata's list it is: G-code made for another one isn't sent. A file with the same name on the printer is replaced. Keys stay in
your Mac's Keychain. AI apps can't send anything to a printer.

**Monitor**, next to Preview, then shows what the printer is doing: its camera if it has one, the time left, the layer and the
temperatures, with Pause and Stop. A printer that only prints from a card can't be watched.

### Several heads

On a tool changer like the Flashforge Creator 5 Pro, a row of heads shows under the filament. Click one to load a filament and
pick the color it shows in. Pick models and press 1 to 4 to print them with that head, or paint parts of a model with **Paint**
(P). Slices then show each filament in its color, with the grams of each. 3MF files from
Bambu Studio and OrcaSlicer bring the head of each part and the colors along. ABS, ASA and PA-CF warm the Creator's chamber to
60 °C on their own, and **PLA 0.2 Fast** uses its full speed with PLA High Speed.

### Checking it in another slicer

**File > Save Project** (⌘S) keeps all plates and their settings in one file. **File > Export for Another Slicer…** saves only the models of all plates as a 3MF, with their places, heads and painting. OrcaSlicer opens it
and keeps the printer, filaments and settings picked there, so it makes its own G-code. Pick the filaments in the same order as
Strata's heads: the colors aren't in the file. Print settings, layer changes and support boxes aren't either.

### Another nozzle

Printer menu > **Nozzles…** sets the size, and how many heads there are if the printer has several. Each can be different.
Layers that are too thick for a smaller nozzle are made thinner.

## Let an AI drive it

Click **AI** at the top right, switch on AI control and pick your app: Claude Code, the Claude app, Codex, or Other for any app
that can use local MCP servers. Copy what it shows, then **Test**. Then ask your AI to open a model and get it ready to print.

While an AI works, the window has an orange frame and a Stop button (⌘.). It can open and change models, change the
settings, slice, and save new files and profiles. It can't set the nozzle over 300 °C or the bed over 120 °C, can't save an outdated
slice, and can't replace your files or change your saved profiles, filaments or printers unless you say yes in Strata's window. ⌘Z takes
back changes to the bed and the settings, not saved files or profiles.
It never sends anything to a printer. AI control stays off until you switch it on.

Or chat with Claude in Strata itself: **Chat** (⌘J) at the top right. It needs your own Anthropic API key, from
platform.claude.com. The key stays in your Mac's Keychain and only goes to Anthropic, who bill that account.
Your messages, and what Claude looks up in Strata, go to Anthropic too: see [Privacy](#privacy). Claude uses the same
tools and limits, and changes things only while AI control is on.

## Keys

Press **?** in Strata for all of them, and **H** for short animated tutorials.

| | |
|---|---|
| Turn, slide, zoom the view | drag, right-drag, scroll or pinch |
| Slide the view with the left button | hold Space and drag |
| Move a model | drag it, or the arrow keys (1 mm, ⇧ for 10 mm) |
| Copy a model | ⌥-drag it |
| Move, rotate, scale, lay flat | T, R, S, F |
| Support blockers and enforcers: click to add, click one to remove | B |
| Paint with another head (printers with several heads) | P, then drag over a model |
| Print the picked models with head 1 to 9 | 1 to 9 |
| Cut in two, with pegs or dowels | C |
| Merge, split into parts | ⌘G, ⇧⌘G |
| Arrange, mirror, duplicate, delete | A, M, ⌘D, ⌫ |
| Suggest setups | ⌘K |
| Slice, stop, export | ⌘R, Stop, ⌘E |
| Prepare or preview | Tab |
| Move through layers | ↑ ↓ (⇧ for ten), ← → through the top one |
| Play the print, pause (in the preview) | P |
| Pause or change filament before a layer | the buttons under the layer bar |
| Search the settings | / |
| Show or hide the settings | ⌘\\ |
| Save the project | ⌘S, or ⇧⌘S for a new file |
| Start over | ⌘N |
| Save the profile | ⌥⌘S |
| Stop the AI | ⌘. |
| Chat with Claude | ⌘J |

Tips like these show up once, when they're useful, and go away on their own. **Help > Show Tips Again** brings them back.
Not sure which infill, supports or adhesion to pick? **Which one?** next to each says what every choice is good for.

## Privacy

Strata has no accounts, analytics or servers of its own. What leaves your Mac:

- **Updates:** once a day it asks GitHub for a new version. GitHub sees your IP address and Strata's version. **Update
  automatically**, in About and in Settings (⌘,), switches it off.
- **Chat:** your messages, model names, sizes, where files are saved and pictures of the bed go to Anthropic, under your own account.
- **AI apps you connect** get the same kind of information, and pass it on as their own terms say.
- **Printers you add** get the prints and their key, often over unencrypted http on your network.
- **Bug reports** open on GitHub, where they're public. Only you send them.

Settings stay in `~/Library/Application Support/Strata Slicer`, and keys in your Keychain.

## Something wrong?

**Help > Report a Bug…** opens a new GitHub issue with what Strata knows about itself filled in: its version, your Mac, the
printer, settings and models on the bed. No files and no paths, and you see it all before it goes anywhere.

Your settings, profiles, recent files and the bed are in `~/Library/Application Support/Strata Slicer`. To remove Strata, move
the app and that folder to the Bin.

To start over without that, hold ⌥ while the **Strata Slicer** menu is open: **Developer** shows up, with the welcome, clearing the
cache, resetting the preferences and erasing everything. What the last two take away goes to the Bin.

## License

Strata Slicer is free software under the [GNU Affero General Public License 3.0](LICENSE). The slicing engine is
[OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer)'s, behind an adapter. **Help > Licenses and Source Code** lists everything
inside the app and links to the exact source of your version.

Not affiliated with or endorsed by OrcaSlicer, Creality, Prusa Research, Flashforge, Bambu Lab, Anthropic or OpenAI. Their names only
say what Strata works with.

## Building it yourself

```bash
tools/build-app.sh
```

```bash
open "build/Strata Slicer.app"
```

Build the engine first ([engine/README.md](engine/README.md)): it goes inside the app. The plan, with what's done and measured,
is in [PLAN.md](PLAN.md). What OrcaSlicer can do that Strata can't is in [ORCA-GAPS.md](ORCA-GAPS.md).

### The command line

Build the engine first ([engine/README.md](engine/README.md)), then:

```bash
swift build -c release --package-path packages/Core --product strata
```

```bash
packages/Core/.build/release/strata slice model.stl --profile "PLA 0.2"
```

What Suggest would do, without the app. Add `--compare` to slice each option:

```bash
packages/Core/.build/release/strata setup model.stl strong
```

### Checks

Every check. With `--app`, a window shows up for about a minute and uses itself:

```bash
tools/test.sh --app
```

Updating a copy of the app from a server on this Mac, the way it would from GitHub (about 30 s):

```bash
tools/check-update.py
```

### Releasing

`tools/release.sh -n` shows what's missing and what it would publish. Without `-n` it runs every check, builds
`Strata-Slicer-<version>.dmg`, tags the source and creates the release, then checks that GitHub lists the right SHA-256, since the
app installs nothing else.

The 20 test models for setups, and how Suggest scores on them without any AI (build the command line first):

```bash
tests/setups/score.py packages/Core/.build/release/strata
```
