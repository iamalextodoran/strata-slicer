#!/usr/bin/env python3
"""Sets how a disk image's window looks: the picture, and where the icons are.
  tools/dmg-window.py /Volumes/NAME     a mounted, writable disk image with .background/installer.tiff, the app and Applications

Finder keeps this in a .DS_Store. It's written here directly, so making a release needs no Finder, no permission to control it
and nothing to install. The sizes match InstallerPicture in app/Sources/Strata/Installer.swift."""
import ctypes, plistlib, struct, sys
from ctypes import byref, c_char_p, c_int, c_long, c_ubyte, c_void_p

WIDTH, HEIGHT, TITLE_BAR = 680, 440, 32
ICONS = {'Strata Slicer.app': (176, 214), 'Applications': (504, 214)}
ICON_SIZE, TEXT_SIZE = 112, 12


def alias_and_bookmark(path):
    """The two ways Finder points at the picture. Only macOS can make them."""
    cs = ctypes.CDLL('/System/Library/Frameworks/CoreServices.framework/CoreServices')
    cf = ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
    ref, handle = (c_ubyte * 80)(), c_void_p()
    cs.FSPathMakeRef.argtypes = [c_char_p, c_void_p, c_void_p]
    cs.FSNewAlias.argtypes = [c_void_p, c_void_p, c_void_p]
    cs.GetAliasSize.argtypes, cs.GetAliasSize.restype = [c_void_p], c_long
    if cs.FSPathMakeRef(path.encode(), ref, None) or cs.FSNewAlias(None, ref, byref(handle)): sys.exit(f"Couldn't make an alias to {path}.")
    alias = ctypes.string_at(ctypes.cast(handle, ctypes.POINTER(c_void_p))[0], cs.GetAliasSize(handle))
    cf.CFURLCreateFromFileSystemRepresentation.argtypes, cf.CFURLCreateFromFileSystemRepresentation.restype = [c_void_p, c_char_p, c_long, c_ubyte], c_void_p
    cf.CFURLCreateBookmarkData.argtypes, cf.CFURLCreateBookmarkData.restype = [c_void_p, c_void_p, ctypes.c_ulong, c_void_p, c_void_p, c_void_p], c_void_p
    cf.CFDataGetLength.argtypes, cf.CFDataGetLength.restype = [c_void_p], c_long
    cf.CFDataGetBytePtr.argtypes, cf.CFDataGetBytePtr.restype = [c_void_p], c_void_p
    url = cf.CFURLCreateFromFileSystemRepresentation(None, path.encode(), len(path.encode()), 0)
    data = cf.CFURLCreateBookmarkData(None, url, 0, None, None, None)
    if not data: sys.exit(f"Couldn't make a bookmark to {path}.")
    return alias, ctypes.string_at(cf.CFDataGetBytePtr(data), cf.CFDataGetLength(data))


def record(name, code, kind, value):
    text = name.encode('utf-16-be')
    if kind == b'blob': value = struct.pack('>I', len(value)) + value
    return (name.lower(), code), struct.pack('>I', len(text) // 2) + text + code + kind + value


def ds_store(records):
    """One B-tree leaf in a buddy-allocated file. Places count from byte 4, and carry the size as a power of two in the low bits."""
    page = struct.pack('>II', 0, len(records)) + b''.join(r for _, r in sorted(records))
    if len(page) > 4096: sys.exit('Too much for one page of the .DS_Store.')
    tree = struct.pack('>IIIII', 2, 0, len(records), 1, 4096)                      # the leaf is block 2
    blocks = [0x800 | 11, 0x20 | 5, 0x1000 | 12]                                   # this table, the tree, the leaf
    free = {n: [1 << n] for n in [6, 7, 8, 9, 10] + list(range(13, 31))}
    table = struct.pack('>II', len(blocks), 0) + struct.pack('>256I', *blocks, *[0] * (256 - len(blocks)))
    table += struct.pack('>I', 1) + b'\x04DSDB' + struct.pack('>I', 1)
    for n in range(32): places = free.get(n, []); table += struct.pack(f'>I{len(places)}I', len(places), *places)
    out = bytearray(4 + 0x2000)
    out[0:36] = struct.pack('>I4sIII', 1, b'Bud1', 0x800, 0x800, 0x800) + bytes(16)
    out[4 + 0x20:4 + 0x20 + len(tree)] = tree
    out[4 + 0x800:4 + 0x800 + len(table)] = table
    out[4 + 0x1000:4 + 0x1000 + len(page)] = page
    return bytes(out)


def main(volume):
    alias, bookmark = alias_and_bookmark(volume + '/.background/installer.tiff')
    window = {'WindowBounds': f'{{{{240, 240}}, {{{WIDTH}, {HEIGHT + TITLE_BAR}}}}}', 'ShowSidebar': False, 'ContainerShowSidebar': False, 'ShowToolbar': False,
              'ShowStatusBar': False, 'ShowPathbar': False, 'ShowTabView': False, 'PreviewPaneVisibility': False, 'SidebarWidth': 0}
    icons = {'viewOptionsVersion': 1, 'backgroundType': 2, 'backgroundImageAlias': alias, 'backgroundColorRed': 0.07, 'backgroundColorGreen': 0.06, 'backgroundColorBlue': 0.07,
             'iconSize': float(ICON_SIZE), 'textSize': float(TEXT_SIZE), 'gridSpacing': 100.0, 'gridOffsetX': 0.0, 'gridOffsetY': 0.0, 'scrollPositionX': 0.0, 'scrollPositionY': 0.0,
             'arrangeBy': 'none', 'labelOnBottom': True, 'showIconPreview': True, 'showItemInfo': False}
    binary = lambda d: plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
    records = [record('.', b'bwsp', b'blob', binary(window)), record('.', b'icvp', b'blob', binary(icons)), record('.', b'pBBk', b'blob', bookmark),
               record('.', b'vSrn', b'long', struct.pack('>I', 1)), record('.', b'icvl', b'type', b'icnv')]
    records += [record(name, b'Iloc', b'blob', struct.pack('>IIII', x, y, 0xFFFFFFFF, 0xFFFF0000)) for name, (x, y) in ICONS.items()]
    with open(volume + '/.DS_Store', 'wb') as f: f.write(ds_store(records))


if len(sys.argv) != 2 or sys.argv[1] in ('-h', '--help'): sys.exit(__doc__)
main(sys.argv[1].rstrip('/'))
