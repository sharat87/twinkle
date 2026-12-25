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

# In the window's points from its top left (the shots are 1x): x0, y0, x1, y1,
# given p, the page's width (where the tab list starts, which varies), and w,
# the window's. "float" is the floating list of a screen shot (float_rect).
SPOTS = {
    'containers': lambda p, w: [(80, 6, 168, 34)],
    'copy-cookies': lambda p, w: [(80, 6, 140, 34), (6, 84, 360, 212)],
    'tracking-parameters': lambda p, w: [(178, 6, p - 76, 34), (20, 140, 230, 210)],
    'gpc': lambda p, w: [(40, 432, 260, 460)],
    'status-code': lambda p, w: [(p - 158, 6, p - 4, 34)],
    'monospace': lambda p, w: [(178, 6, p - 76, 34)],
    'zoom': lambda p, w: [(p + 24, 528, w - 24, 556)],
    'idle-tabs': lambda p, w: [(p + 2, 6, w - 2, 230)],
    'tab-list': lambda p, w: [(p + 2, 6, w - 2, 230)],
    'recent-tabs': lambda p, w: ['float'],
    'address-bar': lambda p, w: ['float'],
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
        # The floating list, as it was on screen. (Not by what differs from
        # the window alone: where the list's background matches the blank
        # page, the page would show through.)
        box = float_rect(st, base.rsplit('-', 1)[0], cap)
        if box:
            out.paste(screen.crop(box), box[:2])
    return out, f'page {page.size} at {(left, top)}'


def float_rect(st, slug, cap):
    sw = (st.get('switcher') or {}).get('panel') if slug == 'recent-tabs' else None
    if sw:
        x, y, w, h = map(float, re.findall(r'-?[\d.]+', sw))
        return (int(x), int(cap.height - y - h), int(x + w), int(cap.height - y))
    if slug == 'address-bar':
        # Under the address field, which ends 76 points short of the page's edge.
        return (172, 40, page_width(st, cap) - 76, 156)
    return None


def page_width(st, cap):
    m = re.findall(r'-?[\d.]+', st.get('pageFrame', ''))
    return int(float(m[2])) if len(m) == 4 else cap.width - 171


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
    statef = os.path.join(src, 'debug', base + '-state.json')
    st = json.load(open(statef)) if os.path.exists(statef) else {}
    boxes = []
    spots = SPOTS.get(slug)
    for b in (spots(page_width(st, raw), raw.width) if spots else []):
        if b == 'float':
            b = float_rect(st, slug, raw)
            if b is None:
                continue
        boxes.append(b)
    if boxes:
        out = spotlight(out, boxes, look)
    out.save(os.path.join(dst, f))
    print(f, note, 'spot', boxes)
