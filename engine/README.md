# Engine

OrcaSlicer's slicing engine, built without Orca's app. Pinned to 2.5.2.

```bash
git clone --depth 1 --branch v2.5.2 https://github.com/OrcaSlicer/OrcaSlicer.git vendor/OrcaSlicer
```

```bash
./build-deps.sh
```

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release && cmake --build build --target strata-engine
```

`build-deps.sh` builds only the libraries the engine uses. Our `CMakeLists.txt` replaces Orca's top-level one, which asks for
Python, curl, FFmpeg and more even with the UI switched off. Orca's own files are never edited.
Orca uses OpenSSL only for MD5, and OpenSSL 1.1.1's license doesn't go with the GPL, so `include/openssl/md5.h` takes MD5 from macOS
and OpenSSL isn't built or linked.

`orca/` is the adapter. It becomes `strata-engine`, a program that speaks the protocol in `packages/EngineKit/PROTOCOL.md`:

- `settings.cpp`: Strata's settings as Orca's. The only file with Orca's setting names.
- `slicer.cpp`: slicing, and turning the result into Strata's toolpath.
- `main.cpp`: messages and cancel.

`spike/m0-slice.cpp` (target `m0-slice`) is the M0 test: it slices an STL with the settings saved in a G-code file that Orca made.

```bash
build/m0-slice model.stl sliced-by-orca.gcode out.gcode
```

```bash
python3 spike/compare_gcode.py sliced-by-orca.gcode out.gcode
```

Also: `--cancel-after 800` stops partway, `--twice` slices again after small changes.

## Inside the app

`tools/build-app.sh` copies `build/strata-engine` and `build/strata-engine-resources` into the app, and adds what
`licenses.sh` prints to the app's `Licenses.txt`: Orca's license and those of the libraries built into the engine.
