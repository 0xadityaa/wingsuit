"""python3 -B bench/h2h/track_c_scroll_matrix.py"""

from random import Random
import tempfile
from pathlib import Path
from headless import node, probe, emit
from common import stats

rng = Random(803)
width, height = 640, 360
stride = width * 4
page = b"".join(
    bytes([v, v, v, 255]) * 8
    for y in range(460)
    for x in range(80)
    for v in [rng.randrange(20, 200) if y % 18 < 10 and rng.random() < 0.6 else 245]
)
before = page[: stride * height]


def pane(w, h, shift, left=None):
    buf = bytearray(before)
    x = ((width - w) // 2 if left is None else left) * 4
    for y in range((height - h) // 2, (height + h) // 2):
        i = y * stride + x
        j = i + shift * stride
        buf[i : i + w * 4] = page[j : j + w * 4]
    return bytes(buf)


def box(buf, x, y, w, h, v):
    buf = bytearray(buf)
    for row in range(y, y + h):
        i = row * stride + x * 4
        buf[i : i + w * 4] = bytes([v, v, v, 255]) * w
    return bytes(buf)


pairs = {
    f"{w}x{h}/{d}": (before, pane(w, h, d))
    for w, h in [(640, 360), (480, 360), (320, 360), (160, 360), (200, 150)]
    for d in [33, 47, 71, 100]
}
dim = before.translate(bytes(v // 2 if v < 255 else v for v in range(256)))
negative = dict(
    still=(before, before),
    opposite=(pane(640, 360, 47), before),
    modal=(before, box(dim, 210, 120, 220, 120, 250)),
    dim=(before, dim),
    wrong_pane=(before, pane(240, 360, 47, 0)),
)
for x in [320, 332]:
    negative[f"stationary_cursor_{x}"] = tuple(
        box(b, x, 180, 10, 18, 0) for b in (before, dim)
    )
rows = before[: 18 * stride] * 20
negative["repeating_rows"] = (rows, rows[9 * stride :] + rows[: 9 * stride])
pairs.update(negative)
files = {
    f"{i}.{k}": buf
    for i, pair in enumerate(pairs.values())
    for k, buf in enumerate(pair)
}
with tempfile.TemporaryDirectory() as tmp:
    for name, buf in files.items():
        (Path(tmp) / name).write_bytes(buf)
    sky = node(
        """
const {compare}=require('./app/controls/outcome'),fs=require('fs')
const frame=p=>({width:640,height:360,bytes:fs.readFileSync(p)})
console.log(JSON.stringify(rows.map(p=>{
  const a=frame(p+'.0'),b=frame(p+'.1'),start=performance.now()
  const moved=compare(a,b,{x:500,y:500,dy:600})
  return [moved,performance.now()-start]
})))""",
        [f"{tmp}/{i}" for i in range(len(pairs))],
    )
lines = probe(
    "for i in 0.."
    + str(len(pairs))
    + """u64 {
    let .Ok(a) = try std.sys.Fs.read("$i.0") else { return 1u8 }
    let .Ok(b) = try std.sys.Fs.read("$i.1") else { return 1u8 }
    let start = std.sys.Clock.now()
    let result = vision.verify_vertical_scroll(a.view_of(),b.view_of(),640u64,360u64,true,150)
    let ns = std.sys.Clock.now()-start
    std.sys.Stdio.eprintln("${result.moved} $ns")
}""",
    files=files,
)
wing = [(v == "true", int(ns) / 1e6) for v, ns in map(str.split, lines)]


def summary(values):
    decisions = {name: v for name, (v, _) in zip(pairs, values, strict=True)}
    return dict(
        noticed=sum(v is True for k, v in decisions.items() if k not in negative),
        false_positives=sum(decisions[k] is True for k in negative),
        unknown=list(decisions.values()).count(None),
        ms=stats([ms for _, ms in values]),
        decisions=decisions,
    )


emit(
    dict(
        positive=20,
        negative=len(negative),
        note="Identical seeded grayscale RGBA, centered full-height width fractions and 200x150. Down at center. Cursor over dimming. Periodic phase change is ambiguous. Only true counts as proof. Timings exclude IO.",
        opensky=summary(sky),
        wingsuit=summary(wing),
    )
)
