#pragma once

/// Turns a CAD file into triangles: a file for each solid in `folder`, and their names in names.json. Returns what the program exits
/// with: 0 when it worked, 3 for a file it can't read, 4 for one without solids, 5 for anything else.
int read_cad(const char *from, const char *folder);
