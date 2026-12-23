# Strata Slicer releases

Downloads of [Strata Slicer](https://github.com/iamalextodoran/strata-slicer), the AI-driven 3D-print slicer for Mac.

Get the latest disk image from [Releases](https://github.com/iamalextodoran/strata-slicer-releases/releases/latest), open it and
drag Strata Slicer to Applications. You need a Mac with Apple silicon and macOS 26. Strata isn't notarized by Apple yet, so the
first time, run this in Terminal:

```
xattr -dr com.apple.quarantine "/Applications/Strata Slicer.app"
```

## Before you print

Strata Slicer is free software and comes with no warranty, to the extent the law allows. It writes instructions that heat and move a
real machine. Check the printer's size, temperatures and start G-code, look through the preview, and stay with the printer, above
all for the first print with a new printer, material or version. A wrong setting can damage a printer or cause burns or fire.

Strata updates itself from here. The source code, the license (AGPL 3.0) and bug reports are in
[iamalextodoran/strata-slicer](https://github.com/iamalextodoran/strata-slicer).
