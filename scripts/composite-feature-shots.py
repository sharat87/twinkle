# For scripts/ci-feature-shots.sh: on GitHub's Macs, screencapture gets
# Twinkle's window but not the page in it (WebKit draws pages in another
# process, and those Macs have no GPU). So this lays WebKit's own picture of
# the page at the same moment (debug/<shot>-page.png, from debug.sh) into the
# window capture (<shot>.png), keeping what Twinkle drew over the page (hint
# labels, the container picker) from the capture.
#   python3 scripts/composite-feature-shots.py <folder with shots> <out folder>
import json, re, sys, os
from PIL import Image, ImageChops
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
for f in sorted(os.listdir(src)):
    if not f.endswith(('-light.png', '-dark.png')): continue
    base = f[:-4]
    cap = Image.open(os.path.join(src, f)).convert('RGBA')
    pagef = os.path.join(src, 'debug', base + '-page.png')
    statef = os.path.join(src, 'debug', base + '-state.json')
    if not os.path.exists(pagef) or not os.path.exists(statef):
        cap.save(os.path.join(dst, f)); print(f, 'no page'); continue
    try: page = Image.open(pagef).convert('RGBA')
    except Exception as e:
        cap.save(os.path.join(dst, f)); print(f, 'bad page', e); continue
    st = json.load(open(statef))
    x, y, w, h = map(float, re.findall(r'-?[\d.]+', st['pageFrame']))
    if (page.getcolors(4) or [None, None]).__len__() <= 1:
        # Nothing loaded yet (the container picker asks first): keep the capture.
        cap.save(os.path.join(dst, f)); print(f, 'blank page'); continue
    # The page sits at the window's left, under the address row: its
    # bottom-left corner (the captures are 1x on GitHub's Macs).
    # The tab list (241 points) covers the web view's right part.
    page = page.crop((0, 0, min(page.width, cap.width - 241), page.height))
    pw, ph = page.size
    left, top = int(x), cap.height - int(y) - ph
    region = cap.crop((left, top, left + pw, top + ph))
    # The blank the page left: the commonest colour in that region.
    colors = region.getcolors(pw * ph)
    blank = max(colors)[1]
    solid = Image.new('RGBA', region.size, blank)
    diff = ImageChops.difference(region, solid).convert('L').point(lambda v: 255 if v > 24 else 0)
    merged = Image.composite(region, page, diff)
    out = cap.copy(); out.paste(merged, (left, top))
    out.save(os.path.join(dst, f))
    print(f, 'page', page.size, 'at', (left, top), 'blank', blank)
