#!/usr/bin/env python3
"""Renders the X-ray bone pictures for Spatial Interface from BodyParts3D.

BodyParts3D, (c) The Database Center for Life Science, CC BY 4.0.
Get the packed meshes (atlas.json and body-*.bin, gunzipped) from
https://github.com/ashemag/human-atlas and point BP3D_DATA at that folder:

    pip install numpy pillow
    BP3D_DATA=/path/to/bp3d python3 build_assets.py

Each bone group is drawn front-on as an X-ray: every surface adds light, edges
seen side-on add more (like the dense outer wall of real bone), then the sum is
tone mapped. Joint positions are written into manifest.json so the app can fit
each picture onto tracked face, body and hand points.
"""
import sys, re, math
import json, os
import numpy as np
DATA=os.environ.get('BP3D_DATA','data')
A=json.load(open(os.path.join(DATA,'atlas.json')))
SK=[p for p in A['parts'] if p['system']=='skeletal']
_bins={}
def load(p):
    c=p['chunk']
    if c not in _bins: _bins[c]=open(os.path.join(DATA,f'body-{c}.bin'),'rb').read()
    b=_bins[c]
    v=np.frombuffer(b,np.float32,p['vertexCount']*3,p['positions']).reshape(-1,3).astype(np.float64)
    n=np.frombuffer(b,np.int16,p['vertexCount']*3,p['normals']).reshape(-1,3).astype(np.float64)/32767
    i=np.frombuffer(b,np.uint32,p['indexCount'],p['indices']).reshape(-1,3)
    return v,n,i
def blur(a, sigma):
    # separable gaussian in numpy
    r=max(1,int(sigma*3)); x=np.arange(-r,r+1); k=np.exp(-x*x/(2*sigma*sigma)); k/=k.sum()
    a=np.apply_along_axis(lambda m: np.convolve(m,k,'same'),0,a)
    return np.apply_along_axis(lambda m: np.convolve(m,k,'same'),1,a)
_rng=np.random.default_rng(1)
def raster(img, a2, b2, c2, nz, gain=1.0, power=2.0, base=0.06, density=3.0):
    """Additive 'x-ray' rasterization by Monte-Carlo sampling triangles.
    a2,b2,c2: (N,2) pixel coords; nz: (N,) |normal.z| (1 = facing viewer)."""
    area=0.5*np.abs((b2[:,0]-a2[:,0])*(c2[:,1]-a2[:,1])-(c2[:,0]-a2[:,0])*(b2[:,1]-a2[:,1]))
    fres=1-nz
    wtri=(base+(1-base)*fres**power)*gain
    # true area on screen doesn't shrink for edge-on faces in x-ray accumulation -> weight by surface area
    ns=np.maximum(1,np.ceil(area*density)).astype(int)
    idx=np.repeat(np.arange(len(area)),ns)
    u=_rng.random(len(idx)); v=_rng.random(len(idx)); m=u+v>1; u[m]=1-u[m]; v[m]=1-v[m]
    p=a2[idx]+(b2[idx]-a2[idx])*u[:,None]+(c2[idx]-a2[idx])*v[:,None]
    w=(wtri*area/ns)[idx]
    H,W=img.shape
    x=p[:,0].astype(int); y=p[:,1].astype(int)
    ok=(x>=0)&(x<W)&(y>=0)&(y<H)
    np.add.at(img,(y[ok],x[ok]),w[ok])

from PIL import Image
OUT=os.environ.get('XRAY_OUT','../../GestureStudio/Resources/XRay')
MUSCLE=re.compile(r'fibularis|tibialis|subscapularis|levator|iliotibial|gingiva|arytenoid|corniculate|cuneiform cartilage|cricoid|thyroid|alar|disk',re.I)
def side(n):
    return 'L' if re.search(r'\bleft\b',n,re.I) else 'R' if re.search(r'\bright\b',n,re.I) else None
CARPAL=re.compile(r'scaphoid|lunate|triquetral|pisiform|trapezium|trapezoid|capitate|hamate',re.I)
SKULL=re.compile(r'frontal|parietal|occipital|temporal|sphenoid|ethmoid|maxilla|mandible|nasal bone|zygomatic|palatine|vomer|tooth',re.I)
FOOT=re.compile(r'calcaneus|talus|cuboid|cuneiform bone|navicular|metatarsal|toe|sesamoid',re.I)
FING={'index':2,'middle':3,'ring':4,'little':5}
def classify(n):
    if MUSCLE.search(n): return None
    s=side(n)
    if SKULL.search(n): return ('skull',1.0)
    if re.search(r'atlas|axis|cervical|hyoid',n,re.I): return ('neck',1.0)
    if re.search(r'costal cartilage',n,re.I): return ('thorax',0.35)
    if re.search(r'rib|manubrium|sternum|xiphoid|clavicle|scapula|thoracic|lumbar',n,re.I): return ('thorax',1.0)
    if re.search(r'hip bone|sacrum|coccyx',n,re.I): return ('pelvis',1.0)
    if re.search(r'humerus',n,re.I): return ('humerus_'+s,1.0)
    if re.search(r'radius|ulna',n,re.I): return ('forearm_'+s,1.0)
    if re.search(r'femur|patella',n,re.I): return ('femur_'+s,1.0)
    if re.search(r'tibia|fibula',n,re.I) or FOOT.search(n): return ('shin_'+s,1.0)
    if s!='R': return None  # hands: right hand model only
    if CARPAL.search(n): return ('palm',1.0)
    m=re.search(r'(second|third|fourth|fifth) metacarpal',n,re.I)
    if m: return ('palm',1.0)
    if re.search(r'first metacarpal',n,re.I): return ('thumb_1',1.0)
    m=re.search(r'(proximal|middle|distal) phalanx of right (thumb|index finger|middle finger|ring finger|little finger)',n,re.I)
    if m:
        seg={'proximal':'_p','middle':'_m','distal':'_d'}[m.group(1).lower()]
        f=m.group(2).split()[0].lower()
        return (f+seg,1.0)
    return None
groups={}; meshes={}
for p in SK:
    c=classify(p['name'])
    if not c: continue
    v,n,i=load(p); meshes.setdefault(p['name'],[]).append((v,i))
    groups.setdefault(c[0],[]).append((p['name'],c[1],v,i))
V=lambda name: np.vstack([m[0] for m in meshes[name]])
def ends(verts, frac=0.08):
    c=verts.mean(0); u,s,vt=np.linalg.svd(verts-c,full_matrices=False); ax=vt[0]
    t=(verts-c)@ax; L=t.max()-t.min()
    a=verts[t>t.max()-frac*L].mean(0); b=verts[t<t.min()+frac*L].mean(0)
    return (a,b) if a[1]>b[1] else (b,a)   # (proximal=higher y, distal)
J={}
for s,S in (('L','Left'),('R','Right')):
    hu=V(f'{S} humerus'); top=hu[hu[:,1]>hu[:,1].max()-0.035]; J['shoulder_'+s]=top.mean(0)
    J['elbow_'+s]=hu[hu[:,1]<hu[:,1].min()+0.02].mean(0)
    ra=V(f'{S} radius'); ul=V(f'{S} ulna')
    J['wrist_'+s]=(ra[ra[:,1]<ra[:,1].min()+0.012].mean(0)+ul[ul[:,1]<ul[:,1].min()+0.012].mean(0))/2
    fe=V(f'{S} femur'); up=fe[fe[:,1]>fe[:,1].max()-0.05]; med=up[np.abs(up[:,0])<np.median(np.abs(up[:,0]))]; J['hip_'+s]=med.mean(0)
    ti=V(f'{S} tibia'); J['knee_'+s]=(fe[fe[:,1]<fe[:,1].min()+0.02].mean(0)+ti[ti[:,1]>ti[:,1].max()-0.02].mean(0))/2
    J['ankle_'+s]=ti[ti[:,1]<ti[:,1].min()+0.015].mean(0)
J['atlas']=V('Atlas').mean(0); J['c7']=V('Seventh cervical vertebra').mean(0)
# skull anchors: orbits and incisal edge
fr=np.vstack([V(n) for n in meshes if re.search(r'maxilla|zygomatic|frontal',n,re.I)])
def orbit(sx):
    rim=fr[(np.abs(fr[:,0]-sx*0.031)<0.01)&(np.abs(fr[:,1]-1.605)<0.02)]
    return np.array([sx*0.0305,1.605,rim[:,2].max()-0.013])
J['eye_L']=orbit(1); J['eye_R']=orbit(-1)
inc=np.vstack([V(n) for n in meshes if re.search(r'central secondary incisor',n,re.I)])
J['mouth']=np.array([0.0,1.531,inc[:,2].max()-0.004])
nb=np.vstack([V(n) for n in meshes if re.search(r'nasal bone',n,re.I)])
J['nose']=np.array([0.0,1.558,nb[:,2].max()+0.022])
# hand joints (right hand model)
def B(n): return ends(V(n))
for f,k in FING.items():
    o={2:'second',3:'third',4:'fourth',5:'fifth'}[k]
    mc=B(f'Right {o} metacarpal bone'); pp=B(f'Proximal phalanx of right {f} finger'); mp=B(f'Middle phalanx of right {f} finger'); dp=B(f'Distal phalanx of right {f} finger')
    J[f+'_mcp']=(mc[1]+pp[0])/2; J[f+'_pip']=(pp[1]+mp[0])/2; J[f+'_dip']=(mp[1]+dp[0])/2; J[f+'_tip']=dp[1]+0.35*(dp[1]-dp[0])
mc=B('Right first metacarpal bone'); pp=B('Proximal phalanx of right thumb'); dp=B('Distal phalanx of right thumb')
J['thumb_cmc']=mc[0]; J['thumb_mp']=(mc[1]+pp[0])/2; J['thumb_ip']=(pp[1]+dp[0])/2; J['thumb_tip']=dp[1]+0.35*(dp[1]-dp[0])
J['hand_wrist']=J['wrist_R']
# segment -> anchors
SEG={
 'neck':['atlas','c7'],
 'thorax':['shoulder_L','shoulder_R','hip_L','hip_R','c7'],
 'pelvis':['hip_L','hip_R'],
 'palm':['hand_wrist','index_mcp','little_mcp','middle_mcp'],
 'thumb_1':['thumb_cmc','thumb_mp'],'thumb_p':['thumb_mp','thumb_ip'],'thumb_d':['thumb_ip','thumb_tip'],
}
for s in 'LR':
    SEG['humerus_'+s]=['shoulder_'+s,'elbow_'+s]; SEG['forearm_'+s]=['elbow_'+s,'wrist_'+s]
    SEG['femur_'+s]=['hip_'+s,'knee_'+s]; SEG['shin_'+s]=['knee_'+s,'ankle_'+s]
for f in FING:
    SEG[f+'_p']=[f+'_mcp',f+'_pip']; SEG[f+'_m']=[f+'_pip',f+'_dip']; SEG[f+'_d']=[f+'_dip',f+'_tip']
PPM={'skull':2600,'neck':2000,'thorax':1500,'pelvis':1500,'palm':4000}
def ppm_for(seg):
    if seg in PPM: return PPM[seg]
    if re.match(r'(thumb|index|middle|ring|little)_',seg): return 5000
    return 1500
GAIN={'palm':1.6}
def render(parts, ppm, yaw=0.0, pivot=np.zeros(3), anchors=(), gain=1.0, k=0.55, density=2.0):
    cy,sy=math.cos(yaw),math.sin(yaw)
    def rot(q):
        q=q-pivot; return np.stack([q[:,0]*cy+q[:,2]*sy, q[:,1], -q[:,0]*sy+q[:,2]*cy],1)+pivot
    allv=np.vstack([rot(v) for _,_,v,_ in parts])
    lo=allv.min(0); hi=allv.max(0); m=0.012
    W=int(math.ceil((hi[0]-lo[0]+2*m)*ppm)); H=int(math.ceil((hi[1]-lo[1]+2*m)*ppm))
    X=lambda q: np.stack([(q[:,0]-lo[0]+m)*ppm, (hi[1]+m-q[:,1])*ppm],1)
    img=np.zeros((H,W))
    for name,w,v,i in parts:
        rv=rot(v); a,b,c=rv[i[:,0]],rv[i[:,1]],rv[i[:,2]]
        fn=np.cross(b-a,c-a); fn/=np.maximum(np.linalg.norm(fn,axis=1,keepdims=True),1e-12)
        raster(img,X(a),X(b),X(c),np.abs(fn[:,2]),gain=w*gain,density=density)
    acc=blur(img,0.6*ppm/2000+0.35)
    out=1-np.exp(-acc*k)
    anc={n:X(rot(J[n][None]))[0].tolist() for n in anchors}
    return out, anc
man={'attribution':'BodyParts3D, (c) The Database Center for Life Science, licensed under CC Attribution 4.0 International','sprites':{}}
def save(key,out,anc,ppm,extra={}):
    Image.fromarray((np.clip(out,0,1)*255).astype(np.uint8),'L').save(f'{OUT}/{key}.png',optimize=True)
    man['sprites'][key]=dict(file=f'{key}.png',size=[out.shape[1],out.shape[0]],ppm=ppm,anchors=anc,**extra)
    print(key,out.shape,flush=True)
only=sys.argv[1:]
for seg,parts in sorted(groups.items()):
    if seg=='skull': continue
    if only and seg not in only: continue
    out,anc=render(parts,ppm_for(seg),anchors=SEG[seg],gain=GAIN.get(seg,1.0))
    save(seg,out,anc,ppm_for(seg))
if not only or 'skull' in only:
    parts=groups['skull']
    allv=np.vstack([v for _,_,v,_ in parts]); piv=np.array([0,0,(allv[:,2].min()+allv[:,2].max())/2])
    for deg in range(-60,61,15):
        out,anc=render(parts,PPM['skull'],yaw=math.radians(deg),pivot=piv,anchors=['eye_L','eye_R','mouth','atlas','nose'])
        save(f'skull_{deg:+d}'.replace('+','p').replace('-','m'),out,anc,PPM['skull'],{'yaw':deg})
# also neck anchors relative to skull/thorax joints: thorax c7 anchor position
out=None
man['joints']={k:v.tolist() for k,v in J.items()}
json.dump(man,open(f'{OUT}/manifest.json','w'),indent=1)
