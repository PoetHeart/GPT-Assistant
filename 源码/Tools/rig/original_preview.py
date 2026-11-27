"""Render all original clips directly from the packaged atlases, at desktop size."""
import math
import subprocess

import imageio_ffmpeg
from PIL import Image, ImageDraw
from original import MASTER, OUT
from preview import ACTIONS, NAMES, Player, text


def main():
    paper = (235, 230, 242)
    contact = Image.new("RGB", (5*204, 6*234), paper)
    draw = ImageDraw.Draw(contact)
    ffmpeg = [imageio_ffmpeg.get_ffmpeg_exe(), "-hide_banner", "-loglevel", "error", "-y",
              "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "560x340", "-r", "60", "-i", "-",
              "-c:v", "libx264", "-crf", "18", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
              str(MASTER/"全动作.mp4")]
    with subprocess.Popen(ffmpeg, stdin=subprocess.PIPE) as video:
        for index, name in enumerate(ACTIONS):
            player = Player(name, 1.5, OUT)
            still = player.frame(0)
            still.thumbnail((200, 201))
            x, y = (index%5)*204, (index//5)*234
            contact.paste(still, (x+(204-still.width)//2, y+4), still)
            text(draw, (x+12, y+204), NAMES[name], 17)
            background = Image.new("RGB", (560, 340), paper)
            labels = ImageDraw.Draw(background)
            text(labels, (285, 122), "小龙娘 · 原版", 19)
            text(labels, (283, 157), NAMES[name], 33)
            text(labels, (285, 213), name, 17, latin=True)
            cycles = max(1, math.ceil(1.20/player.duration))
            for frame in range(round(cycles*player.duration*60)):
                pet = player.frame(frame/60)
                surface = background.copy()
                surface.paste(pet, (22, 26), pet)
                video.stdin.write(surface.tobytes())
        video.stdin.close()
        if video.wait():
            raise RuntimeError("The preview encoder failed")
    contact.save(MASTER/"动作总览.jpg", quality=93)


if __name__ == "__main__":
    main()
