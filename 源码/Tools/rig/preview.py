"""Render the 60 fps action reel using the shipped atlas coordinates and CA paths."""
from bisect import bisect_right
import json
import math
import subprocess
import sys
import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import imageio_ffmpeg
sys.dont_write_bytecode = True
from build import ROOT, OUT, ACTIONS

LABELS = "待机 挥手 跳跃庆祝 受挫 敲键 等候 检查 阅读 伸懒腰 小憩 向右奔跑 向左奔跑 向右行走 向左行走 品茶 追蝶 托腮 思考 检查结果 等你回复 打哈欠 抱尾巴 梳理尾巴 窗沿晃腿 窗沿读书 左侧探头 右侧探头 提起 悬落 落地".split()
NAMES = dict(zip(ACTIONS,LABELS))
PAPER=(242,239,247)
INK=(50,43,67)
FONT="/System/Library/Fonts/STHeiti Medium.ttc"
ENFONT="/System/Library/Fonts/Supplemental/Arial.ttf"
def text(draw, xy, s, size, fill=INK, latin=False):
    draw.text(xy,s,font=ImageFont.truetype(ENFONT if latin else FONT,size),fill=fill)

class Player:
    def __init__(self, name, scale=2, folder=OUT):
        self.name=name; self.scale=scale
        self.clips=json.loads((folder/"clips.json").read_text())[name]
        self.ends=np.cumsum(self.clips["ms"])/1000
        self.duration=float(self.ends[-1]);self.parts=[]
        for part in json.loads((folder/"rig.json").read_text())[name]:
            im=Image.open(folder/part["file"]).convert("RGBA")
            cols,rows=part["grid"];width=im.width//cols;height=im.height//rows
            x,y,w,h=part["rect"];w=max(1,round(w*scale));h=max(1,round(h*scale))
            cells=[]
            for i in range(cols*rows):
                l=i%cols*width;t=i//cols*height
                cells.append(im.crop((l,t,l+width,t+height)).resize((w,h),Image.Resampling.LANCZOS).convert("RGBa"))
            self.parts.append((part,cells,x*scale,y*scale,w,h))

    def frame(self, time):
        t=time%self.duration
        idx=self.clips["frames"][min(len(self.ends)-1,bisect_right(self.ends,t))]
        image=Image.new("RGBA",(round(164*self.scale),round(192*self.scale)))
        for part,cells,x,y,w,h in self.parts:
            paths=part["path"];pos=t/self.duration*(len(paths)-1)
            n=min(len(paths)-2,int(pos));f=pos-n
            dx,dy,angle,zoom=(u+(v-u)*f for u,v in zip(paths[n],paths[n+1]))
            cell=cells[idx if len(cells)>1 else 0]
            matrix=cv2.getRotationMatrix2D((w/2,h/2),-angle,zoom)
            left=math.floor(x);top=math.floor(y)
            # Four-pixel overscan preserves transparent antialiasing at moving extremities.
            pad=math.ceil(8*self.scale)
            matrix[0,2]+=dx*self.scale+x-left+pad;matrix[1,2]+=dy*self.scale+y-top+pad
            warped=cv2.warpAffine(np.asarray(cell),matrix,(w+2*pad,h+2*pad),flags=cv2.INTER_LINEAR)
            overlay=Image.frombytes("RGBa",(w+2*pad,h+2*pad),warped.tobytes()).convert("RGBA")
            image.alpha_composite(overlay,(left-pad,top-pad))
        return image

def export():
    ff=imageio_ffmpeg.get_ffmpeg_exe()
    output=ROOT/"舰装龙娘-全动作.mp4"
    cmd=[ff,"-hide_banner","-loglevel","error","-y","-f","rawvideo","-pix_fmt","rgb24","-s","768x432","-r","60","-i","-","-an","-c:v","libx264","-preset","fast","-crf","19","-pix_fmt","yuv420p","-movflags","+faststart",str(output)]
    proc=subprocess.Popen(cmd,stdin=subprocess.PIPE)
    sheet=Image.new("RGB",(6*152,5*188),PAPER);sd=ImageDraw.Draw(sheet)
    try:
        for i,name in enumerate(ACTIONS):
            player=Player(name,1.85)
            bg=Image.new("RGB",(768,432),PAPER);d=ImageDraw.Draw(bg)
            d.rounded_rectangle((18,18,385,414),radius=24,fill=(218,215,230))
            text(d,(422,127),"小龙娘  /  舰装版",20)
            text(d,(420,172),NAMES[name],39)
            text(d,(422,236),name,19,(89,75,110),True)
            text(d,(422,361),f"{i+1:02} / 30",17,(97,82,116),True)
            cycles=max(1,math.ceil(1.8/player.duration));total=round(cycles*player.duration*60)
            for k in range(total):
                pet=player.frame(k/60);frame=bg.copy();frame.paste(pet,(50,39),pet)
                ImageDraw.Draw(frame).rectangle((422,314,422+round(275*(k+1)/total),316),fill=(161,136,89))
                proc.stdin.write(frame.tobytes())
                if k==total//3:
                    pet.thumbnail((145,153));x=i%6*152;y=i//6*188
                    sheet.paste(pet,(x+(152-pet.width)//2,y+5),pet);text(sd,(x+9,y+159),name,13,latin=True)
            print(i+1,name,total,flush=True)
    finally:
        proc.stdin.close()
        if proc.wait()!=0:raise RuntimeError("Video encoder failed")
    sheet.save(ROOT/"素材/机装动作总览.jpg",quality=90)
    # A compact animated overview for the README. The full reel retains 60 fps.
    names=["thinking","typing","jumping","reading","walking-right","butterfly"]
    players=[Player(n,1) for n in names];frames=[]
    for k in range(60):
        tile=Image.new("RGB",(600,390),PAPER);d=ImageDraw.Draw(tile)
        for i,p in enumerate(players):
            img=p.frame(p.duration*k/60);img.thumbnail((148,164))
            x=(i%3)*200;y=(i//3)*195
            tile.paste(img,(x+(200-img.width)//2,y+2),img);text(d,(x+78,y+169),NAMES[p.name],14)
        frames.append(tile)
    # Use a fixed palette across the sequence.
    palette=frames[0].quantize(colors=224,method=Image.Quantize.MEDIANCUT)
    quantized=[im.quantize(palette=palette,dither=Image.Dither.NONE) for im in frames]
    quantized[0].save(ROOT/"动作预览.gif",save_all=True,append_images=quantized[1:],duration=50,loop=0,disposal=1)

if __name__=="__main__":export()
