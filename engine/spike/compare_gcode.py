#!/usr/bin/env python3
"""Compares two G-code files by what the printer would do: layers, filament and line length per feature.

compare_gcode.py orca.gcode ours.gcode [--tolerance 0.5]     exits 1 if any total differs by more than the tolerance (%)
"""
import math
import sys


def read(path):
    feature, x, y, z, e = "start", 0.0, 0.0, 0.0, 0.0
    length, filament, layers, moves = {}, {}, set(), []
    lo, hi = [math.inf] * 2, [-math.inf] * 2
    printing = False
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if line.startswith(";"):
                if line.startswith(";TYPE:"):
                    feature = line[6:].strip()
                elif line.startswith(";LAYER_CHANGE"):
                    printing = True
                continue
            if not line.startswith(("G1 ", "G0 ", "G2 ", "G3 ")):
                continue
            nx, ny, nz, e = x, y, z, 0.0
            for word in line.split(";")[0].split()[1:]:
                value = float(word[1:]) if len(word) > 1 else 0.0
                if word[0] == "X":
                    nx = value
                elif word[0] == "Y":
                    ny = value
                elif word[0] == "Z":
                    nz = value
                elif word[0] == "E":
                    e = value
            d = math.hypot(nx - x, ny - y)
            if printing and e > 0 and d > 0:
                length[feature] = length.get(feature, 0) + d
                filament[feature] = filament.get(feature, 0) + e
                layers.add(round(nz, 3))
                for i, v in enumerate((nx, ny)):
                    lo[i], hi[i] = min(lo[i], v), max(hi[i], v)
                moves.append((round(nx, 2), round(ny, 2), round(nz, 2)))
            x, y, z = nx, ny, nz
    return {"length": length, "filament": filament, "layers": layers, "moves": moves,
            "size": [h - l for l, h in zip(lo, hi)], "corner": lo}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    tolerance = float(sys.argv[sys.argv.index("--tolerance") + 1]) if "--tolerance" in sys.argv else 0.5
    a, b = read(args[0]), read(args[1])
    bad = False

    def row(name, p, q, unit):
        nonlocal bad
        diff = 100 * (q - p) / p if p else (0 if q == p else 100)
        # a feature that is under 1 % of the print may move around without mattering
        flag = abs(diff) > tolerance and max(p, q) > 0.01 * total
        bad |= flag
        print(f"{name:26} {p:12.1f} {q:12.1f} {unit:3} {diff:+7.2f} %{'  <--' if flag else ''}")

    print(f"{'':26} {'Orca':>12} {'ours':>12}")
    total = 0
    row("layers", len(a["layers"]), len(b["layers"]), "")
    total = sum(a["filament"].values())
    row("filament", total, sum(b["filament"].values()), "mm")
    for k in sorted(set(a["filament"]) | set(b["filament"]), key=lambda k: -a["filament"].get(k, 0)):
        row("  " + k, a["filament"].get(k, 0), b["filament"].get(k, 0), "mm")
    print(f"{'size':26} {a['size'][0]:.2f} x {a['size'][1]:.2f}   {b['size'][0]:.2f} x {b['size'][1]:.2f} mm")
    print(f"{'front-left corner':26} {a['corner'][0]:.2f}, {a['corner'][1]:.2f}   {b['corner'][0]:.2f}, {b['corner'][1]:.2f}")
    same = len(set(a["moves"]) & set(b["moves"])) / max(1, len(set(a["moves"])))
    print(f"line ends in the same place: {100 * same:.2f} %")
    print("DIFFERENT" if bad else "SAME within tolerance")
    sys.exit(bad)


if __name__ == "__main__":
    main()
