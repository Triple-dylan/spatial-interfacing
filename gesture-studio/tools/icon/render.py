import math, numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageChops
S=2048  # supersample
def sc(v): return v*S/1024
CYAN=(80,230,255); PURPLE=(170,110,255); PINK=(255,90,200); ORANGE=(255,150,60)

def squircle_mask():
    m=Image.new('L',(S,S),0); d=ImageDraw.Draw(m)
    pad=sc(100); d.rounded_rectangle([pad,pad,S-pad,S-pad],radius=sc(185),fill=255)
    return m

def background(top,bottom):
    y=np.linspace(0,1,S)[:,None,None]
    a=np.array(top,float); b=np.array(bottom,float)
    img=a*(1-y)+b*y
    img=np.repeat(img,S,axis=1)
    return img

def radial(img,cx,cy,r,color,strength):
    yy,xx=np.mgrid[0:S,0:S]
    d=np.sqrt((xx-sc(cx))**2+(yy-sc(cy))**2)/sc(r)
    f=np.clip(1-d,0,1)**2*strength
    return img+f[...,None]*np.array(color,float)

def layer(): return Image.new('RGB',(S,S),(0,0,0))

def glow_add(img,lay,radii=((60,0.55),(22,0.8),(6,0.9)),core=1.0):
    arr=np.asarray(lay,float)
    out=img+arr*core
    for r,w in radii:
        out=out+np.asarray(lay.filter(ImageFilter.GaussianBlur(sc(r))),float)*w
    return out

def line(d,pts,col,w):
    pts=[(sc(x),sc(y)) for x,y in pts]
    d.line(pts,fill=col,width=int(sc(w)),joint='curve')
    r=sc(w)/2
    for x,y in (pts[0],pts[-1]): d.ellipse([x-r,y-r,x+r,y+r],fill=col)

def dot(d,p,col,r):
    x,y=sc(p[0]),sc(p[1]); r=sc(r); d.ellipse([x-r,y-r,x+r,y+r],fill=col)

def lerp(c1,c2,t): return tuple(int(c1[i]+(c2[i]-c1[i])*t) for i in range(3))

def gradient_polyline(d,pts,c1,c2,w,n=1):
    # draw segment-wise colour gradient
    tot=len(pts)-1
    for i in range(tot):
        line(d,[pts[i],pts[i+1]],lerp(c1,c2,i/tot),w)

def wave(a,b,amp,cycles,n=120,phase=0,decay=True):
    out=[]
    ax,ay=a; bx,by=b; L=math.hypot(bx-ax,by-ay); nx,ny=-(by-ay)/L,(bx-ax)/L
    for i in range(n+1):
        t=i/n; env=math.sin(math.pi*t)
        o=amp*env*math.sin(2*math.pi*cycles*t+phase)
        out.append((ax+(bx-ax)*t+nx*o, ay+(by-ay)*t+ny*o))
    return out

def finish(img,name):
    img=np.clip(img,0,255).astype(np.uint8)
    im=Image.fromarray(img,'RGB').convert('RGBA')
    m=squircle_mask(); im.putalpha(m)
    sh=Image.new('RGBA',(S,S),(0,0,0,0))
    sa=m.point(lambda v:int(v*0.45)).filter(ImageFilter.GaussianBlur(sc(14)))
    sh.putalpha(ImageChops.offset(sa,0,int(sc(10))))
    im=Image.alpha_composite(sh,im)
    # subtle inner border
    im=im.resize((1024,1024),Image.LANCZOS)
    im.save(name)

# ---------- Icon 1: landmark hand pinching a neon string ----------
def icon1(path):
    img=background((18,16,40),(6,8,20))
    img=radial(img,560,470,520,(60,40,140),0.55)
    # string
    s=layer(); d=ImageDraw.Draw(s)
    pinch=(470,375)
    pts=wave((175,800),pinch,30,2.5)
    gradient_polyline(d,pts,PINK,PURPLE,13)
    img=glow_add(img,s,radii=((70,0.7),(26,0.9),(8,1.0)))
    # hand skeleton (right hand, pinching): 21 landmarks
    P0=(610,420); k=1.3
    T=lambda p:(pinch[0]+(p[0]-P0[0])*k, pinch[1]+(p[1]-P0[1])*k)
    W=T((700,800))
    th=[T(p) for p in [(635,720),(585,630),(575,530)]]+[pinch]
    ix=[T(p) for p in [(690,560),(655,470),(628,433)]]+[pinch]
    mi=[T(p) for p in [(740,555),(745,445),(748,375),(750,315)]]
    ri=[T(p) for p in [(790,575),(805,475),(812,415),(818,360)]]
    li=[T(p) for p in [(835,610),(858,535),(870,490),(880,445)]]
    h=layer(); d=ImageDraw.Draw(h)
    bones=[[W]+th,[W,ix[0]]+ix[1:],[W]+mi,[W]+ri,[W]+li,[ix[0],mi[0],ri[0],li[0]]]
    for b in bones: line(d,b,CYAN,12)
    img=glow_add(img,h,radii=((55,0.5),(18,0.7),(5,0.8)))
    j=layer(); d=ImageDraw.Draw(j)
    for p in [W]+th+ix+mi+ri+li:
        dot(d,p,(235,250,255),15)
    img=glow_add(img,j,radii=((24,0.8),(8,0.9)))
    # pinch flare
    f=layer(); d=ImageDraw.Draw(f); dot(d,pinch,(255,220,250),26)
    img=glow_add(img,f,radii=((90,0.9),(35,1.0),(10,1.0)))
    finish(img,path)

# ---------- Icon 2: glowing glass hand silhouette over strings ----------
def hand_mask():
    m=Image.new('L',(S,S),0); d=ImageDraw.Draw(m)
    d.rounded_rectangle([sc(370),sc(540),sc(665),sc(820)],radius=sc(125),fill=255)
    d.rounded_rectangle([sc(440),sc(740),sc(600),sc(905)],radius=sc(40),fill=255)
    fingers=[((410,590),(385,380),56),((480,570),(475,285),58),((550,570),(565,265),58),((615,590),(645,320),54),((640,700),(790,575),56)]
    for a,b,w in fingers:
        line(d,[a,b],255,w*2) if False else None
        pa=(sc(a[0]),sc(a[1])); pb=(sc(b[0]),sc(b[1])); ww=int(sc(w)*1.0)
        d.line([pa,pb],fill=255,width=ww)
        r=ww/2
        for x,y in (pa,pb): d.ellipse([x-r,y-r,x+r,y+r],fill=255)
    return m

def icon2(path):
    img=background((10,22,40),(4,8,18))
    img=radial(img,512,520,560,(20,70,120),0.6)
    # strings behind
    s=layer(); d=ImageDraw.Draw(s)
    for k,c in enumerate([CYAN,lerp(CYAN,PURPLE,0.5),PURPLE]):
        y=430+k*120
        pts=wave((150,y),(874,y-60),18 if k==1 else 0.0,3) if k==1 else [(150,y),(874,y-60)]
        gradient_polyline(d,pts,c,lerp(c,PINK,0.4),8)
    img=glow_add(img,s,radii=((50,0.6),(16,0.8),(5,0.9)))
    m=hand_mask()
    # glass fill: darken behind hand, add gradient
    ma=np.asarray(m,float)[...,None]/255
    fill=background((40,90,160),(70,40,150))*0.55
    img=img*(1-ma*0.75)+fill*ma*0.75
    # neon edge
    dil=m.filter(ImageFilter.MaxFilter(int(sc(10))|1))
    edge=ImageChops.subtract(dil,m)
    e=Image.merge('RGB',[edge.point(lambda v:v*c/255) for c in CYAN])
    # gradient edge tint cyan->purple top to bottom
    ea=np.asarray(e,float)
    t=np.linspace(0,1,S)[:,None,None]
    tint=(np.array(CYAN)*(1-t)+np.array(PURPLE)*t)/np.array(CYAN)
    ea=ea*tint
    el=Image.fromarray(np.clip(ea,0,255).astype(np.uint8))
    img=glow_add(img,el,radii=((60,0.6),(20,0.9),(5,1.0)),core=1.4)
    # fingertip spark on index
    f=layer(); d=ImageDraw.Draw(f); dot(d,(475,285),(230,250,255),18)
    img=glow_add(img,f,radii=((70,0.9),(25,1.0)))
    finish(img,path)

# ---------- Icon 3: plucked strings in perspective with fingertip ripple ----------
def icon3(path):
    img=background((24,10,40),(6,6,18))
    img=radial(img,512,560,600,(90,30,130),0.5)
    s=layer(); d=ImageDraw.Draw(s)
    n=6
    for k in range(n):
        t=k/(n-1)
        top=(430+t*164,170); bot=(190+t*644,880)
        col=lerp(CYAN,PURPLE,t)
        if k==3:
            pts=wave(top,bot,30,3.5,phase=0.3)
            gradient_polyline(d,pts,lerp(col,PINK,0.3),PINK,12)
        else:
            line(d,[top,bot],col,7)
    img=glow_add(img,s,radii=((55,0.6),(18,0.85),(5,0.9)))
    # fingertip with ripples
    tip=(600,560)
    r=layer(); d=ImageDraw.Draw(r)
    for k,rad in enumerate([60,105,150]):
        a=1-k*0.3
        c=tuple(int(v*a) for v in (255,200,240))
        x,y=sc(tip[0]),sc(tip[1]); rr=sc(rad)
        d.ellipse([x-rr,y-rr*0.55,x+rr,y+rr*0.55],outline=c,width=int(sc(6)))
    img=glow_add(img,r,radii=((30,0.7),(10,0.8)))
    f=layer(); d=ImageDraw.Draw(f)
    # finger coming from bottom right
    line(d,[(830,850),(640,600)],(120,235,255),30)
    dot(d,tip,(240,250,255),28)
    img=glow_add(img,f,radii=((70,0.6),(22,0.8),(6,0.9)))
    finish(img,path)

import sys
out=sys.argv[1]
icon1(out+'/icon-1.png'); icon2(out+'/icon-2.png'); icon3(out+'/icon-3.png')
