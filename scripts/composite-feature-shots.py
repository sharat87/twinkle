# For scripts/ci-feature-shots.sh, two steps for each shot in <src>, written
# to <dst>:
#
# 1. The page. On GitHub's Macs, screencapture gets Twinkle's window but not
#    the page in it (WebKit draws pages in another process, and those Macs
#    have no GPU). So this lays WebKit's own picture of the page at the same
#    moment (debug/<shot>-page.png, from debug.sh) into the window capture,
#    keeping what Twinkle drew over the page (hint labels, the container
#    picker). For shots of the screen (with the address suggestions or the
#    ⌃Tab list floating over the window), debug/<shot>-window.png is the
#    window alone: the page goes into that, and whatever differs on screen
#    (the floating list) goes back on top, so the page never shows through it.
#
# 2. The spotlight. SPOTS below names the part of a shot that the feature is
#    about; the rest is dimmed a little and the part gets an orange outline.
#
#   python3 scripts/composite-feature-shots.py <src folder> <dst folder>
import json, re, sys, os
from PIL import Image, ImageChops, ImageDraw

# In the window's points from its top left (the shots are 1x): x0, y0, x1, y1.
# "float" is the floating list of a screen shot, found by what differs.
SPOTS = {
    'containers': [(80, 6, 168, 34)],
    'copy-cookies': [(80, 6, 140, 34), (6, 84, 360, 212)],
    'tracking-parameters': [(180, 6, 600, 34), (20, 140, 230, 210)],
    'gpc': [(40, 432, 260, 460)],
    'status-code': [(518, 6, 670, 34)],
    'monospace': [(180, 6, 600, 34)],
    'zoom': [(690, 530, 830, 556)],
    'idle-tabs': [(674, 6, 840, 230)],
    'tab-list': [(674, 6, 840, 230)],
    'recent-tabs': ['float'],
    'address-bar': ['float'],
}
ORANGE = {'light': (232, 96, 28, 255), 'dark': (240, 122, 58, 255)}


def paste_page(cap, src, base):
    pagef = os.path.join(src, 'debug', base + '-page.png')
    statef = os.path.join(src, 'debug', base + '-state.json')
    if not os.path.exists(pagef) or not os.path.exists(statef):
        return cap, 'no page'
    try:
        page = Image.open(pagef).convert('RGBA')
    except Exception as e:
        return cap, f'bad page {e}'
    if len(page.getcolors(4) or [None, None]) <= 1:
        # Nothing loaded yet (the container picker asks first).
        return cap, 'blank page'
    st = json.load(open(statef))
    x, y, w, h = map(float, re.findall(r'-?[\d.]+', st['pageFrame']))
    wonlyf = os.path.join(src, 'debug', base + '-window.png')
    screen = None
    if os.path.exists(wonlyf):
        wonly = Image.open(wonlyf).convert('RGBA')
        if wonly.size == cap.size:
            screen, cap = cap, wonly
    # The page sits at the window's left, under the address row: its
    # bottom-left corner.
    pw, ph = page.size
    left, top = int(x), cap.height - int(y) - ph
    region = cap.crop((left, top, left + pw, top + ph))
    # The blank the page left: the commonest colour in that region. Every
    # pixel that isn't exactly that colour was drawn by Twinkle (or is a
    # native page, like an error), so it stays.
    blank = max(region.getcolors(pw * ph))[1]
    solid = Image.new('RGBA', region.size, blank)
    drawn = ImageChops.difference(region, solid).convert('L').point(lambda v: 255 if v else 0)
    out = cap.copy()
    out.paste(Image.composite(region, page, drawn), (left, top))
    if screen is not None:
        # What's on screen but not in the window: the floating list (and the
        # desktop at the window's rounded corners).
        moved = ImageChops.difference(screen, cap).convert('L').point(lambda v: 255 if v > 8 else 0)
        out = Image.composite(screen, out, moved)
    return out, f'page {page.size} at {(left, top)}'


def float_box(src, base, cap):
    wonlyf = os.path.join(src, 'debug', base + '-window.png')
    if not os.path.exists(wonlyf):
        return None
    wonly = Image.open(wonlyf).convert('RGBA')
    if wonly.size != cap.size:
        return None
    diff = ImageChops.difference(cap, wonly).convert('L').point(lambda v: 255 if v > 8 else 0)
    # Leave out the window's rounded corners, where the desktop shows.
    d = ImageDraw.Draw(diff)
    for x, y in [(0, 0), (cap.width - 14, 0), (0, cap.height - 14), (cap.width - 14, cap.height - 14)]:
        d.rectangle((x, y, x + 14, y + 14), fill=0)
    return diff.getbbox()


def spotlight(img, boxes, look):
    dim = Image.new('RGBA', img.size, (0, 0, 0, 90 if look == 'light' else 120))
    hole = Image.new('L', img.size, 255)
    d = ImageDraw.Draw(hole)
    for b in boxes:
        d.rounded_rectangle(b, radius=7, fill=0)
    out = Image.composite(Image.alpha_composite(img, dim), img, hole)
    ring = ImageDraw.Draw(out)
    for x0, y0, x1, y1 in boxes:
        ring.rounded_rectangle((x0 - 2, y0 - 2, x1 + 2, y1 + 2), radius=8, outline=ORANGE[look], width=3)
    return out


src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
for f in sorted(os.listdir(src)):
    if not f.endswith(('-light.png', '-dark.png')):
        continue
    base = f[:-4]
    slug, look = base.rsplit('-', 1)
    raw = Image.open(os.path.join(src, f)).convert('RGBA')
    out, note = paste_page(raw, src, base)
    boxes = []
    for b in SPOTS.get(slug, []):
        if b == 'float':
            b = float_box(src, base, raw)
            if b is None:
                continue
        boxes.append(b)
    if boxes:
        out = spotlight(out, boxes, look)
    out.save(os.path.join(dst, f))
    print(f, note, 'spot', boxes)
