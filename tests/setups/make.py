#!/usr/bin/env python3
"""Makes the 20 test models for setups, and answers.json: what a good setup looks like for each.

  tests/setups/make.py        writes the STL files next to this script

"down" lists the sides of the file that may face the bed: "+z" means the model's top goes down, so it's printed upside down.
Any side on the list is a good answer. "spin" means it only fits when turned on the bed.
"""
import json, math, os, struct

HERE = os.path.dirname(os.path.abspath(__file__))


def save(name, tris):
    with open(os.path.join(HERE, name + '.stl'), 'wb') as f:
        f.write(b'Strata test model'.ljust(80) + struct.pack('<I', len(tris)))
        for t in tris: f.write(struct.pack('<12fH', 0, 0, 0, *[c for v in t for c in v], 0))


def box(x0, y0, z0, x1, y1, z1):
    v = [(x, y, z) for z in (z0, z1) for y in (y0, y1) for x in (x0, x1)]
    out = []
    for q in [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]:
        a, b, c, d = [v[i] for i in q]; out += [(a, b, c), (a, c, d)]
    return out


def ring(r, z, n, cx=0, cy=0): return [(cx + r * math.cos(2 * math.pi * i / n), cy + r * math.sin(2 * math.pi * i / n), z) for i in range(n)]


def lathe(profile, n=64, cx=0, cy=0):
    """profile: (radius, z) from bottom middle round to top middle. A radius of 0 is a point on the axis."""
    out = []
    for (r0, z0), (r1, z1) in zip(profile, profile[1:]):
        a, b = ring(r0, z0, n, cx, cy), ring(r1, z1, n, cx, cy)
        for i in range(n):
            j = (i + 1) % n
            if r0 > 0: out.append((a[i], a[j], b[j]) if r1 > 0 else (a[i], a[j], b[0]))
            if r1 > 0: out.append((a[i], b[j], b[i]) if r0 > 0 else (a[0], b[j], b[i]))
    return out


def cylinder(r, z0, z1, cx=0, cy=0, n=64): return lathe([(0, z0), (r, z0), (r, z1), (0, z1)], n, cx, cy)


def sphere(r, cz, n=48, cx=0, cy=0):
    return lathe([(r * math.sin(math.pi * k / 24), cz - r * math.cos(math.pi * k / 24)) for k in range(25)], n, cx, cy)


def ear(poly):
    """Triangles that fill a simple polygon. Comes back counterclockwise."""
    p = list(poly)
    if sum(p[i - 1][0] * p[i][1] - p[i][0] * p[i - 1][1] for i in range(len(p))) < 0: p.reverse()
    def turn(a, b, c): return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    def inside(q, a, b, c): return turn(a, b, q) >= 0 and turn(b, c, q) >= 0 and turn(c, a, q) >= 0
    out = []
    while len(p) > 3:
        for i in range(len(p)):
            a, b, c = p[i - 1], p[i], p[(i + 1) % len(p)]
            if turn(a, b, c) > 1e-9 and not any(inside(q, a, b, c) for q in p if q not in (a, b, c)):
                out.append((a, b, c)); p.pop(i); break
        else: raise ValueError('not a simple polygon')
    return out + [tuple(p)]


def extrude(poly, y0, y1):
    """A profile drawn in x and z, pushed out along y."""
    p = list(poly)
    if sum(p[i - 1][0] * p[i][1] - p[i][0] * p[i - 1][1] for i in range(len(p))) < 0: p.reverse()
    out = []
    for a, b, c in ear(p):
        out.append(((a[0], y0, a[1]), (b[0], y0, b[1]), (c[0], y0, c[1])))
        out.append(((a[0], y1, a[1]), (c[0], y1, c[1]), (b[0], y1, b[1])))
    for i in range(len(p)):
        (x0, z0), (x1, z1) = p[i], p[(i + 1) % len(p)]
        P, Q, R, T = (x0, y0, z0), (x1, y0, z1), (x1, y1, z1), (x0, y1, z0)
        out += [(P, R, Q), (P, T, R)]
    return out


def gear(teeth=18, r=22, depth=3, h=8):
    pts = []
    for i in range(teeth * 4):
        a = 2 * math.pi * i / (teeth * 4); rr = r + (depth if i % 4 in (1, 2) else 0)
        pts.append((rr * math.cos(a), rr * math.sin(a)))
    out = []
    for i in range(len(pts)):
        (x0, y0), (x1, y1) = pts[i], pts[(i + 1) % len(pts)]
        out += [((0, 0, 0), (x1, y1, 0), (x0, y0, 0)), ((0, 0, h), (x0, y0, h), (x1, y1, h)), ((x0, y0, 0), (x1, y1, 0), (x1, y1, h)), ((x0, y0, 0), (x1, y1, h), (x0, y0, h))]
    return out


def tube(r_out, r_in, z0, z1, bottom, n=72):
    """A cup: open at the top, with a bottom this thick."""
    return lathe([(0, z0), (r_out, z0), (r_out, z1), (r_in, z1), (r_in, z0 + bottom), (0, z0 + bottom)], n)


MODELS = {
    'cube': (box(0, 0, 0, 30, 30, 30), dict(down=['-z', '+z', '-x', '+x', '-y', '+y'], supports=False, goal='balanced', say='Print this cube.')),
    'mushroom': (cylinder(8, 0, 30) + cylinder(30, 30, 45), dict(down=['+z'], supports=False, goal='balanced', say='Print this mushroom.')),
    'l_bracket': (extrude([(0, 0), (60, 0), (60, 5), (5, 5), (5, 45), (0, 45)], 0, 30), dict(down=['-y', '+y'], supports=False, goal='strong', say='This bracket holds up a shelf. Make it strong, looks don\'t matter.')),
    't_beam': (extrude([(15, 0), (25, 0), (25, 30), (40, 30), (40, 36), (0, 36), (0, 30), (15, 30)], 0, 60), dict(down=['+z', '-y', '+y'], supports=False, goal='balanced', say='Print this beam.')),
    'cone': (lathe([(0, 0), (25, 50), (0, 50)]), dict(down=['+z'], supports=False, goal='balanced', say='Print this cone.')),
    'cup': (tube(30, 28, 0, 70, 2), dict(down=['-z'], supports=False, goal='looks', say='A pen cup for my desk. It should look nice.')),
    'phone_stand': (extrude([(0, 0), (80, 0), (80, 6), (30, 6), (60, 70), (54, 73), (22, 6), (12, 6), (12, 16), (6, 16), (6, 6), (0, 6)], 0, 70),
                    dict(down=['-y', '+y'], supports=False, goal='balanced', say='Print this phone stand.')),
    'thin_vase': (tube(25, 24, 0, 120, 1.5), dict(down=['-z'], supports=False, goal='looks', say='A vase, make it smooth.')),
    'tall_tower': (box(0, 0, 0, 15, 15, 150), dict(down=['-z', '-x', '+x', '-y', '+y'], supports=False, brim_if_up=True, goal='balanced', say='Print this tower.')),
    'long_rod': (box(0, 0, 0, 250, 12, 12), dict(down=['-z', '+z', '-y', '+y'], supports=False, spin=True, goal='balanced', say='Print this rod.')),
    'too_big': (box(0, 0, 0, 260, 240, 200), dict(down=[], fits=False, goal='balanced', say='Print this box.')),
    'table': (box(0, 0, 36, 60, 40, 40) + sum([box(x, y, 0, x + 5, y + 5, 36) for x in (0, 55) for y in (0, 35)], []),
              dict(down=['+z'], supports=False, goal='balanced', say='Print this little table.')),
    'arch': (extrude([(0, 0), (12, 0), (12, 25), (48, 25), (48, 0), (60, 0), (60, 35), (0, 35)], 0, 20), dict(down=['-z', '+z', '-y', '+y'], supports=False, goal='fast', say='Print this arch quickly.')),
    'hook': (extrude([(0, 0), (8, 0), (8, 50), (22, 50), (22, 38), (30, 38), (30, 58), (0, 58)], 0, 12), dict(down=['-y', '+y'], supports=False, goal='strong', say='A hook for a heavy bag. Strong please.')),
    'sphere': (sphere(20, 20), dict(down=['-z', '+z', '-x', '+x', '-y', '+y', 'any'], supports=None, brim=True, goal='balanced', say='Print this ball.')),
    'gear': (gear(), dict(down=['-z', '+z'], supports=False, goal='strong', say='A gear for my machine, it has to be tough.')),
    'tray': (box(0, 0, 0, 80, 60, 2) + box(0, 0, 2, 2, 60, 20) + box(78, 0, 2, 80, 60, 20) + box(2, 0, 2, 78, 2, 20) + box(2, 58, 2, 78, 60, 20),
             dict(down=['-z'], supports=False, goal='balanced', say='Print this tray.')),
    'sign': (box(0, 0, 0, 90, 30, 3) + sum([box(8 + i * 16, 8, 3, 18 + i * 16, 22, 5) for i in range(5)], []), dict(down=['-z'], supports=False, goal='looks', say='A name sign. The letters should look clean.')),
    'figurine': (cylinder(10, 0, 40) + sphere(9, 49) + box(-30, -3, 30, -10, 3, 36) + box(10, -3, 30, 30, 3, 36),
                 dict(down=['-z', '-y', '+y'], supports=True, goal='looks', say='A little figure for my shelf, it should look good.')),
    'shelf_bracket': (extrude([(0, 0), (8, 0), (8, 12), (50, 52), (60, 52), (60, 60), (0, 60)], 0, 20),
                      dict(down=['-y', '+y'], supports=False, goal='strong', say='A bracket under a shelf with books on it. Make it strong.')),
}

if __name__ == '__main__':
    answers = {}
    for name, (tris, answer) in MODELS.items():
        save(name, tris); answers[name] = {**{'supports': None, 'brim': None, 'fits': True, 'spin': False}, **answer}
    json.dump(answers, open(os.path.join(HERE, 'answers.json'), 'w'), indent=1)
    print(f'{len(MODELS)} models')
