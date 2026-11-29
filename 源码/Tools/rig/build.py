"""Build the 3x runtime atlases and editable 1536x1664 SVG pose masters.
Run with Python 3, Pillow, numpy and opencv-python-headless from any directory.
"""
from pathlib import Path
from functools import lru_cache
import argparse
import json
import math
import xml.etree.ElementTree as ET
import cv2
import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[3]
MASTER = ROOT / "素材/机装母版"
ART = MASTER / "原画"
OUT = ROOT / "素材/机装动作"
S = 2
W, H = 164*S, 192*S
cv2.setNumThreads(2)
# source, hand-drawn keys, hold durations (ms), target height (logical points)
ACTIONS = {
    "idle": ("standing", [0,1,0], [2250,115,780], 180),
    "waving": ("hands",[0,1,2,1,0],[220,220,250,180,180],180),
    "jumping": ("air",[0,1,2,1,0],[140,145,240,130,90],151),
    "failed": ("edge",[3,4,5,4,3],[200,320,600,280,190],171),
    "typing": ("task",[0,1,2,1],[120,85,120,85],164),
    "waiting": ("look",[3,4,5,4],[1200,900,125,550],177),
    "review": ("look",[0,1,2,1],[730,230,610,180],164),
    "reading": ("book",[0,1,2,1],[680,300,590,250],153),
    "stretching": ("hands",[3,4,5,4,3],[340,480,560,200,220],178),
    "napping": ("rest",[0,1,2,1],[980,750,1050,880],144),
    "running-right": ("walkR",[3,4,5,4],[120,100,120,100],158),
    "running-left": ("walkL",[3,4,5,4],[120,100,120,100],158),
    "walking-right": ("walkR",[0,1,2,1],[220,165,220,165],174),
    "walking-left": ("walkL",[0,1,2,1],[220,165,220,165],174),
    "tea": ("tea",[0,1,2,1],[700,550,650,300],175),
    "butterfly": ("tea",[3,4,5,4],[560,410,600,390],161),
    "cheek-rest": ("task",[3,5,4,3],[680,720,150,450],164),
    "thinking": ("task",[3,4,3],[2260,150,470],164),
    "thinking-review": ("look",[0,1,2,1],[680,280,620,200],164),
    "thinking-wait": ("task",[5,4,5],[1900,155,570],164),
    "yawning": ("rest",[3,4,5,4,3],[390,530,590,310,270],169),
    "tail-hug": ("tail",[0,1,2,1],[460,400,780,360],154),
    "tail-groom": ("tail",[3,4,5,4],[450,350,560,330],154),
    "perch-dangle": ("edge",[0,1,2,1],[400,300,410,300],164),
    "perch-read": ("book",[3,4,5,4],[540,340,690,360],164),
    "peek-left": ("peek",[0,1,2,1],[800,180,650,200],169),
    "peek-right": ("peek",[3,4,5,4],[800,180,650,200],169),
    "dangling": ("physics",[0,1,2,1],[320,290,330,270],173),
    "falling": ("physics",[3,4,5,4],[180,175,200,170],157),
    "landing": ("air",[3,4,5],[120,190,300],165),
}

@lru_cache(maxsize=12)
def sheet(name):
    return Image.open(ART / (name+".png")).convert("RGBA")

def cut(name, index):
    if name == "standing" and index == 1: name, index = "blink", 0
    im = sheet(name)
    cols, rows = (1,1) if name in ("standing","blink") else ((2,2) if name=="core" else (3,2))
    x, y = index % cols, index // cols
    box = (round(x*im.width/cols),round(y*im.height/rows),
           round((x+1)*im.width/cols),round((y+1)*im.height/rows))
    rgba = np.array(im.crop(box))
    a = rgba[:,:,3]
    # Remove transparent matte speckles and stray pieces crossing a cell gutter.
    _, labels, stats, _ = cv2.connectedComponentsWithStats((a>32).astype("uint8"))
    largest = 1+np.argmax(stats[1:,4])
    keep = cv2.dilate((labels==largest).astype("uint8"),np.ones((7,7),np.uint8))
    a[(keep==0)|(a<13)] = 0
    ys,xs=np.where(a>0)
    bounds=(int(xs.min()),int(ys.min()),int(xs.max()+1),int(ys.max()+1))
    return Image.fromarray(rgba).crop(bounds), (box[0]+bounds[0],box[1]+bounds[1]), name

def place(name, idx, height, action):
    im, origin, source=cut(name,idx)
    scale=min(height*S/im.height,(156*S)/im.width)
    w,h=round(im.width*scale),round(im.height*scale)
    x=(W-w)//2
    y=H-h-4*S
    if action=="jumping": y-= [0,12,19][idx]*S
    if action=="landing" and idx==3: y-=8*S
    surface=Image.new("RGBA",(W,H))
    surface.paste(im.resize((w,h),Image.Resampling.LANCZOS),(x,y))
    return np.array(surface), (source,origin,im.size,(x,y,w,h))

# Closed anatomical regions in local artwork coordinates. Overdraw along joints supplies
# a bleed margin for independent secondary motion; props are separate where appropriate.
REGIONS = {
    "hair":[(.0,.18),(.32,.13),(.38,.37),(.30,.67),(.13,.85),(.0,.82)],
    "wing":[(.02,.47),(.28,.35),(.32,.55),(.22,.67),(.0,.67)],
    "tail":[(.77,.66),(.94,.58),(1,.6),(1,.98),(.68,.98),(.67,.83)],
    "fin":[(.12,.55),(.23,.47),(.32,.49),(.28,.66),(.13,.73)],
    "hem":[(.28,.66),(.69,.65),(.8,.90),(.66,.96),(.5,.84),(.33,.96),(.17,.9)],
    "face":[(.24,.20),(.7,.17),(.77,.34),(.65,.46),(.38,.46),(.26,.38)],
    "hands":[(.27,.48),(.42,.44),(.56,.48),(.69,.43),(.78,.54),(.72,.67),(.3,.68),(.21,.57)]
}
def polygons(rect, action):
    x,y,w,h=rect
    mirror=action in ("walking-left","running-left","peek-right")
    shapes={}
    for role, pts in REGIONS.items():
        shapes[role]=np.array([(int(x+(1-u if mirror else u)*w),int(y+v*h)) for u,v in pts],np.int32)
    # Keep rigid objects on their own plate; hands and page turns retain the drawn contacts.
    prop = {
        "typing": (.22,.54,.79,.66),
        "tea": (.36,.46,.65,.60),
        "reading": (.28,.44,.73,.61),
        "perch-read": (.26,.45,.75,.62),
    }.get(action)
    if prop:
        l,t,r,b=prop
        shapes["prop"]=np.array([(x+l*w,y+t*h),(x+r*w,y+t*h),(x+r*w,y+b*h),(x+l*w,y+b*h)],np.int32)
    return shapes

def make_masks(rect, action):
    poly=polygons(rect,action)
    labels=np.zeros((H,W),np.uint8)
    for i,pts in enumerate(poly.values(),1): cv2.fillPoly(labels,[pts],i)
    masks={}
    for i,role in enumerate(["body",*poly]):
        mask=(labels==i).astype(np.uint8)*255
        # Lower plates extend behind the next layer, so subpixel shifts never open a seam.
        if i<len(poly): mask=cv2.dilate(mask,np.ones((5,5),np.uint8))
        masks[role]=mask
    return masks

def master_svg(action, keys):
    root=ET.Element("svg",xmlns="http://www.w3.org/2000/svg",width="1536",height="1664",viewBox="0 0 1536 1664")
    defs=ET.SubElement(root,"defs")
    for n,(source,(sx,sy),(sw,sh),rect) in enumerate(keys):
        x,y,w,h=rect
        k=8/S
        group=ET.SubElement(root,"g",id=f"key-{n+1}",display="inline" if n==0 else "none",transform=f"translate(112 104) scale({k})")
        q=ET.SubElement(defs,"clipPath",id=f"bounds{n}")
        ET.SubElement(q,"rect",x=str(x),y=str(y),width=str(w),height=str(h))
        pose=ET.SubElement(group,"g",{"clip-path":f"url(#bounds{n})"})
        im=sheet(source)
        poly=polygons(rect,action)
        # Mask the base and earlier layers wherever a later region covers them.
        bounds=[(x,y),(x+w,y),(x+w,y+h),(x,y+h)]
        for i,(role,pts) in enumerate([("body",bounds),*poly.items()]):
            mask=ET.SubElement(defs,"mask",id=f"m{n}-{role}",maskUnits="userSpaceOnUse",x="0",y="0",width=str(W),height=str(H))
            for j,ps in enumerate([pts,*list(poly.values())[i:]]):
                ET.SubElement(mask,"polygon",points=" ".join(f"{u},{v}" for u,v in ps),fill="white" if j==0 else "black")
            layer=ET.SubElement(pose,"g",id=f"{role}-{n}",mask=f"url(#m{n}-{role})")
            ET.SubElement(layer,"image",href=f"../原画/{source}.png",x=str(x-sx*w/sw),y=str(y-sy*h/sh),
                          width=str(im.width*w/sw),height=str(im.height*h/sh),preserveAspectRatio="none")
    out=MASTER/"分层动作";out.mkdir(exist_ok=True)
    ET.ElementTree(root).write(out/(action+".svg"),encoding="utf-8",xml_declaration=True)

def motion_path(role,action):
    amplitude={"body":0,"face":.12,"hands":.24,"tail":.46,"wing":.44,"hair":.27,"hem":.20,"fin":.23}.get(role,0)
    phase={"hair":.7,"tail":1.1,"wing":.4,"hem":1.5}.get(role,0)
    out=[]
    for j in range(17):
        t=j*2*math.pi/16
        bob=math.sin(t)**2*(1.9 if action.startswith("running") else .75 if action.startswith("walking") else .45)
        if action=="jumping": bob=4*math.sin(t/2)**2
        if action.startswith("peek"): bob=.4*math.sin(t)
        s=math.sin(t+phase)-math.sin(phase)
        v=[amplitude*s,-bob+amplitude*.5*s,amplitude*.65*s,1+.002*math.sin(t)]
        if role in ("buddy","butterfly","deployed-fin"):
            v=([2*math.sin(t),-2.8*math.sin(t),4*math.sin(t),1+.04*math.sin(t)] if role=="buddy"
               else [6*math.sin(t),-4*math.sin(2*t),12*math.sin(t),1+.08*math.sin(t)] if role=="butterfly"
               else [2*math.sin(t/2)**2,-bob,9*math.sin(t/2)**2,1+.03*math.sin(t)])
        out.append([round(z,5) for z in v])
    return out

def premult(a):
    a=a.astype(np.float32)/255
    a[:,:,:3]*=a[:,:,3:]
    return a

def straight(a):
    a=np.clip(a,0,1)
    a[:,:,:3]/=np.maximum(a[:,:,3:],1/255)
    return (np.clip(a,0,1)*255+.5).astype(np.uint8)

def between(a,b,count):
    # Bidirectional dense optical flow supplies short inbetweens between contact drawings.
    def gray(im):
        rgb=im[:,:,:3]+(1-im[:,:,3:])*.28
        return cv2.cvtColor((np.clip(rgb,0,1)*255).astype(np.uint8),cv2.COLOR_RGB2GRAY)
    pa,pb=premult(a),premult(b)
    ga,gb=gray(pa),gray(pb)
    dis=cv2.DISOpticalFlow_create(cv2.DISOPTICAL_FLOW_PRESET_FAST)
    f=dis.calc(ga,gb,None);g=dis.calc(gb,ga,None)
    yy,xx=np.indices(a.shape[:2], dtype=np.float32)
    result=[]
    for i in range(1,count+1):
        t=i/(count+1)
        aa=cv2.remap(pa,xx-t*f[:,:,0],yy-t*f[:,:,1],cv2.INTER_LINEAR)
        bb=cv2.remap(pb,xx-(1-t)*g[:,:,0],yy-(1-t)*g[:,:,1],cv2.INTER_LINEAR)
        # At a disocclusion (a lifted leg, page or hand), retain a single silhouette.
        # Blend only pixels where both motion estimates agree on color and coverage.
        agree=np.clip(1-np.max(np.abs(aa-bb),axis=2,keepdims=True)/.13,0,1)
        dominant=aa if t<.5 else bb
        result.append(straight(dominant*(1-agree)+(aa*(1-t)+bb*t)*agree))
    return result

def best_grid(count, tile_w, tile_h):
    best = (min(4, count), math.ceil(count / min(4, count)))
    best_score = (10**9, 10**9)
    for cols in range(1, min(count, 6) + 1):
        rows = math.ceil(count / cols)
        if cols * tile_w > 4096 or rows * tile_h > 4096:
            continue
        cells = cols * rows
        aspect = abs(cols * tile_w - rows * tile_h)
        score = (cells, aspect)
        if score < best_score:
            best_score = score
            best = (cols, rows)
    return best

def deduplicate_crops(crops):
    unique = []
    unique_pm = []
    mapping = []
    for crop in crops:
        a = crop[:, :, 3:4].astype(np.uint16)
        pm = np.empty_like(crop, dtype=np.int16)
        pm[:, :, :3] = ((crop[:, :, :3].astype(np.uint16) * a + 127) // 255).astype(np.int16)
        pm[:, :, 3] = crop[:, :, 3].astype(np.int16)
        matched = None
        for idx, ref in enumerate(unique_pm):
            diff = np.abs(pm - ref)
            max_d = int(diff.max())
            if max_d <= 2 or (max_d <= 5 and float(diff.mean()) < 0.25):
                matched = idx
                break
        if matched is None:
            matched = len(unique)
            unique.append(crop)
            unique_pm.append(pm)
        mapping.append(matched)
    return unique, mapping

def pack(role,images,action,output=OUT,scale=S):
    a=np.maximum.reduce([im[:,:,3] for im in images])
    yy,xx=np.where(a>0)
    if not yy.size:return None
    x,y=int(xx.min()),int(yy.min());w,h=int(xx.max())+1-x,int(yy.max())+1-y
    crops=[im[y:y+h,x:x+w] for im in images]
    unique_crops,mapping=deduplicate_crops(crops)
    # One extruded transparent margin prevents sampling the neighboring atlas cell.
    tiles=[Image.fromarray(c) for c in unique_crops]
    cols,rows=best_grid(len(tiles),w+2,h+2)
    atlas=Image.new("RGBA",(cols*(w+2),rows*(h+2)))
    for i,tile in enumerate(tiles):atlas.paste(tile,((i%cols)*(w+2)+1,(i//cols)*(h+2)+1))
    rel=f"{action}/{role}.webp";path=output/rel;path.parent.mkdir(parents=True,exist_ok=True)
    atlas.save(path,format="WEBP",quality=90,method=6,alpha_quality=95)
    entry=dict(role=role,file=rel,rect=[(x-1)/scale,(y-1)/scale,(w+2)/scale,(h+2)/scale],grid=[cols,rows],path=motion_path(role,action))
    if len(tiles)>1 and mapping!=list(range(len(images))):
        entry["cells"]=mapping
    return entry

def accessory(action,role,index,x,y,width):
    im,_,_=cut("props",index)
    w=round(width*S);h=round(w*im.height/im.width)
    surface=Image.new("RGBA",(W,H))
    surface.paste(im.resize((w,h),Image.Resampling.LANCZOS),(round(x*S),round(y*S)))
    return pack(role,[np.array(surface)],action)

def fin_plate(action, side, levels):
    # A nested fan folds against the waist; the bright cyan edge is exposed at the apex.
    cells=[]
    for level in levels:
        stage=round(level*2)
        im,_,_=cut("props",3+stage)
        h=round((36+8*level)*S)
        im=im.resize((round(h*im.width/im.height),h),Image.Resampling.LANCZOS)
        if side<0: im=im.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
        im=im.rotate(-side*(12+28*level),Image.Resampling.BICUBIC,expand=True)
        cx=(82+side*(25+28*level))*S
        cy=(114-20*level)*S
        surface=Image.new("RGBA",(W,H))
        surface.paste(im,(round(cx-im.width/2),round(cy-im.height/2)))
        cells.append(np.array(surface))
    return pack("fin-left" if side<0 else "fin-right",cells,action)

def build(action):
    src,sequence,holds,height=ACTIONS[action]
    unique=list(dict.fromkeys(sequence))
    draws={i:place(src,i,height,action) for i in unique}
    master_svg(action,[draws[i][1] for i in unique])
    # Seated task states share feet, tail and skirt from the same rest drawing.
    if action in ("thinking","typing","thinking-wait","thinking-review","cheek-rest"):
        anchor=place("task",3,height,action)[0]
        mix=np.clip((np.arange(H)[:,None,None]/S-132)/6,0,1)
        for i,(im,info) in draws.items():draws[i]=((im*(1-mix)+anchor*mix).astype(np.uint8),info)
    poses=[draws[i][0] for i in unique];indices={i:n for n,i in enumerate(unique)}
    frames=[];ms=[];edges={}
    for n,(i,hold) in enumerate(zip(sequence,holds)):
        j=sequence[(n+1)%len(sequence)]
        last=action=="landing" and n==len(sequence)-1
        steps=0 if i==j or last else (3 if action.startswith(("walking","running")) or action in ("jumping","landing","typing") else 2)
        tween=min(round(hold*.62),150) if steps else 0
        frames.append(indices[i]);ms.append(hold-tween)
        if steps:
            if (i,j) not in edges:
                if (j,i) in edges and len(edges[j,i])==steps:
                    edges[i,j]=edges[j,i][::-1]
                else:
                    extras=between(draws[i][0],draws[j][0],steps)
                    edges[i,j]=list(range(len(poses),len(poses)+steps));poses+=extras
            for k,cell in enumerate(edges[i,j]):
                frames.append(cell);ms.append(round((k+1)*tween/steps)-round(k*tween/steps))
    # Shared cut lines throughout a clip avoid seam drift during a drawn pose change.
    visible=np.maximum.reduce([im[:,:,3] for im in poses]);yy,xx=np.where(visible>10)
    masks=make_masks((xx.min(),yy.min(),xx.max()-xx.min()+1,yy.max()-yy.min()+1),action)
    parts=[]
    for role,mask in masks.items():
        images=[]
        for im in poses:
            plane=im.copy();plane[:,:,3]=cv2.multiply(im[:,:,3],mask,scale=1/255)
            images.append(plane)
        part=pack(role,images,action)
        if part:parts.append(part)
    if action in ("jumping","landing"):
        openness={0:0,1:.74,2:1,3:1,4:.45,5:0}
        levels=[openness[i] for i in unique]
        for (i,j),edge in edges.items():
            levels.extend(openness[i]+(openness[j]-openness[i])*(k+1)/(len(edge)+1) for k in range(len(edge)))
        parts[:0]=[fin_plate(action,-1,levels),fin_plate(action,1,levels)]
    if action in ("jumping","waiting","thinking-wait","butterfly"):
        parts.append(accessory(action,"buddy",0,124,31,23))
    if action=="butterfly":parts.append(accessory(action,"butterfly",2,12,44,19))
    return dict(box=[14,3,164,192],frames=frames,ms=ms),parts

def main():
    parser=argparse.ArgumentParser();parser.add_argument("clips",nargs="*");args=parser.parse_args()
    OUT.mkdir(exist_ok=True)
    def previous(n):return json.loads((OUT/n).read_text()) if (OUT/n).exists() else {}
    clips,rig=previous("clips.json"),previous("rig.json")
    for action in args.clips or ACTIONS:
        clips[action],rig[action]=build(action)
        print(action,len(set(clips[action]["frames"])),flush=True)
    for name,data in [("clips.json",clips),("rig.json",rig)]:
        (OUT/name).write_text(json.dumps(data,ensure_ascii=False,separators=(",",":"))+"\n")

if __name__=="__main__":main()
