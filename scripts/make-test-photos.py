"""Generate test photos for Pinecone Gallery (no network, no real photos).

Usage: python3 -I scripts/make-test-photos.py <out_dir>   (needs Pillow)
Creates:
  <out>/synthetic/   400 numbered images with cycling aspect ratios and formats,
                     so screenshots show order, cropping and layout at a glance
  <out>/edge/        edge cases: corrupt, zero-byte, mislabelled and non-image
                     files, EXIF rotation, alpha, animated GIF, 16-bit, huge,
                     tiny, panorama, unicode and natural-sort names, a hidden
                     file, a symlink and a nested folder
  <out>/big/         3000 hard links to the synthetic images, for scale tests
  <out>/empty/       an empty folder
"""
import colorsys
import os
import sys

from PIL import Image, ImageDraw, ImageFont

FONT = "/System/Library/Fonts/Helvetica.ttc"
RATIOS = [(3, 2), (2, 3), (4, 3), (3, 4), (16, 9), (9, 16), (1, 1), (4, 1), (1, 3), (5, 4)]


def labeled(w, h, idx, text=None):
    hue = (idx * 0.618034) % 1.0
    r, g, b = colorsys.hsv_to_rgb(hue, 0.55, 0.85)
    top = tuple(int(c * 255) for c in (r, g, b))
    r2, g2, b2 = colorsys.hsv_to_rgb((hue + 0.12) % 1, 0.65, 0.45)
    bottom = tuple(int(c * 255) for c in (r2, g2, b2))
    img = Image.new("RGB", (w, h))
    px = ImageDraw.Draw(img)
    for y in range(0, h, 4):
        t = y / max(h - 1, 1)
        col = tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3))
        px.rectangle([0, y, w, y + 4], fill=col)
    # Border marks so cropping / clipping is visible in screenshots.
    bw = max(4, min(w, h) // 60)
    px.rectangle([0, 0, w - 1, h - 1], outline=(255, 255, 255), width=bw)
    label = text or str(idx)
    size = max(12, int(min(w, h) * 0.35))
    font = ImageFont.truetype(FONT, size)
    box = px.textbbox((0, 0), label, font=font)
    tw, th = box[2] - box[0], box[3] - box[1]
    px.text(((w - tw) / 2 - box[0], (h - th) / 2 - box[1]), label, font=font, fill=(255, 255, 255))
    small = ImageFont.truetype(FONT, max(10, int(min(w, h) * 0.06)))
    px.text((bw * 2, bw * 2), f"{w}x{h}", font=small, fill=(255, 255, 255))
    return img


def synthetic(out):
    os.makedirs(out, exist_ok=True)
    for i in range(1, 401):
        rw, rh = RATIOS[i % len(RATIOS)]
        longest = 1600 if i % 7 else 3200
        if rw >= rh:
            w, h = longest, int(longest * rh / rw)
        else:
            w, h = int(longest * rw / rh), longest
        img = labeled(w, h, i)
        name = f"img_{i:04d}"
        fmt = i % 10
        if fmt == 3:
            img.save(os.path.join(out, name + ".png"))
        elif fmt == 7:
            img.save(os.path.join(out, name + ".webp"), quality=85)
        else:
            img.save(os.path.join(out, name + ".jpg"), quality=88)


def edge(out):
    os.makedirs(out, exist_ok=True)
    sub = os.path.join(out, "nested folder")
    os.makedirs(sub, exist_ok=True)
    # Natural sort: 1, 2, 10 should order numerically.
    for n in (1, 2, 10, 20, 100):
        labeled(1200, 800, n, f"n{n}").save(os.path.join(out, f"photo {n}.jpg"), quality=85)
    # Unicode / spaces in names.
    labeled(1000, 1000, 501, "üñí").save(os.path.join(out, "café ünïcode 写真.jpg"), quality=85)
    # EXIF orientation 6: pixels stored landscape, must display portrait.
    raw = labeled(1200, 800, 502, "EXIF6").rotate(90, expand=True)  # what viewer should show
    stored = raw.rotate(90, expand=True)  # store rotated the other way
    exif = Image.Exif()
    exif[0x0112] = 6
    stored.save(os.path.join(out, "exif_rotated_6.jpg"), quality=85, exif=exif)
    # PNG with alpha.
    rgba = Image.new("RGBA", (800, 800), (0, 0, 0, 0))
    d = ImageDraw.Draw(rgba)
    d.ellipse([50, 50, 750, 750], fill=(255, 120, 0, 200))
    d.text((300, 360), "ALPHA", font=ImageFont.truetype(FONT, 60), fill=(255, 255, 255, 255))
    rgba.save(os.path.join(out, "alpha.png"))
    # Animated GIF.
    frames = [labeled(400, 300, 600 + k, f"G{k}") for k in range(4)]
    frames[0].save(os.path.join(out, "animated.gif"), save_all=True, append_images=frames[1:], duration=300, loop=0)
    # Huge and tiny.
    labeled(12000, 8000, 700, "HUGE").save(os.path.join(out, "huge_12000x8000.jpg"), quality=80)
    labeled(16, 16, 701, "t").save(os.path.join(out, "tiny_16.png"))
    # Extreme panorama.
    labeled(8000, 600, 702, "PANORAMA").save(os.path.join(out, "panorama_8000x600.jpg"), quality=85)
    # TIFF, HEIC (via sips later), 16-bit PNG.
    labeled(900, 1200, 703, "TIFF").save(os.path.join(out, "scan.tiff"))
    gray = labeled(800, 600, 704, "16bit").convert("L")
    img16 = Image.new("I;16", gray.size)
    img16.putdata([v * 257 for v in gray.getdata()])
    img16.save(os.path.join(out, "sixteen_bit.png"))
    # Broken files that must not crash or wedge the app.
    open(os.path.join(out, "zero_bytes.jpg"), "wb").close()
    with open(os.path.join(out, "corrupt.jpg"), "wb") as f:
        f.write(b"\xff\xd8\xff\xe0" + os.urandom(5000))
    with open(os.path.join(out, "truncated.jpg"), "wb") as f:
        good = os.path.join(out, "photo 1.jpg")
        data = open(good, "rb").read()
        f.write(data[: len(data) // 3])
    with open(os.path.join(out, "notes.txt"), "w") as f:
        f.write("not an image\n")
    with open(os.path.join(out, "fake_image.png"), "w") as f:
        f.write("this is text pretending to be a png\n")
    labeled(600, 600, 705, "hidden").save(os.path.join(out, ".hidden.jpg"))
    for k in range(3):
        labeled(1000, 700, 800 + k, f"sub{k}").save(os.path.join(sub, f"nested_{k}.jpg"), quality=85)
    heic_source = os.path.join(out, "photo 2.jpg")
    # HEIC and AVIF via macOS's sips when available (Pillow can't write them).
    os.system(f'sips -s format heic "{heic_source}" --out "{os.path.join(out, "iphone.heic")}" >/dev/null 2>&1')
    link = os.path.join(out, "symlink_to_20.jpg")
    if not os.path.lexists(link):
        os.symlink(os.path.join(out, "photo 20.jpg"), link)


def big(root, count=3000):
    src = os.path.join(root, "synthetic")
    files = sorted(f for f in os.listdir(src) if not f.startswith("."))
    out = os.path.join(root, "big")
    os.makedirs(out, exist_ok=True)
    for i in range(count):
        dest = os.path.join(out, f"big_{i:05d}{os.path.splitext(files[i % len(files)])[1]}")
        if not os.path.exists(dest):
            os.link(os.path.join(src, files[i % len(files)]), dest)


if __name__ == "__main__":
    root = sys.argv[1]
    synthetic(os.path.join(root, "synthetic"))
    edge(os.path.join(root, "edge"))
    big(root)
    os.makedirs(os.path.join(root, "empty"), exist_ok=True)
    print(f"Test photos written to {root}")
