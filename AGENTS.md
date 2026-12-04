# AGENTS.md — Pinecone Gallery

Context for anyone (human or coding agent) picking up this project. It records
what the app is for, why it is built the way it is, and the traps that already
cost time. Read it before changing behaviour; update it when you learn something
the code can't say.

## What it is

A native macOS photo viewer that opens folders in place. The gallery uses the
available space for images and keeps filenames and metadata out of the layout.

- Provide a scrollable grid and a full-width, single-photo flow, both with
  vertical and horizontal scrolling.
- Support grids down to one column, with either square thumbnails or justified
  rows that preserve the full image.
- Keep scrolling responsive in large folders and support selection, file
  actions, and undo where applicable.
- Offer quarter-turn viewing with trackpad remapping and hands-free scrolling
  at adjustable speeds, either continuously or one photo or page at a time.
- Publish builds through GitHub and keep personal content out of public files.

Non-goals so far: editing photos, albums, tags, metadata panels, sync, any
import or database. Keep the window chrome minimal; full screen hides it all.

## History (why it looks like this)

- **v1** — SwiftUI `LazyVGrid` / `LazyVStack`. Simple, but scrolling stuttered:
  SwiftUI laid out and decoded cells on the fly.
- **v2** — `NSCollectionView` with a flow layout, hosted in a SwiftUI shell.
  Faster, but: a `scrollWheel` override silently disabled responsive scrolling;
  prefetch spawned ~60 decode tasks per displayed cell; SwiftUI ⇄ AppKit state
  syncing needed one-shot flags and `DispatchQueue.main.async` hacks; the toolbar
  collapsed into `>>` in narrow windows; corrupt files showed as blank tiles;
  "fit" grid mode left ragged gaps; the trackpad mapping for Rotate Left was
  backwards. macOS `open` refocuses a running copy. Quit it before testing a new build.
- **v3 (current)** — pure AppKit, rebuilt around those findings: custom
  collection layout with cached frames, a real image pipeline, responder-chain
  commands shared by menus, toolbar and keys, and an E2E harness that drives the
  real app. Released as 1.0.0.

## Architecture

All code is in `Sources/` (no Xcode project, no dependencies; `make` calls
`swiftc` directly). One window, one controller.

| File | Responsibility |
|---|---|
| `main.swift`, `AppDelegate.swift` | App entry, Open With / Dock drops, Open Recent menu, help links. |
| `MainMenu.swift` | Builds the whole menu bar (`MenuBuilder`); the Photo menu items are reused for the right-click menu. |
| `MainWindowController.swift` | Owns `ViewSettings` (source of truth), `PhotoLibrary`, the gallery and the undo manager. Opening folders, empty states, window title/subtitle, full-screen options. |
| `Commands.swift` | Every command as an `@objc` action on the window controller, plus `validateMenuItem` (titles, checkmarks, enabled state), file operations with undo, Quick Look. |
| `Toolbar.swift` | `NSToolbar` items (segmented groups, size slider, menus, share), `syncToolbar()`. |
| `GalleryViewController.swift` | The collection view: data updates, applying settings, anchor-preserving relayout, prefetch window, keyboard and pinch handling, scroll-wheel remapping, selection helpers, step/page navigation. |
| `GalleryViews.swift` | `GalleryCollectionView` (input forwarding, frame sizing fix), `GalleryScrollView`, `RotatingHostView`, `GalleryRootView` (drag-and-drop). |
| `GalleryLayout.swift` | `NSCollectionViewLayout` adapter around `LayoutEngine`; frames cached per (data, settings, viewport, scale). |
| `LayoutEngine.swift` | Pure geometry, no AppKit: square grid, justified rows, flow; horizontal = transposed vertical. Pixel-snapped; frames sorted so visible ranges are binary searches. Unit-tested. |
| `ImagePipeline.swift` | Off-main decoding with ImageIO thumbnails at size buckets, conversion to BGRA, `NSCache`, request de-duplication, priorities, cancellation. Main-thread API. |
| `PhotoLibrary.swift` | Folder listing (ImageIO-supported types, natural sort, optional recursion, symlinks), parallel header reads for pixel size and EXIF orientation, batched publishing, FSEvents watcher with a header cache for cheap rescans. |
| `PhotoCell.swift` | Layer-only cell: image, selection ring and checkmark, broken-file symbol; adaptive colours (`Palette`). |
| `AutoScroller.swift` | Continuous (display link) and stepped (timer + animation) auto-scroll, loop with fade, display-sleep assertion. |
| `FileOperations.swift` | Trash, put back, move/copy with "name 2.jpg" conflict naming; returns exactly what moved for undo. |
| `StatusViews.swift` | HUD toast (with Undo button) and the empty-state view. |
| `Settings.swift` | `ViewSettings` and its `UserDefaults` persistence. |

Data flow: `PhotoLibrary.onChange` → window controller → `gallery.setPhotos`.
User commands → window controller `update { settings }` → `gallery.apply` →
`syncToolbar()` / `updateTitle()`. The gallery reports selection, position,
double-click, pinch, Delete and Space back through `GalleryDelegate`.

## Invariants and traps

These are the things that broke before. Don't relearn them.

- **Never override `scrollWheel(with:)`** in the scroll view or collection view.
  It disables AppKit responsive scrolling for the whole view and scrolling turns
  janky. Wheel remapping (rotation, horizontal layouts) lives in a local event
  monitor in `GalleryViewController` and only intercepts events that need it.
- **Rotation mapping is derived from view geometry** (`screenToScrollViewMatrix`),
  not hard-coded signs. Only precise (trackpad) deltas are rotated: an external
  mouse sits on the desk, unrotated. Rotate Left = content turned counter-clockwise,
  same as Preview; the user then turns the Mac clockwise.
- **`NSCollectionView` pins its width to the clip view for custom layouts**, as
  if every layout scrolled vertically. `GalleryCollectionView.setFrameSize` sizes
  it from the layout instead; without that, horizontal layouts can't scroll at all.
- **Keyboard focus**: the collection view can't become first responder while
  hidden behind the empty state. `focusGallery()` runs when the gallery appears;
  without it nothing responds to keys until the user clicks.
- **Space and ⌫ / ⌘⌫ are also handled in `handleKeyDown`**, not only as menu key
  equivalents, because key equivalents without ⌘ (and ⌘⌫ in some event paths)
  don't always reach the menu.
- **Decode off the main thread, at display size, into BGRA**
  (`ImagePipeline.displayReady`). Unusual pixel formats otherwise get converted
  on the main thread at first draw. Request sizes go through
  `ImagePipeline.bucket` so nearby sizes share a decode.
- **Prefetch is a sliding window** (`updatePrefetch`), biased to the scroll
  direction, and cancels what scrolls out of range. Never prefetch per cell.
- **Anchor preservation**: every relayout (mode, axis, columns, crop, window
  resize, data change) keeps a photo in place. Flow anchors the top photo with a
  fractional offset; Grid anchors the centre photo; a view at the very top stays
  at the top (`keepStart`). Anchors are only captured when the viewport size is
  settled, because mid-resize the layout may already be recomputed.
- **Corrupt, empty and mislabelled files are excluded at scan time** (no readable
  header → not a photo). Truncated files still show what decodes.
- **Undo restores can arrive across several FSEvents rescans**; the pending
  selection is kept until every restored file is back.
- **`PhotoLibrary.remove`** updates the UI immediately after the app itself moves
  files; the watcher's rescan then finds no difference.
- Destructive commands need an explicit selection; harmless ones (Quick Look,
  Copy, Share, Reveal, Open) fall back to the photo in view in Flow.

## Testing

- `make test` — `Tests/LayoutEngineTests.swift`, ~2.4 million invariant checks
  (no overlaps, rows fill the width, aspect ratios kept, pixel snapping, sorted
  frames, binary-search ranges) across sizes, scales, column counts and both axes.
- `make e2e` — builds the app with `Tests/Harness.swift` compiled in
  (`-D HARNESS`, never shipped) and runs `scripts/e2e/*.txt`. Each line is a
  command: open folders, press shortcuts, click and select, synthetic trackpad
  scrolls, assertions on state, window screenshots, and `perf` runs that measure
  frame pacing and blank tiles with a display link. Results and screenshots land
  in `build/e2e/<scenario>/`. Test photos come from
  `scripts/make-test-photos.py` (synthetic numbered images plus edge cases: EXIF
  rotation, alpha, 16-bit, huge, panorama, corrupt, zero-byte, unicode names,
  symlink, nested folder; plus 3,000 hard links for scale).
- Harness lessons: synthetic scroll events can't target a window (AppKit drops
  them) so they are routed through `routeScrollWheel` like the monitor would;
  key commands are dispatched through the responder chain rather than relying on
  the window being key, because the Mac may be in use while tests run (macOS 14
  activation is cooperative); window capture uses `CGWindowListCreateImage` on
  the app's own window, which needs no Screen Recording permission.
- Reference numbers on an M1 at 60 Hz, 3,000 twelve-megapixel photos: Grid with
  5 columns at 1,000–3,000 pt/s and the justified grid hold 60 fps with zero
  hitches; Flow at 800 pt/s ≈ 59 fps; the worst case (2 columns at 1,500 pt/s)
  ≈ 53 fps with ~6 % late frames. No visible tile was ever blank. If you touch
  the pipeline or layout, rerun `scripts/e2e/08-performance.txt` and compare.
- `scripts/screenshots.txt` regenerates the README screenshots (needs a folder
  named `Sample Photos` under `PINECONE_DATA`; the published ones use Unsplash
  photos from picsum.photos).

## Build, install, release

- `make` / `make run` / `make install` (to `/Applications` or `~/Applications`).
  `make run` kills a running copy first, because `open` would just re-focus it.
- Minimum macOS 13; builds pass `-target …-apple-macos13.0`. APIs newer than 13
  (CADisplayLink on views) are behind `#available` with timer fallbacks.
- `make release` = tests + universal (arm64 + x86_64, `lipo`) + ad-hoc signed zip.
  The app bundle includes the MIT notice. The cask preserves macOS quarantine.
  The README documents source builds and macOS's per-app approval for the
  ad-hoc signed download.
- Releasing a version: bump `CFBundleShortVersionString` (and `CFBundleVersion`)
  in `Resources/Info.plist`, commit, run `scripts/release.sh`. It tags, waits for
  `.github/workflows/release.yml` to attach the zip, then updates
  `Casks/pinecone-gallery.rb` in the `hemkum/homebrew-tap` repository from
  `packaging/homebrew/pinecone-gallery.rb`.
- `make icon` regenerates `Resources/AppIcon.icns` from `scripts/make-icon.swift`
  (a pinecone drawn from photo tiles).

## Repository hygiene

- Canonical repository: https://github.com/hemkum/pinecone-gallery. Start new
  work from its current `main`. When using an older checkout, port reviewed
  changes onto current `main`; do not merge obsolete repository history or
  force-push it. Keep private migration notes and scan evidence in ignored `local/`.
- No personal information in the repo or its history: no real names, personal
  email addresses, local paths, machine names or personal photos. Commits use the
  GitHub no-reply address for `hemkum`. The bundle identifier is
  `io.github.hemkum.pinecone-gallery`. `.claude/` (local agent settings) is ignored.
- Test photos are generated, never committed; screenshots in `docs/` use stock
  photos only.

## Conventions

- Plain AppKit, `@MainActor` UI classes, background work via `OperationQueue` /
  `DispatchQueue` hopping back with `MainActor.assumeIsolated`. Zero compiler
  warnings is the bar.
- Commands are responder-chain actions on `MainWindowController`, validated in
  one place. New commands: add the action, its menu item in `MenuBuilder`, its
  validation case, and the shortcut to the README table.
- Comments state constraints the code can't show; no narration.
- Keep shortcuts consistent with macOS conventions (Preview for rotation, Finder
  for Trash and deselect, Photos for zoom).

## Ideas not done yet

- Sort by date or size; reverse order.
- Animated GIF / HEICS playback in Flow; video files.
- Crossfade transitions for stepped auto-scroll.
- Faster texture upload for very large images (IOSurface-backed decodes) to
  remove the remaining hitches in 1–2 column grids at high speed.
- Magic Mouse in sideways mode (precise but physically unrotated).
- Notarized builds and in-app updates (needs an Apple Developer ID).
