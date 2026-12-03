# Pinecone Gallery

A fast, minimal photo viewer for macOS that opens any folder as it is. No importing, no library, no titles or file info taking up space: just your photos, edge to edge, in a grid or one after another.

[![Pinecone Gallery in action: grid, flow, selection, auto-scroll and sideways mode](docs/demo.webp)](https://github.com/hemkum/pinecone-gallery/releases/download/v1.0.0/pinecone-gallery-demo.mp4)

<sub>Preview at 1.5× speed. Click it for the full one-minute video.</sub>

Finder shows images with names and spacing around them; Photos wants everything imported first. Pinecone Gallery sits in between: point it at a folder and scroll.

## Features

- **Grid**: thumbnails packed with 2-pt gaps, like the iOS Photos app. Crop them to squares, or turn cropping off to see whole photos in justified rows.
- **Flow**: every photo at the full width of the window, one after another with no gaps, for reading a folder top to bottom.
- **Vertical or horizontal scrolling** in both layouts.
- **Sideways mode**: rotate the gallery a quarter turn, stand your MacBook on its side like a book, and get the whole screen's length for each photo. Trackpad swipes are remapped to match.
- **Auto-scroll** for hands-free viewing: glide continuously, or step photo by photo (page by page in Grid), at ten speeds. Loops at the end and keeps the display awake.
- **Select and act**: click, ⌘-click, ⇧-click or drag to select, then Move to Trash (with Undo), Move or Copy to another folder, Quick Look, Share, Reveal in Finder or open in your default editor.
- **Smooth with big folders**: images are decoded off the main thread at the size they are shown, prefetched in the scroll direction and cached. In testing, a folder of 3,000 twelve-megapixel photos scrolls at 60 fps with no blank tiles.
- **Live**: files added, removed or renamed in Finder show up immediately.
- **Every format macOS can read**: JPEG, PNG, HEIC, WebP, AVIF, JPEG XL, TIFF, GIF, BMP, PSD and camera RAW files. Unreadable files are skipped instead of showing as blank tiles.
- Remembers your layout, the last folder and where you were in it.

| | |
|---|---|
| ![Justified grid](docs/screenshots/justified.jpg) | ![Flow](docs/screenshots/flow.jpg) |
| Grid without cropping | Flow |
| ![Selection](docs/screenshots/selection.jpg) | ![Horizontal flow](docs/screenshots/horizontal.jpg) |
| Selecting photos | Horizontal Flow |

## Install

Requires macOS 13 Ventura or later, on Apple silicon or Intel.

### Homebrew

```bash
brew install --cask hemkum/tap/pinecone-gallery
```

### Download

Get `PineconeGallery-<version>.zip` from [Releases](https://github.com/hemkum/pinecone-gallery/releases), unzip it and drag **Pinecone Gallery** to Applications.

The Homebrew and GitHub downloads are ad-hoc signed and currently lack Apple notarization. If Gatekeeper blocks the first launch and you choose to trust the download, try to open the app, then use **System Settings › Privacy & Security › Open Anyway** to approve this app. You can also build it locally from source. [Apple’s launch guidance](https://support.apple.com/en-us/102445).

### Build from source

Needs only the Xcode Command Line Tools (`xcode-select --install`), not Xcode.

```bash
git clone https://github.com/hemkum/pinecone-gallery.git
cd pinecone-gallery
make install
```

`make install` builds the app locally and copies it to `/Applications` or `~/Applications`.

## Using it

Open a folder with **⌘O**, by dragging it onto the window or the Dock icon, or from Finder with **Open With › Pinecone Gallery** (works on folders and on single images, which open their folder at that photo). From a terminal:

```bash
open -a "Pinecone Gallery" ~/Pictures/Trip
```

Double-click a photo (or press Return) to switch between Grid and Flow at that photo. Pinch on the trackpad to zoom the grid; pinching out past one column opens Flow.

### Sideways mode

Choose **View › Rotate Left** (⌘L) or **Rotate Right** (⌘R), then turn the Mac the other way: after Rotate Left, turn it clockwise so the left edge of the screen is at the top. Swipe on the trackpad in the direction that looks natural; the gallery maps it. A mouse wheel keeps working as usual. Choose the same command again to go back.

### Keyboard shortcuts

| Keys | Action |
|---|---|
| ⌘O | Open a folder |
| ⌘1 / ⌘2 | Grid / Flow |
| ⌘3 / ⌘4 | Scroll vertically / horizontally |
| ⌘5 | Square thumbnails on or off |
| ⌘+ / ⌘− | Bigger / smaller thumbnails |
| ⌘L / ⌘R | Rotate left / right (again to undo) |
| Space | Start or stop auto-scroll |
| ⌘] / ⌘[ | Auto-scroll faster / slower |
| Return, double-click | Switch Grid ⇄ Flow at this photo |
| ↓ ↑ (Flow) | Next / previous photo |
| Arrows (Grid) | Move the selection; ⇧ extends it |
| Page Up / Page Down, Home / End | Scroll by a screen, to the start or end |
| ⌘A / ⌥⌘A / Esc | Select all / deselect |
| ⌫ or ⌘⌫ | Move selected photos to the Trash |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘C | Copy (paste in Finder to copy the files) |
| ⌘Y | Quick Look |
| ⌘↓ | Open in your default app |
| ⇧⌘R | Reveal in Finder |
| ⌃⌘F | Full screen (toolbar and menu bar hide) |

Commands that don't change files (Quick Look, Copy, Share, Reveal, Open) act on the selection, or in Flow on the photo you're looking at. Trash and Move need an explicit selection.

## Privacy

Pinecone Gallery reads the folders you open and stores your preferences, recent folders and viewing position locally. It does not send analytics or upload your photos. It moves or copies files only when you request a file action. **Move to Trash** uses the system Trash. **Share** passes your selected photos to the macOS sharing service you choose. **Help** and **Report an Issue** open GitHub in your browser.

## Development

```bash
make            # build build/Pinecone Gallery.app for this Mac
make run        # build and launch
make test       # layout engine unit tests
make e2e        # end-to-end UI scenarios with screenshots and frame timing
make release    # universal zip in dist/
```

`scripts/demo/make-demo.sh` re-records the demo video and the README preview from `scripts/demo/demo.txt`.

The code is plain AppKit in `Sources/`, no dependencies and no Xcode project. [AGENTS.md](AGENTS.md) explains the architecture, the design decisions and the traps worth knowing before changing anything.

See [Contributing](CONTRIBUTING.md) for bug reports and changes, and [Security](SECURITY.md) for private vulnerability reporting.

## License

[MIT](LICENSE)
