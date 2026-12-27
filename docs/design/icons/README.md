# Icons

The app's own glyphs, for what SF Symbols has no fitting shape. Each has one source, the SVG file in [Sources/GitBonsai/Resources/Icons](../../../Sources/GitBonsai/Resources/Icons), which the app loads from its resource bundle and tints. [NSImage+Icons.swift](../../../Sources/GitBonsai/NSImage+Icons.swift) names them next to the SF Symbols in use, so both read the same in code (`.laptop`, `.cloud`). A new icon needs its file there and a constant in that extension.

24×24, line width 1.6, round caps and joins, monochrome in #2a241e. Only the shape counts: the app replaces the color with the one the glyph has in its place (`ink`, `inkMuted`, a state's color), in light and dark. Every file keeps the full 24×24 box, since it is scaled to the glyph's box (14, 16 or 18 pt, see `icon` in [tokens.json](../tokens.json)).

## Worktrees

| File | Meaning |
|---|---|
| bonsai-main.svg | Main worktree: tree with three crowns in a flat bowl |
| bonsai-linked.svg | Linked worktree: young tree with one crown in a small bowl; also the glyph in a branch label for "checked out in another worktree" |
| bonsai-locked.svg | Locked worktree: bowl with a band |
| bonsai-detached.svg | Detached HEAD: shoot in a water glass, without bowl |
| bonsai-prunable.svg | Missing (prunable): bare shoot |

## Git objects and changes

| File | Meaning |
|---|---|
| stash-bowl.svg | Stash: an empty bonsai bowl where something is parked; sidebar row, popover, toolbar (Stash, Pop) |
| laptop.svg | Local: laptop with an open screen; in branch labels and the header of the sidebar's Local section (the SF Symbol `laptopcomputer` has a filled screen) |
| pencil.svg | Changed files and editing a message (the shaft of the SF Symbol `pencil` is a single stroke and reads too thin next to the other glyphs) |

## Diff options

| File | Meaning |
|---|---|
| wrap-lines.svg | Wrap lines: lines of text, the second of which turns back at the right edge |
| ignore-whitespace.svg | Ignore whitespace: the sign for a space, struck through |

## Pull requests

In the shapes GitHub uses for them: the base branch on the left, the head on the right.

| File | Meaning |
|---|---|
| pull-request-open.svg | Open: the head's tip points back into the base |
| pull-request-draft.svg | Draft: the head is dashed |
| pull-request-closed.svg | Closed without merging: the head is crossed out |
| pull-request-merged.svg | Merged: the head joins the base |

## Empty state

`empty-state-bonsai.svg` in this folder is a reference drawing, not a glyph: a bonsai in a bowl, the trunk in the S curves of the graph strands; 210×216, lines 1.5 (branches 2, trunk 3). The app draws the same paths in code (`EmptyStateView`, `BonsaiArtView`), because its lines keep their width at every size. Only in the background of empty states, bottom right, in `ink` at 7 % opacity.
