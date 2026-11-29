"""Bake the original white-gown edition from its transparent animation drawings."""
import json
import subprocess
import tempfile
from concurrent.futures import ProcessPoolExecutor
from functools import lru_cache
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

from build import ACTIONS, ROOT, between, motion_path, pack, premult, straight

MASTER = ROOT / "素材/原版"
OUT = MASTER / "动作"
# The original pet uses the shared 164 × 192 stage at 150% of its logical scale (246 × 288 pt = 492 × 576 px @2x Retina).
SCALE = 3.0
WIDTH, HEIGHT = round(164 * SCALE), round(192 * SCALE)
SEATED = {"typing", "thinking", "thinking-review", "thinking-wait", "review", "waiting", "cheek-rest"}

# Each entry is a sheet, generated contact drawings (0–3 in A, 4–7 in B),
# exposure times in ms, and the height of the character within the logical stage.
POSES = {
    "idle": ("portrait", [0, 4], [3050, 145], 186),
    "thinking": ("desk", [0, 4], [2580, 165], 159),
    "thinking-wait": ("desk", [1, 4, 1], [1980, 155, 540], 159),
    "thinking-review": ("desk", [5, 0], [1010, 490], 159),
    "cheek-rest": ("desk", [0, 5, 4], [840, 920, 160], 159),
    "review": ("desk", [0, 5], [480, 1050], 159),
    "waiting": ("desk", [1, 5, 1], [1500, 400, 420], 159),
    "typing": ("desk", [2, 6, 3, 7], [132, 85, 132, 85], 159),
    "walking-left": ("stride", [0, 4, 1, 5], [185, 155, 185, 155], 179),
    "running-left": ("stride", [2, 7, 6, 3], [120, 98, 120, 98], 149),
    "peek-left": ("extras", [0, 4], [950, 680], 174),
    "perch-dangle": ("extras", [2, 6], [590, 590], 157),
    "tail-groom": ("extras", [1, 5], [720, 490], 150),
    "failed": ("extras", [3, 7, 3], [300, 610, 210], 176),
    "jumping": ("air", [4, 0, 4], [175, 400, 155], 151),
    "falling": ("air", [1, 5], [280, 280], 153),
    "landing": ("air", [2, 6], [250, 380], 124),
    "dangling": ("air", [3, 7], [620, 640], 174),
    "reading": ("leisure", [0, 4, 0], [1100, 530, 400], 155),
    "perch-read": ("leisure", [4, 0], [860, 1320], 157),
    "tea": ("leisure", [1, 5, 1], [550, 720, 390], 158),
    "napping": ("leisure", [2, 6], [2020, 2010], 104),
    "tail-hug": ("leisure", [3, 7], [1030, 820], 151),
    "waving": ("social", [0, 4, 0, 4], [260, 220, 240, 240], 180),
    "stretching": ("social", [1, 5], [820, 1040], 184),
    "yawning": ("social", [2, 6], [1080, 710], 177),
    "butterfly": ("social", [3, 7], [860, 920], 143),
}
for movement in ("walking", "running", "peek"):
    POSES[movement + "-right"] = POSES[movement + "-left"]


@lru_cache(maxsize=6)
def cut_sheet(name):
    """Assign connected artwork to its pose before cropping, including crossing hems."""
    pixels = np.asarray(Image.open(MASTER / "原画" / (name + ".png")).convert("RGBA"))
    alpha = pixels[:, :, 3]
    _, labels, stats, centers = cv2.connectedComponentsWithStats((alpha > 28).astype("uint8"))
    single = name.startswith("portrait")
    count = 1 if single else 4
    main = sorted(range(1, len(stats)), key=lambda i: stats[i, 4], reverse=True)[:count]
    if not single:
        main.sort(key=lambda i: centers[i, 1])
        main = sorted(main[:2], key=lambda i: centers[i, 0]) + sorted(main[2:], key=lambda i: centers[i, 0])
    groups = [[i] for i in main]
    for i in range(1, len(stats)):
        if i in main or stats[i, 4] < 24:
            continue
        owner = min(range(count), key=lambda j: np.linalg.norm(centers[i] - centers[main[j]]))
        groups[owner].append(i)
    result = []
    for group in groups:
        keep = cv2.dilate(np.isin(labels, group).astype("uint8"), np.ones((7, 7), np.uint8))
        rgba = pixels.copy()
        rgba[:, :, 3] *= keep
        image = Image.fromarray(rgba)
        result.append(image.crop(image.getbbox()))
    return result


def drawing(source, index):
    name = source + ("-b" if index >= 4 else "")
    return cut_sheet(name)[0 if source == "portrait" else index % 4]


def place(action, source, index, height):
    im = drawing(source, index)
    if action.endswith("-right"):
        im = im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    ratio = min(height * SCALE / im.height, 154 * SCALE / im.width)
    w, h = round(im.width * ratio), round(im.height * ratio)
    frame = Image.new("RGBA", (WIDTH, HEIGHT))
    frame.paste(im.resize((w, h), Image.Resampling.LANCZOS), ((WIDTH - w) // 2, HEIGHT - h - round(4 * SCALE)))
    return np.array(frame)


def lock_seat(image, anchor):
    # Use one photographed skirt and feet for every task frame. The short blend
    # begins below both hands and the keyboard; preserve premultiplied alpha.
    band = np.clip((np.arange(HEIGHT, dtype=np.float32) - 130 * SCALE) / (2.7 * SCALE), 0, 1)[:, None, None]
    return straight(premult(image) * (1 - band) + premult(anchor) * band)


def layers(frames, action):
    # Narrow secondary regions follow the silhouette on both sides of the white dress.
    # The body underlaps adjoining regions by two pixels to protect antialiased joints.
    alpha = np.maximum.reduce([f[:, :, 3] for f in frames])
    x, y, w, h = cv2.boundingRect((alpha > 18).astype("uint8"))
    polygons = {
        "hair": [(0.14,.15),(.39,.10),(.37,.38),(.23,.51),(.13,.43)],
        "wing": [(.00,.33),(.20,.28),(.26,.42),(.18,.57),(.00,.64)],
        "sleeve": [(.63,.33),(.78,.32),(.86,.59),(.69,.65)],
        "hem": [(.03,.82),(.40,.79),(.64,.84),(.99,.81),(.99,1),(.02,1)],
    }
    if action in SEATED:
        # The feet, tail tip and skirt below this line use the common seated drawing.
        lower = (round(134.2 * SCALE) - y) / h
        polygons["hem"] = [(0, lower), (1, lower), (1, 1), (0, 1)]
    if action == "idle":
        polygons["buddy"] = [(.79,.11),(.98,.11),(.98,.20),(.79,.20)]
    labels = np.zeros((HEIGHT, WIDTH), np.uint8)
    for i, points in enumerate(polygons.values(), 1):
        vertices = [(round(x + (1-u if action.endswith("-right") else u)*w), round(y+v*h)) for u,v in points]
        cv2.fillPoly(labels, [np.array(vertices, np.int32)], i)
    result = []
    for i, role in enumerate(["body", *polygons]):
        mask = cv2.dilate((labels == i).astype("uint8"), np.ones((3, 3), np.uint8))
        planes = []
        fixed = role == "hem" and action in SEATED
        for frame in frames[:1] if fixed else frames:
            plane = frame.copy()
            plane[:, :, 3] *= mask
            planes.append(plane)
        part = pack(role, planes, action, OUT, SCALE)
        if part:
            if role == "sleeve":
                part["path"] = motion_path("hands", action)
            if fixed:
                part["path"] = [[0, 0, 0, 1], [0, 0, 0, 1]]
            result.append(part)
    return result


def build_clip(action):
    source, sequence, holds, height = POSES[action]
    ids = list(dict.fromkeys(sequence))
    poses = [place(action, source, i, height) for i in ids]
    if action in SEATED:
        anchor = place(action, "desk", 0, height)
        poses = [lock_seat(im, anchor) for im in poses]
    frames, ms, edges = [], [], {}
    for n, (key, hold) in enumerate(zip(sequence, holds)):
        following = sequence[(n+1) % len(sequence)]
        left, right = ids.index(key), ids.index(following)
        transition = min(hold * 2 // 3, 150)
        if following == key or (action == "landing" and n == len(sequence)-1):
            transition = 0
        frames.append(left)
        ms.append(hold - transition)
        if not transition:
            continue
        steps = 3 if action.startswith(("walking", "running")) or action in ("jumping", "landing", "typing") else 2
        edge = (left, right, steps)
        if edge not in edges:
            reverse = edges.get((right, left, steps))
            if reverse is not None:
                edges[edge] = reverse[::-1]
            else:
                edges[edge] = list(range(len(poses), len(poses)+steps))
                a, b = poses[left], poses[right]
                silhouette = np.maximum(a[:, :, 3], b[:, :, 3])
                ksize = max(5, round(2.5 * SCALE) | 1)
                envelope = cv2.dilate((silhouette > 8).astype("uint8"), np.ones((ksize, ksize), np.uint8))
                seat_cut = round(132.9 * SCALE)
                for inbetween in between(a, b, steps):
                    # Flow at transparent margins can extrapolate a detached shoe or hem.
                    inbetween[:, :, 3] *= envelope
                    if action in SEATED:
                        inbetween[seat_cut:] = anchor[seat_cut:]
                    poses.append(inbetween)
        frames.extend(edges[edge])
        ms.extend(round((j+1)*transition/steps) - round(j*transition/steps) for j in range(steps))
    parts = layers(poses, action)
    print(action, len(ids), len(poses), flush=True)
    return action, dict(box=[14,3,164,192], frames=frames, ms=ms), parts


def make_masters():
    for label, source, index in [("正面", "portrait", 0), ("侧面", "stride", 0), ("坐姿", "desk", 0)]:
        im = drawing(source, index)
        im.resize((round(im.width*2048/im.height), 2048), Image.Resampling.LANCZOS).save(MASTER/(label+".png"))
    portrait = drawing("portrait", 0)
    head = portrait.crop((205, 0, 805, 600))
    with tempfile.TemporaryDirectory() as tmp:
        icons = Path(tmp)/"Dragon.iconset"
        icons.mkdir()
        for points in [16, 32, 128, 256]:
            for scale in [1, 2]:
                n = points * scale
                suffix = "@2x" if scale == 2 else ""
                head.resize((n,n), Image.Resampling.LANCZOS).save(icons/f"icon_{points}x{points}{suffix}.png", optimize=True)
        subprocess.run(["iconutil", "-c", "icns", str(icons), "-o", str(MASTER/"Dragon.icns")], check=True)


def main():
    assert POSES.keys() == ACTIONS.keys()
    OUT.mkdir(exist_ok=True)
    make_masters()
    with ProcessPoolExecutor(max_workers=3) as pool:
        entries = list(pool.map(build_clip, ACTIONS))
    for name, data in [("clips", {a:c for a,c,_ in entries}), ("rig", {a:r for a,_,r in entries})]:
        (OUT/(name+".json")).write_text(json.dumps(data, separators=(",",":"))+"\n")
    lines = ["# 原版动作规格", "", "关键姿势计数按该动作实际引用的生成原画统计。左右方向共用镜像步态。曝光时间含停留与过渡，低电量时循环动作会放慢。", "",
             "| 动作 | 生成关键姿势 | 图集独立帧 | 周期（毫秒） | 播放目标 |", "| --- | ---: | ---: | ---: | ---: |"]
    for action, clip, _ in entries:
        keys = len(set(POSES[action][1]))
        lines.append(f"| {action} | {keys} | {len(set(clip['frames']))} | {sum(clip['ms'])} | 60 fps |")
    (MASTER/"动作规格.md").write_text("\n".join(lines)+"\n")


if __name__ == "__main__":
    main()
