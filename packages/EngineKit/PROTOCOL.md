# Engine protocol, version 1

How Strata talks to a slicing engine that runs as its own process. Any program that speaks this can be an engine.

- One JSON object per line. Strata writes to the engine's stdin, the engine answers on stdout. Logs go to stderr.
- Big things go through POSIX shared memory. Strata picks every name and removes it afterwards, also if the engine dies.
- When stdin closes, the engine exits at once. That's how it goes away when Strata does.
- One job at a time. `cancel` can arrive in the middle of one.

## CAD files

`strata-engine read-cad FILE FOLDER` turns a STEP file into triangles and exits, without any of the messages below. It writes `0.mesh`,
`1.mesh` and so on in the folder, one for each solid, and their names in `names.json`. A mesh file is `STRM`, the count of vertex numbers
and of triangle corners as 32-bit whole numbers, then both like in the mesh memory. It exits with 0, 3 (can't read it) or 4 (nothing solid in it).

## Engine → Strata

| `type` | Other fields |
|---|---|
| `ready` | `protocol` (1), `capabilities`. Sent once, at the start |
| `progress` | `id`, `stage` (`preparing`, `slicing`, `writing`), `fraction` |
| `done` | `id`, `points`, `layers`, `warnings`, `printTime`, `filamentLength` |
| `validated` | `id`, `warnings` |
| `stopped` | `id`, `reason` (`canceled`, `refused`, `failed`), `message` |

Every `slice` ends with exactly one `done` or `stopped`, every `validate` with one `validated` or `stopped`.

## Strata → engine

| `type` | Other fields |
|---|---|
| `slice` | `job` |
| `validate` | `job` |
| `cancel` | `id` |

The job is in `Wire.swift`. Its `settings` always hold every setting in `Setting.all`; those of a layer range only what's different.
The engine must refuse a setting it doesn't know rather than ignore it.

- **Pressure advance:** a material's `pressureAdvance` goes in the printer's `advanceGcode`, for `{advance}`, each time that filament takes over. Without either, nothing is sent.
- **Tests:** `temps` sets the first head's nozzle temperature by height, `retractionRamp` lets the retraction grow with it, `advanceSteps` sets the pressure advance by height. All are left out for normal prints.
- **Mesh memory:** vertices as three 32-bit floats each, then triangles as three 32-bit vertex numbers each.
- **Painting memory:** a byte for each triangle. `paint` says the head from 1, `seam` and `supportPaint` say 1 for here and 2 for not here. 0 is not painted.
- **Toolpath memory:** the engine creates it under the name in `path`, with one 24-byte `PathPoint` per point.
- **G-code:** the engine writes it to the file in `gcode`.
