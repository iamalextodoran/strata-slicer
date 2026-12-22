# Engine protocol, version 1

How Strata talks to a slicing engine that runs as its own process. Any program that speaks this can be an engine.

- One JSON object per line. Strata writes to the engine's stdin, the engine answers on stdout. Logs go to stderr.
- Big things go through POSIX shared memory. Strata picks every name and removes it afterwards, also if the engine dies.
- When stdin closes, the engine exits at once. That's how it goes away when Strata does.
- One job at a time. `cancel` can arrive in the middle of one.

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
- **Toolpath memory:** the engine creates it under the name in `path`, with one 24-byte `PathPoint` per point.
- **G-code:** the engine writes it to the file in `gcode`.
