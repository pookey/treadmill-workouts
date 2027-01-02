"""Makes site/body3d.json: a plain figure for a man and a woman, standing relaxed, from MakeHuman's base mesh and shapes (CC0).

They're taken from the copy inside the `anny` package (its anny/data/mpfb2 folder is CC0):
  pip download anny==0.6.2 --no-deps -d /tmp/anny && unzip -d /tmp/anny/files /tmp/anny/*.whl 'anny/data/mpfb2/*'
  python3 web/make-figure.py /tmp/anny/files/anny/data/mpfb2     (needs numpy)
"""
import numpy as np, gzip, json, base64, os, sys
R=sys.argv[1].rstrip('/')+'/'
V=[];F=[];joints={};g=None
for l in open(R+'3dobjs/base.obj'):
    p=l.split()
    if not p: continue
    if p[0]=='v': V.append([float(x) for x in p[1:4]])
    elif p[0]=='g': g=p[1]
    elif p[0]=='f':
        f=[int(x.split('/')[0])-1 for x in p[1:]]
        if g=='body': F.append(f)
        elif g.startswith('joint-'): joints.setdefault(g[6:],set()).update(f)
V=np.array(V)
def target(n,folder='macrodetails'):
    d=np.zeros((SCALP[0]['n'] if SCALP else len(V),3))
    for l in gzip.open(R+f'targets/{folder}/{n}.target.gz','rt'):
        p=l.split()
        if len(p)==4 and p[0]!='#': d[int(p[0])]=[float(x) for x in p[1:]]
    for H in SCALP: d=finer(d[:H['n']],H)
    return d
SCALP=[]
# --- The head: lids and lips closed for good, nothing behind them, and its true size against the body. ---
def ring(F,a,b):
    """The closed line of edges that goes straight on from a to b."""
    turn={}
    for f in F:
        for i,p in enumerate(f): turn.setdefault(p,{})[f[i-1]]=f[(i+1)%len(f)]
    o=[a,b]
    while True:
        p,q=o[-2:]; r=turn[q][turn[q][p]]
        if r==a: return o
        o.append(r)
def seams():
    """The points that meet when the lips are shut, in pairs ([[keep, join], ...]), and the line they're on."""
    m=ring(F,494,7243); return np.array([[m[k],m[19-k]] for k in range(-9,10)]),m   # from the middle of the lower lip, 19 on is the upper
def eyes():
    """Of each eye the edge of the lids, and the lines of points behind it, which become the ball: the socket, turned inside out."""
    near=neighbours(); lid=ring(F,13353,13352); out=[]
    for m in (int,mirror):
        rings=[[m(i) for i in ring(F,6785,6784)],[m(i) for i in lid]]
        while True:   # from each point to the one further in
            last=[q for p in rings[-1] for q in near[p] if q not in rings[-2] and q not in rings[-1]]
            if len(set(last))<len(lid): break
            rings.append(last)
        out.append(rings[1:])
    return out
KEPT=(1,2,3,12)   # of those lines, the ones that are used
def neighbours():
    near={}
    for f in F:
        for i in range(len(f)): near.setdefault(f[i],set()).add(f[i-1]); near.setdefault(f[i-1],set()).add(f[i])
    return near
def head_closed(F):
    """Sews the lips together and leaves out the mouth behind them."""
    cut={frozenset((RING[i-1],RING[i])) for i in range(len(RING))}; at={}
    for k,f in enumerate(F):
        for i in range(len(f)): at.setdefault(frozenset((f[i-1],f[i])),[]).append(k)
    skin,todo={OUTSIDE},[OUTSIDE]
    while todo:
        f=F[todo.pop()]
        for i in range(len(f)):
            e=frozenset((f[i-1],f[i]))
            if e not in cut:
                for k in at[e]:
                    if k not in skin: skin.add(k); todo.append(k)
    to={int(b):int(a) for a,b in SEAMS}; out=[]
    for rings in EYES:   # the ball: fewer lines than the socket had
        gone={p for k,r in enumerate(rings) for p in r if k and k not in KEPT[:-1]}; skin={k for k in skin if not gone&set(F[k])}
        a,b=rings[KEPT[-2]],rings[KEPT[-1]]; same=any(rings[0][1]==f[(f.index(rings[0][0])+1)%len(f)] and set(f)&set(rings[1]) for f in F if rings[0][0] in f and rings[0][1] in f)
        for i in range(len(a)): q=[a[i-1],a[i],b[i],b[i-1]]; out.append(q if same else q[::-1])
        c=int(np.argmin(abs(V[a,0]))); b=b[c:]+b[:c]   # closed in strips, from the corner by the nose
        for i in range(len(b)//2): q=[b[i],b[i+1],b[-i-1],b[-i]]; q=q[:3] if i==0 else q[:2]+q[3:] if i+1==len(b)//2 else q; out.append(q if same else q[::-1])
    for k in sorted(skin):
        f=[to.get(p,p) for p in F[k]]; f=[p for i,p in enumerate(f) if p!=f[i-1]]
        if len(f)>2: out.append(f)
    return out
BODY=np.unique(np.concatenate(F)); EARS=BODY[np.argsort(-target('l-ear-wing-incr','ears')[BODY,0])[:50]]
mirror=lambda i:int(np.argmin(((V-V[i]*[-1,1,1])**2).sum(1)))
def nostrils():
    """What's inside each nostril's edge, with its neighbours. Without shadows a real hole would shine inside."""
    near={}
    for f in F:
        for i in range(len(f)): near.setdefault(f[i],set()).add(f[i-1]); near.setdefault(f[i-1],set()).add(f[i])
    out={}
    for m in (int,mirror):
        edge={m(i) for i in ring(F,7044,7065)}; todo=[m(7149)]
        while todo:
            p=todo.pop(); out[p]=sorted(near[p]); todo+=[q for q in near[p] if q not in edge and q not in out and q not in todo]
    return out
SEAMS,RING=seams(); EYES=eyes(); NOSTRILS=nostrils(); OUTSIDE=int(np.argmax([abs(V[f,0]).max() for f in F]))   # a fingertip is surely outside
ramp=lambda x,a,b:(lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))
# Small changes to the average faces, from MakeHuman's own: {folder/shape: how much}. The averages leave out much of what
# tells a woman's face from a man's, so the second list puts it back.
FACE={'ears/ear-wing-decr':.4,'ears/ear-shape-round':.5,'mouth/mouth-angles-up':.5,'mouth/mouth-scale-horiz-incr':.25,'chin/chin-prominent-incr':.3,'nose/nose-base-down':.5}
OWN={'male':{'ears/ear-scale-incr':.35,'chin/chin-width-incr':.25,'chin/chin-bones-incr':.3,'eyebrows/eyebrows-trans-forward':.1},
     'female':{'cheek/cheek-volume-incr':.25,'cheek/cheek-bones-incr':.3,'chin/chin-width-decr':.8,'chin/chin-height-decr':.35,'chin/chin-bones-decr':.5,
               'eyebrows/eyebrows-trans-up':.35,'eyebrows/eyebrows-trans-backward':.35,'eyes/eye-scale-incr':.3,
               'nose/nose-scale-horiz-decr':.45,'nose/nose-scale-depth-decr':.3,'nose/nose-scale-vert-decr':.25,'nose/nose-point-up':.35,'nose/nose-base-down':-.2,
               'mouth/mouth-upperlip-volume-incr':.35,'mouth/mouth-lowerlip-volume-incr':.3,'mouth/mouth-cupidsbow-incr':.3,'mouth/mouth-scale-horiz-incr':-.1}}
EAR=np.linalg.norm(target('l-ear-wing-incr','ears')+target('r-ear-wing-incr','ears'),axis=1)>.001
def pieces(f,n):
    """A face with new points (n and up) on its edges, as faces of three and four points, the same on the left as on the right."""
    i=[k for k,p in enumerate(f) if p>=n]
    if len(f)<5: return [f]
    if len(f)==6 and len(i)==2 and i[1]-i[0]==3: return [f[i[0]:i[1]+1],f[i[1]:]+f[:i[0]+1]]
    for k in i:   # the corner between two new points comes off
        if f[(k+2)%len(f)] >=n: g=f[k:]+f[:k]; return [g[:3]]+pieces([g[0]]+g[2:],n)
    if len(f)==5 and len(i)==2: g=f[i[0]:]+f[:i[0]]; g=g if g[1]>=n else g[-1:]+g[:-1]; return [[g[0],g[1],g[3]],[g[1],g[2],g[3]],[g[0],g[3],g[4]]]
    g=f[i[0]:]+f[:i[0]]; return [[g[0],g[j],g[j+1]] for j in range(1,len(g)-1)]
def head_scalp(F):
    """The scalp is coarse in MakeHuman, and hair needs more: its faces become four each."""
    global V,EAR,NEXT,DEG,SKULL,RIM
    for k in (0,1):   # where the bun goes, once more
        y=V[BODY,1].max()-V[:,1]
        which=[(1.87-ramp(V[f,2],-.1,.9)*1.25-y[f]).min()>0 and not EAR[f].any() for f in F] if k==0 else [np.hypot(V[f,0],(y[f]-1.42)).max()<.42 and V[f,2].max()<.1 for f in F]
        H=halved(F,which,len(V)); V=finer(V,H); SCALP.append(H); EAR=np.concatenate([EAR,np.zeros(len(V)-len(EAR),bool)])
        F=[g for f in H['faces'] for g in pieces(f,H['n'])]
    NEXT=np.unique([(f[i-k],f[i+k-1]) for f in F for i in range(len(f)) for k in (0,1)],axis=0); DEG=np.maximum(np.bincount(NEXT[:,0],minlength=len(V)),1)
    SKULL=np.zeros(len(V)); SKULL[np.unique(np.concatenate(F))]=1; SKULL[EAR]=0; SKULL[V[BODY,1].max()-V[:,1]>2]=0
    RIM=np.zeros(len(V))
    for H in SCALP: e=np.array(H['edges']); edge=[i for i,b in enumerate(H['by']) if len(b)<2]; RIM[e[edge].ravel()]=1; RIM[H['n']+np.array(edge)]=1
    RIM=np.minimum(eased(RIM,3)*2,1)*(SKULL>0)   # where fine and coarse meet
    SKULL*=1-np.minimum(eased(EAR*1.,4)*3,1)   # hair gives way to the ears
    return F
LIDS=.15   # how far the eyes are shut
def head_shape(v,sex):
    """A calm face with its mouth shut, and the head as big as people's are: the chin stays on the neck, and the whole height stays."""
    v=v+LIDS*sum(target(f'{r}/eye-{e}-closure','expression/units') for r in('african','asian','caucasian') for e in('left','right'))/3
    for which in (FACE,OWN[sex]):
        for f,k in which.items():
            folder,name=f.split('/')
            for side in (('l-','r-') if folder in('ears','cheek','eyes') else ('',)): v=v+k*target(side+name,folder)
    for a,b in SEAMS: v[a]=v[b]=(v[a]+v[b])/2
    v[SEAMS[:,0],2]-=.012   # a line between the lips
    for _ in range(60):
        for p,q in NOSTRILS.items(): v[p]=v[q].mean(0)+[0,.0005,0]
    for side,rings in zip('lr',EYES):
        c=v[sorted(joints[side+'-eye'])].mean(0); r=.142
        near=BODY[np.linalg.norm(v[BODY]-c,axis=1)<r+.011]; d=v[near]-c   # lids lie on the ball, as thick as lids are
        v[near]=c+d/np.linalg.norm(d,axis=1)[:,None]*(r+.011)
        edge=v[rings[0]]; mid=edge.mean(0)
        for k,f in zip(KEPT,(1.0,.82,.56,.3)):
            q=mid+(edge-mid)*f; q=(np.roll(q,1,0)+np.roll(q,-1,0)+2*q)/4; edge=mid+(q-mid)/f; d=q-c; d[:,2]=np.sqrt(np.maximum(r*r-d[:,0]**2-d[:,1]**2,1e-4)); v[rings[k]]=c+d
    v=eased(v,8,RIM[:,None])
    # Against its height a man's head is 1/7.55 and a woman's 1/7.45 (ANSUR), and both are wider above the ears than the averages.
    wide,tall,deep={'male':(1.065,1.02,.975),'female':(1.055,1.07,1.01)}[sex]
    top=v[BODY,1].max(); y=top-v[:,1]; head=1-ramp(y,2.1,3.1); upper=1-ramp(y,.6,1.9)
    mid=v[EARS,2].mean()
    v[:,0]*=1+(wide-1)*head*(.35+.65*upper*ramp(y,-.2,.7))
    v[:,0]*=1-.03*np.exp(-(y/.4)**2)   # a rounder crown
    # A woman's jaw is narrower for her head.
    if sex=='female': v[:,0]*=1-.13*ramp(y,1.2,1.9)*(1-ramp(y,1.95,2.3))*ramp(v[:,2],mid-.5,mid)
    if sex=='female': v[:,0]*=1+.065*ramp(y,1.8,2.15)*(1-ramp(y,2.9,3.4))*(1-ramp(v[:,2],mid+.1,mid+.5))
    v[:,2]=mid+(v[:,2]-mid)*(1+(deep-1)*head)
    v[:,1]=top-(y+(tall-1)*np.minimum(y,2.2)*head)
    return head_hair(v,sex)
HAIR={'male':dict(line=[(-90,1.64),(-60,1.60),(-38,1.45),(-22,1.14),(-8,.99),(6,.97),(13,1.16),(20,1.16),(26,.90),(40,.68),(56,.51),(70,.46),(90,.48)],edge=.10),
      'female':dict(line=[(-90,1.72),(-60,1.64),(-38,1.45),(-22,1.14),(-8,.99),(6,.96),(15,1.08),(23,1.03),(34,.78),(50,.58),(68,.45),(90,.41)],edge=.11)}
def head_hair(v,sex):
    """Hair as part of the form, like a sculptor's: hers is combed back into a low bun, his is a short crop."""
    top=v[BODY,1].max(); mid=v[EARS,2].mean(); y=top-v[:,1]; z=v[:,2]-mid; x=v[:,0]; h=HAIR[sex]
    inside=np.interp(np.degrees(np.arctan2(z,np.abs(x))),*zip(*h['line']))-y   # how far up from the hairline
    c=np.array([0,top-.95,mid-.05]); d=v-c; u=unit_(d)
    t=eased(ramp(inside,-.02,h['edge'])*SKULL,2)[:,None]
    if sex=='male':
        up=ramp(u[:,1],.15,.8); thick=.022+.07*up+.055*up*ramp(z,.3,.9); thick*=.45+.55*np.maximum(ramp(inside,0,.55),ramp(z,.1,.5))   # shorter towards the neck
        comb=.007*np.cos(x*(38+3*np.sin(z*3)))*up+.003*np.sin(z*30+y*12)*(1-up)
        w=v+u*t*(thick+comb)[:,None]
    else:
        bun=np.array([0,-.50,-.93]); axis=unit_(bun); R=.30; across=np.array([1.,0,0]); down=np.cross(axis,across)
        turn=np.arctan2(u@down,u@across); far=np.degrees(np.arccos(np.clip(u@axis,-1,1)))   # round the bun, and away from it
        thick=.027+.05*ramp(u[:,1],.1,.8)
        comb=.011*np.cos(turn*22)*ramp(far,22,45)*ramp(inside,.06,.45)
        w=v+u*t*(thick+comb)[:,None]
        # The bun: that piece of skin blown up into a ball.
        side=unit_(u-axis*(u@axis)[:,None]); k=np.clip(far/18,0,1); a=np.radians(122)*k**1.2; middle=np.exp(-(far/5)**2)*(SKULL>0)
        C=c+axis*((w-c)@axis@middle/middle.sum()+R*.38)
        ball=C+(axis*(.86*np.cos(a)*(1+.03*np.cos(a*5)))[:,None]+side*np.sin(a)[:,None])*R
        b=(eased(1-ramp(far,17.5,20.5),1)*(SKULL>0))[:,None]; w=w*(1-b)+ball*b
        for _ in range(8):   # evenly spread over it
            m=eased(w,1,b); m=C+unit_(m-C)*np.linalg.norm(w-C,axis=1,keepdims=True); w=w*(1-b)+m*b
    # The head with its hair stays as tall as the head was.
    w[:,1]-=(w[BODY,1].max()-top)*(1-ramp(y,.3,2.2))
    return w
def unit_(a): return a/np.maximum(np.linalg.norm(a,axis=-1,keepdims=True),1e-9)
def eased(x,times,w=1.):
    """x with each point nearer to what's round it."""
    for _ in range(times):
        s=np.zeros_like(x); np.add.at(s,NEXT[:,0],x[NEXT[:,1]]); x=x+(s/(DEG if x.ndim==1 else DEG[:,None])-x)*w*.6
    return x
def head_neck():
    """1 on the neck, which gets smoothed. The face, the ears and the body keep their detail."""
    y=V[used,1].max()-V[used,1]; return ramp(y,2.7,3.4)*(1-ramp(y,3.9,4.6))
def head_nape(x):
    """The back of the neck runs on into the skull and the back, without a ledge."""
    y=V[used,1].max()-V[used,1]; back=1-ramp(V[used,2],-.35,.15)
    return smooth(x,25,back*ramp(y,1.2,1.9)*(1-ramp(y,2.5,3.5))*.8)
def head_fine(G):
    """The faces that get four times as many points: everything above the collarbones."""
    y=V[used,1]; return [y[f].mean()>y.max()-3.9 for f in G]
def halved(faces,which,n=None):
    """Each of these faces in four (Catmull-Clark), and the ones next to them joined on without gaps."""
    n=n or max(max(f) for f in faces)+1; edge={}; mid=[]; mine=[f for f,w in zip(faces,which) if w]; rest=[f for f,w in zip(faces,which) if not w]
    for k,f in enumerate(mine):
        for i in range(len(f)): edge.setdefault(frozenset((f[i-1],f[i])),[]).append(k)
    E=list(edge); at={e:n+i for i,e in enumerate(E)}; F0=n+len(E); out=[]
    for k,f in enumerate(mine):
        for i,p in enumerate(f): out.append([p,at[frozenset((p,f[(i+1)%len(f)]))],F0+k,at[frozenset((p,f[i-1]))]])
    for f in rest:
        g=[]
        for i,p in enumerate(f):
            g.append(p); e=at.get(frozenset((p,f[(i+1)%len(f)])))
            if e is not None: g.append(e)
        k=next((i for i,p in enumerate(g) if p>=n),0); out.append(g[k:]+g[:k])   # the fan starts at a new point, so no flat triangle
    return dict(given=faces,faces=out,n=n,mine=mine,edges=[tuple(e) for e in E],by=list(edge.values()))
def finer(x,G,plain=False):
    """The points for halved(): x with the new ones after it. `plain`: only in between, for weights."""
    n=G['n']; mid=np.array([x[f].mean(0) for f in G['mine']]); e=np.array(G['edges']); half=(x[e[:,0]]+x[e[:,1]])/2
    both=np.array([len(b)==2 for b in G['by']]); b=np.array([b if len(b)==2 else [b[0],b[0]] for b in G['by']])
    if plain: return np.concatenate([x,half,mid])
    edge=np.where(both[:,None],(half+(mid[b[:,0]]+mid[b[:,1]])/2)/2,half)
    y=x.copy(); deg=np.zeros(n); mf=np.zeros((n,3)); me=np.zeros((n,3)); rim=np.zeros(n,bool); rim[e[~both].ravel()]=True
    for f,m in zip(G['mine'],mid): deg[f]+=1; mf[f]+=m
    for k in (0,1): np.add.at(me,e[:,k],half)
    i=(deg>0)&~rim; d=deg[i,None]; y[i]=(mf[i]/d+2*me[i]/d+(d-3)*x[i])/d
    return np.concatenate([y,edge,mid])
F=head_closed(F); F=head_scalp(F)
W=json.load(open(R+'rigs/standard/weights.default.json'))['weights']
W['head']=W['head']+[[i,1] for i in range(SCALP[0]['n'],len(V))]   # the scalp's new points
def weight(pred):
    w=np.zeros(len(V))
    for b,l in W.items():
        if pred(b):
            for i,x in l: w[i]+=x
    return w
hand=('wrist','finger','metacarpal')
segs=[weight(lambda b:True)]
arm=lambda s:weight(lambda b:b.endswith(s) and b.startswith(('upperarm','lowerarm')+hand))
leg=lambda s:weight(lambda b:b.endswith(s) and b.startswith(('upperleg','lowerleg','foot','toe')))
S=[arm('.R'),arm('.L'),leg('.R'),leg('.L')]
tot=np.maximum(segs[0],1e-6); S=[s/tot for s in S]
head=weight(lambda b:b in('head','jaw') or b.startswith(('eye','levator','oculi','orbic','oris','risor','special','tempor','tongue')))/tot
breast=weight(lambda b:b.startswith('breast'))/tot
used=np.unique(np.concatenate(F)); new=-np.ones(len(V),int); new[used]=range(len(used))
T=np.array([[new[f[0]],new[f[i]],new[f[i+1]]] for f in F for i in range(1,len(f)-1)])
E=np.unique(np.sort(np.concatenate([[(new[f[i]],new[f[(i+1)%len(f)]]) for i in range(len(f))] for f in F]),axis=1),axis=0)
n=len(used)
def smooth(x,k,w):
    deg=np.zeros(n); np.add.at(deg,E[:,0],1); np.add.at(deg,E[:,1],1)
    for _ in range(k):
        for lam in (.5,-.52) if k>0 and w is None else (.5,):
            a=np.zeros_like(x); np.add.at(a,E[:,0],x[E[:,1]]); np.add.at(a,E[:,1],x[E[:,0]])
            d=(a/deg[:,None]-x)*lam
            x=x+(d if w is None else d*w[:,None])
    return x
# How people differ. A body isn't only wider or narrower than the standard: weight goes to the stomach, hips and face before
# the wrists. MakeHuman's own weights, muscles, ages, heights and proportions are mixed into 400 made-up adults (always
# the same ones), all 1 tall, and the few shapes that explain most of their differences are kept: `ways`. body3d.js mixes them.
WAYS=8
rng=np.random.default_rng(1)
area=np.zeros(len(V)); _x=V[used]; np.add.at(area,used[T].ravel(),np.repeat(np.linalg.norm(np.cross(_x[T[:,1]]-_x[T[:,0]],_x[T[:,2]]-_x[T[:,0]]),axis=1),3))
area*=np.where(head>.5,.3,1)*np.where(weight(lambda b:b.startswith(hand+('toe','foot')))/tot>.5,.1,1)  # the body counts, not the face and fingers
BUILT={'male':1,'female':.6}
def ways(sex):
    """WAYS shapes to add to the standard V, each as big as one standard deviation."""
    age=('young','old'); cache={}
    t=lambda n:cache[n] if n in cache else cache.setdefault(n,target(n))
    def mix(name,a,m,w):
        """A shape between MakeHuman's ages, muscles and weights. m and w go from -1 to 1."""
        o=0
        for i,ka in((0,1-a),(1,a)):
            for k,km in(('minmuscle',max(-m,0)),('averagemuscle',1-abs(m)),('maxmuscle',max(m,0))):
                for l,kw in(('minweight',max(-w,0)),('averageweight',1-abs(w)),('maxweight',max(w,0))):
                    if ka*km*kw>1e-9: o=o+ka*km*kw*t(name(age[i],k,l))
        return o
    std=V+sum(t(f'{r}-{sex}-young') for r in('african','asian','caucasian'))/3+t(f'universal-{sex}-young-averagemuscle-averageweight')
    def one(x):  # 1 tall, feet on the floor, the middle of the body at 0
        y=x[used][:,1]; return (x-[0,y.min(),(x[:,2]*area).sum()/area.sum()])/(y.max()-y.min())
    # MakeHuman's most muscular body is a lean runner's. People who lift weights get a full chest, a broad back and strong thighs.
    built=sum(k*target(f'{f}/{n}-incr','.') for f,ns in {'torso':{'torso-muscle-pectoral':1,'torso-muscle-dorsi':1,'torso-vshape':.3},'arms':{f'{s}-{n}':1 for s in 'lr' for n in('upperarm-muscle','upperarm-shoulder-muscle','lowerarm-muscle')},'legs':{f'{s}-{n}':1 for s in 'lr' for n in('upperleg-muscle','lowerleg-muscle')}}.items() for n,k in ns.items())
    P=[]
    for _ in range(400):
        a,m,w=rng.uniform(0,.6),*np.clip(rng.normal(0,.55,2),-1,1); h,p=np.clip(rng.normal(0,(.35,.5)),-1,1); race=rng.dirichlet([1,1,1])
        x=V+sum(race[i]*((1-a)*t(f'{r}-{sex}-young')+a*t(f'{r}-{sex}-old')) for i,r in enumerate(('african','asian','caucasian')))
        x=x+mix(lambda g,k,l:f'universal-{sex}-{g}-{k}-{l}',a,m,w)
        x=x+abs(h)*mix(lambda g,k,l:f'height/{sex}-{g}-{k}-{l}-{"max" if h>0 else "min"}height',a,m,w)
        x=x+abs(p)*mix(lambda g,k,l:f'proportions/{sex}-{g}-{k}-{l}-{"ideal" if p>0 else "uncommon"}proportions',a,m,w)
        b=np.clip(rng.normal(-.1,.7),0,1.6); x=x+b*BUILT[sex]*built; P.append(one(x).ravel())
    D=np.array(P); D-=D.mean(0); q=np.sqrt(np.repeat(area,3)); G=(D*q)@(D*q).T
    e,U=np.linalg.eigh(G); e,U=e[::-1][:WAYS],U[:,::-1][:,:WAYS]
    print(sex,'ways explain',(e/np.trace(G)).round(3),round(e.sum()/np.trace(G),3))
    y=std[used][:,1]
    return [(U[:,k]@D).reshape(-1,3)/np.sqrt(len(D))*(y.max()-y.min()) for k in range(WAYS)]
def spread(x,w,d,many=1500):
    """Smooth moves `d` [way][point] kept at only some of the points, `at`, for body3d.js to spread over the rest (see waysOf there)."""
    q=np.concatenate([x,w*.1],1); near=np.full(len(q),9.); at=[int(x[:,1].argmax())]
    while len(at)<many:
        near=np.minimum(near,((q-q[at[-1]])**2).sum(1)); at.append(int(near.argmax()))
    D=((q[at][:,None]-q[at][None])**2).sum(2); K=np.clip(1-D/.0008,0,1)**2; K/=K.sum(1,keepdims=True)
    o=[]
    for m in d:
        c=m[at].copy()
        for _ in range(3): c+=m[at]-K@c  # what spreading takes off is put on first
        o.append(c)
    return at,np.array(o)
tips={}
b64=lambda a,t:base64.b64encode(np.asarray(a).astype(t).tobytes()).decode()
def body(sex):
    """Average weight, with a little more muscle than average below the neck: knees, calves and shoulders get their form from it."""
    a,b=(target(f'universal-{sex}-young-{m}muscle-averageweight') for m in('average','max'))
    # Arms out to the side make MakeHuman's shoulders high and square. A woman's are rounder and run down into the arm.
    if sex=='female': a=a+.4*sum(target(f'{s}-upperarm-shoulder-muscle-decr','arms') for s in 'lr')
    return a+(b-a)*(MUSCLE[sex]*(1-head))[:,None]+{'male':.4,'female':.1}[sex]*sum(target(f'{s}-hand-fingers-diameter-incr','hands') for s in 'lr')   # refining makes thin fingers thinner
MUSCLE={'male':.35,'female':.25}

# --- The pose: arms hanging a little away from the body, palms to the thighs, loose fingers, feet under the hips. ---
# MakeHuman stands with its arms out, elbows bent and fingers spread. Its own skeleton and skin weights move it.
RIG=json.load(open(R+'rigs/standard/rig.default.json')); RIG=RIG.get('bones',RIG)
def unit(a): return a/np.linalg.norm(a)
def spin(axis,deg):
    """Turning about an axis, as a matrix."""
    x,y,z=unit(np.array(axis,float)); a=np.radians(deg); K=np.array([[0,-z,y],[z,0,-x],[-y,x,0]])
    return np.eye(3)+np.sin(a)*K+(1-np.cos(a))*K@K
def aim(a,b):
    """The shortest turn from one direction to another."""
    a,b=unit(a),unit(b); c=np.cross(a,b); s=np.linalg.norm(c)
    return np.eye(3) if s<1e-9 else spin(c,np.degrees(np.arctan2(s,a@b)))
def frame(along,side):
    a=unit(along); s=unit(side-a*(side@a)); return np.stack([a,s,np.cross(a,s)],1)
def quat(m):
    """A turn as a quaternion (w, x, y, z), w not negative."""
    w=np.sqrt(max(1+np.trace(m),1e-12))/2
    return np.array([w,(m[2,1]-m[1,2])/4/w,(m[0,2]-m[2,0])/4/w,(m[1,0]-m[0,1])/4/w])
def times(a,b):
    w,x=a[...,:1],a[...,1:]; v,y=b[...,:1],b[...,1:]
    return np.concatenate([w*v-(x*y).sum(-1,keepdims=True),w*y+v*x+np.cross(x,y)],-1)
# Lengths as shares of the height, where MakeHuman's are short (most of all the woman's arms and feet): shoulder joint to
# elbow to wrist as in de Leva 1996, the straight hand and the foot as in the ANSUR II survey.
LENGTHS={'male':dict(upperarm=.158,lowerarm=.154,hand=.110,foot=.154,shoulders=.004,palm=1),'female':dict(upperarm=.157,lowerarm=.149,hand=.110,foot=.150,shoulders=.002,palm=.95)}
DROP={'male':3,'female':6}   # degrees: a woman's shoulders slope more
def sized(v,J,sex):
    """The body before posing, with arms, hands and feet of those lengths."""
    h=np.ptp(v[used,1]); L=LENGTHS[sex]; v=v.copy(); J=dict(J); move=np.zeros_like(v)
    for s in 'LR':
        o=1 if s=='L' else -1; j=lambda n:J[s.lower()+'-'+n]; far=lambda a,b:np.linalg.norm(a-b)
        def along(a,b,want): u=unit(b-a); return np.eye(3)+(want*h/far(a,b)-1)*np.outer(u,u)
        sh,el,wr,an=j('shoulder'),j('elbow'),j('hand'),j('ankle')
        out=np.array([o*L['shoulders']*h,0,0]); up=along(sh,el,L['upperarm']); low=along(el,wr,L['lowerarm'])
        el2=sh+out+up@(el-sh); wr2=el2+low@(wr-el)
        line=[wr]+[j(f'finger-3-{k}') for k in(1,2,3,4)]; across=unit(j('finger-2-1')-j('finger-5-1'))
        hand=(np.eye(3)-(1-L['palm'])*np.outer(across,across))*L['hand']*h/(sum(far(a,b) for a,b in zip(line,line[1:]))+TIP*h)
        mine=weight(lambda b:b.endswith('.'+s) and b.startswith(('foot','toe')))>.5
        # Feet get longer and a little wider, not higher.
        k=L['foot']*h/np.ptp(v[used][mine[used],2]); foot=np.diag([1+(k-1)*.5,1,k])
        for bones,(M,a,b) in {('clavicle',):(np.eye(3),sh,sh+out*.3),('shoulder01',):(np.eye(3),sh,sh+out*.7),('upperarm',):(up,sh,sh+out),('lowerarm',):(low,el,el2),
                 ('wrist','metacarpal','finger'):(hand,wr,wr2),('foot','toe'):(foot,an,an)}.items():
            move+=weight(lambda n:n.endswith('.'+s) and n.startswith(bones))[:,None]*((v-a)@M.T+b-v)
            for n in list(J):
                if n.startswith(s.lower()+'-') and any(n[2:].startswith(p) for p in {'clavicle':(),'shoulder01':('scapula',),'upperarm':('shoulder',),'lowerarm':('elbow',),'wrist':('hand','finger'),'foot':('toe','foot')}[bones[0]]): J[n]=M@(J[n]-a)+b
    return v+move,J
TIP=.004  # how far the skin goes past the last joint of the middle finger
def turns(v,J,s,drop):
    """Each moving bone of one side: {name: (turn, where its start was, where it goes)}."""
    o=1 if s=='L' else -1; j=lambda n:J[s.lower()+'-'+n]; out=(lambda x,y,z:np.array([o*x,y,z],float)); B={}
    def put(name,G,a,parent=None):
        P=B.get(parent); B[name]=(G,a,a if P is None else P[0]@(a-P[1])+P[2]); return G
    tip=lambda n:v[RIG[n+'.'+s]['tail']['vertex_indices']].mean(0)
    # Arms. The collarbone drops a little with the arm.
    G=put('clavicle',spin([0,0,1],-o*drop),j('clavicle')); put('shoulder01',G,j('scapula'),'clavicle')
    G=aim(G@(j('elbow')-j('shoulder')),out(np.tan(np.radians(17)),-1,-.05))@G
    put('upperarm01',G,j('shoulder'),'shoulder01'); put('upperarm02',G,tip('upperarm01'),'upperarm01')
    low=unit(out(np.tan(np.radians(14)),-1,.12)); G=aim(G@(j('hand')-j('elbow')),low)@G
    knuckle=j('finger-3-1')-j('hand'); rest=frame(knuckle,j('finger-2-1')-j('finger-5-1'))
    hand=frame(out(np.tan(np.radians(9)),-1,.13),out(-np.tan(np.radians(18)),0,1))
    H=hand@rest.T; D=H@G.T; twist=np.degrees(2*np.arctan2(quat(D)[1:]@low,quat(D)[0]))
    put('lowerarm01',spin(low,twist*.35)@G,j('elbow'),'upperarm02'); put('lowerarm02',spin(low,twist*.75)@G,tip('lowerarm01'),'lowerarm01')
    put('wrist',H,j('hand'),'lowerarm02')
    for k in range(1,5): put(f'metacarpal{k}',H,j('hand-3' if k<3 else 'hand-2'),'wrist')
    L,A=hand[:,0],hand[:,1]; palm=np.cross(L,A)*(1 if (np.cross(L,A)@out(-1,0,0))>0 else -1)
    for f,(fan,*bend) in {2:(2,9,18,24),3:(0,12,22,28),4:(-2,15,25,31),5:(-5,18,28,34)}.items():
        G=H; up=f'metacarpal{f-1}'
        for k,b in enumerate(bend,1):
            b=np.radians(b); to=np.cos(b)*(L+np.tan(np.radians(fan))*A)+np.sin(b)*palm
            G=put(f'finger{f}-{k}',aim(G@(j(f'finger-{f}-{k+1}')-j(f'finger-{f}-{k}')),to)@G,j(f'finger-{f}-{k}'),up); up=f'finger{f}-{k}'
    G=H; up='wrist'
    for k,(l,p,a) in enumerate(((.76,.44,.52),(.88,.40,.22),(.92,.40,.08)),1):
        G=put(f'finger1-{k}',aim(G@(j(f'finger-1-{k+1}')-j(f'finger-1-{k}')),l*L+p*palm+a*A)@G,j(f'finger-1-{k}'),up); up=f'finger1-{k}'
    # Legs: turned in at the hip, knees nearly straight.
    hip,knee,ankle=j('upper-leg'),j('knee'),j('ankle'); wide=.077*(v[used,1].max()-v[used,1].min())
    inward=np.degrees(np.arctan2(o*ankle[0]-o*hip[0],hip[1]-ankle[1])-np.arcsin((wide-o*hip[0])/(hip[1]-ankle[1])))
    G=spin([0,0,1],-o*inward)
    put('upperleg01',spin([1,0,0],1)@G,hip); put('upperleg02',B['upperleg01'][0],tip('upperleg01'),'upperleg01')
    put('lowerleg01',spin([1,0,0],-2.5)@G,knee,'upperleg02'); put('lowerleg02',B['lowerleg01'][0],tip('lowerleg01'),'lowerleg01')
    put('foot',spin([0,1,0],o*8),ankle,'lowerleg02')
    for b in W:
        if b.startswith('toe') and b.endswith(s): n='toe-'+b[3:6]; put(b[:-2],B['foot'][0],j(n),'foot' if b[5]=='1' else 'foot')
    return {k+'.'+s:b for k,b in B.items()}
def fair(inside):
    """For filling in these points as the calmest surface that runs on smoothly from what's round them: (them, the ones they follow, how)."""
    near=[[] for _ in range(n)]
    for p,q in E.tolist(): near[p].append(q); near[q].append(p)
    I=np.where(inside)[0]; one=sorted({q for p in I for q in near[p]}|set(I.tolist())); two=sorted({q for p in one for q in near[p]}|set(one)); at={p:i for i,p in enumerate(two)}
    L=np.zeros((len(one),len(two)))
    for i,p in enumerate(one):
        L[i,at[p]]=-1
        for q in near[p]: L[i,at[q]]+=1/len(near[p])
    M=L.T@L; i=[at[p] for p in I]; o=[k for k in range(len(two)) if k not in set(i)]
    return I,np.array(two)[o],-np.linalg.solve(M[np.ix_(i,i)],M[np.ix_(i,o)])
def filled(x,f):
    I,o,K=f; x=x.copy(); x[I]=K@x[o]; return x
# Between the legs: nothing of what's there in MakeHuman's mesh is kept, for both. Chosen on its own base shape, so it's always the same points.
_b=V[used]; PLAIN=fair((abs(_b[:,0])<.42)&(_b[:,1]<.55)&(_b[:,1]>-.6)&(_b[:,2]>-.02)&(_b[:,2]<1.5)&(tot[used]>0))
def plain(x,J):
    """Smooth and neutral between the legs, for both."""
    return filled(x,PLAIN)
def round_off(x,at,r,far,size,times=3):
    """Takes out folds smaller than `size` within `r` of a place, fading out to `far`, by distance. More `times` keep more of the form itself."""
    d=np.linalg.norm(x-at,axis=1); I=np.where(d<far+2.5*size)[0]; w=1-ramp(d[I],r,far)
    K=np.exp(-((x[I][:,None]-x[I][None])**2).sum(2)/(2*size**2))*area_(x)[I]; K/=K.sum(1,keepdims=True)
    left=x[I]
    for _ in range(times): left=left-K@left   # what even several rounds don't bring back
    x=x.copy(); x[I]-=left*w[:,None]; return x
def chest(x,full):
    """No creases under or beside the breast, which keeps its form: `full` is how much fuller, for what that took off."""
    for side in (-1,1):
        tip=x[tips[side]]; x=round_off(x,tip+[side*.1,-.3,-.2],.8,1.4,.2,6)
        x=x+np.exp(-((x-tip)**2).sum(1)/.6**2)[:,None]*[0,0,full]
    return x
# Knees and elbows, which are almost tubes in MakeHuman: (way round the limb in degrees: 0 front, 90 outside, 180 back; how
# far up from the joint; how wide round and up; how far out), in tenths of a metre on someone 1.67 m tall.
KNEE=[(0,.16,26,.24,.075),(62,.12,22,.3,-.032),(-62,.12,22,.3,-.04),(0,-.56,24,.2,.03),(-48,.68,28,.32,.045),(42,.85,28,.32,.03),(180,.0,30,.42,-.075),(138,.1,15,.5,.03),(-138,.1,15,.5,.03)]
ELBOW=[(180,.06,30,.2,.045),(128,.06,24,.22,-.035),(-128,.06,24,.22,-.035),(0,.03,50,.15,-.035),(95,-.3,30,.35,.03)]
def formed(x,J):
    """Kneecaps with a hollow on each side and behind, and the point of the elbow."""
    m=np.zeros_like(x); c=np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]])
    for k in range(3): np.add.at(m,T[:,k],c)
    m/=np.linalg.norm(m,axis=1,keepdims=True)+1e-12; out=np.zeros(n)
    for l,(a,b,c,bumps) in enumerate([('shoulder','elbow','hand',ELBOW)]*2+[('upper-leg','knee','ankle',KNEE)]*2):
        s='rl'[l%2]; o=1 if s=='l' else -1; a,b,c=(J[f'{s}-{k}'] for k in(a,b,c)); up=unit(unit(a-b)+unit(b-c)); mine=S[l][used]>.5
        t=(x-b)@up; side=unit(np.cross([0,1,0],[0,0,1.])*o-up*(up@np.array([o,0,0.]))); front=np.cross(side,up)*o; front=front if front[2]>0 else -front
        near=mine&(abs(t)<.2); q=x[near]-b; c0=(np.array([(q@side).min()+(q@side).max(),(q@front).min()+(q@front).max()]))/2
        turn=np.degrees(np.arctan2((x-b)@side-c0[0],(x-b)@front-c0[1]))
        for w,h,rw,rh,by in bumps:
            d=(turn-w+180)%360-180; out+=mine*(abs(t)<1.8)*by*np.exp(-(d/rw)**2/2-((t-h)/rh)**2/2)
    return x+m*(out*FORM)[:,None]
FORM=1.2   # refining the skin takes some of it off again
def area_(x):
    """How much skin each point stands for."""
    a=np.zeros(n); np.add.at(a,T.ravel(),np.repeat(np.linalg.norm(np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]),axis=1),3)); return a
CALM=[]
def calm(m):
    """How a body differs (`m`, each point's move), without MakeHuman's small folds: a stomach grows as a whole, and the navel goes along."""
    if not CALM or CALM[0] is not standard:
        w=(1-weight(lambda b:b.startswith(hand+('foot','toe')))/tot)[used]*ramp(standard[:,1].max()-standard[:,1],.16,.24); I=np.where(w>.01)[0]
        q=np.concatenate([standard,np.stack([s[used] for s in S],1)*.1],1)[I].astype('f4'); a=area_(standard)[I]; K=np.empty((len(I),len(I)),'f4')
        for i in range(0,len(I),500): K[i:i+500]=np.exp(-((q[i:i+500,None]-q[None])**2).sum(2)/(2*.013**2))*a
        CALM[:]=[standard,I,w[I][:,None],K/K.sum(1,keepdims=True)]
    _,I,w,K=CALM; m=m.copy(); m[I]+=w*(K@m[I]-m[I]); return m
fingers=weight(lambda b:b.startswith(('finger','metacarpal')))[used]
# Where skin folds into itself in this pose, and how far round that it's softened: between thumb and palm, the armpit,
# between ring and little finger, and the bottom of the cleft behind.
SOFT=[(int(new[m(p)]),r) for p,r in((10485,.22),(1632,.42),(2296,.12),(2304,.12),(4232,.3),(4250,.3)) for m in(int,mirror)]
def posed(v,x,J,sex):
    """The skin (x, at the points in `used`) and the joints in the new pose: dual quaternions, so nothing collapses where it twists."""
    B={**turns(v,J,'L',DROP[sex]),**turns(v,J,'R',DROP[sex])}; q=np.zeros((len(V),4)); d=np.zeros((len(V),4)); left=tot.copy()
    for b,(G,a,to) in B.items():
        r=quat(G); t=to-G@a; e=times(np.array([0,*t]),r)/2
        for i,w in W[b]: q[i]+=w*r; d[i]+=w*e; left[i]-=w
    q[:,0]+=np.maximum(left,0); q,d=q[used],d[used]
    l=np.linalg.norm(q,axis=1,keepdims=True); q/=l; d/=l; c=q*[1,-1,-1,-1]
    y=times(times(q,np.concatenate([np.zeros((n,1)),x],1)),c)[:,1:]+2*times(d,c)[:,1:]
    # Bent knuckles, a little rounder: there and back, so that fingers don't get thinner.
    for k in range(24): y=smooth(y,1,fingers*(.9 if k%2==0 else -.94))
    J=dict(J)
    for s in 'LR':
        for k,b in {'shoulder':'upperarm01','elbow':'lowerarm01','hand':'wrist','upper-leg':'upperleg01','knee':'lowerleg01','ankle':'foot'}.items(): J[s.lower()+'-'+k]=B[b+'.'+s][2]
    for p,r in SOFT: d=np.linalg.norm(y-y[p],axis=1); y=smooth(y,12,1-ramp(d,r*.35,r))
    y=formed(y,J)
    # Where the back of the arm meets the back, a fold and not an edge.
    for s,o in (('l',1),('r',-1)): y=round_off(y,J[s+'-shoulder']+[-o*.1,-.75,-.75],.45,1.,.22,1)
    return y,J

# --- Finer skin: everything but the fingers is coarse in MakeHuman. Those faces become four each (Catmull-Clark) when the
# figure is loaded, in body3d.js: that's half the size to download. Here it's only done to know how tall the result is.
# MakeHuman is already fine enough round the nails and where there used to be detail: those faces stay as they are.
def big(G):
    """Which faces are worth it, by how much skin there is round them."""
    a=smooth(area_(V[used])[:,None],6,np.ones(n))[:,0]; return [a[f].mean()>SMALL for f in G]
SMALL=.0095
G=[[new[i] for i in f] for f in F]; split=[h or b for h,b in zip(head_fine(G),big(G))]
G=[f for f,w in zip(G,split) if w]+[f for f,w in zip(G,split) if not w]; many=sum(split); G=halved(G,[True]*many+[False]*(len(G)-many)); coarse=G['given']

out={'faces':b64([f+[65535]*(4-len(f)) for f in coarse],'<u2'),'split':int(many),'weights':b64((np.stack([s[used] for s in S],1)*255).round(),'u1'),'people':{}}
# Each person is made once as the standard, and then once with each way added, all in the same steps.
for sex,way,more in [(s,i,m) for s in('male','female') for i,m in enumerate([0,*ways(s)])]:
    v=V+more+sum(target(f'{r}-{sex}-young') for r in('african','asian','caucasian'))/3+body(sex)
    v=head_shape(v,sex)
    J={k:v[sorted(i)].mean(0) for k,i in joints.items()}
    v,J=sized(v,J,sex)
    x=v[used]
    x=x+(smooth(x,6,None)-x)*head_neck()[:,None]; x=head_nape(x)
    # Chest: no detail. Smoothed by distance, not by mesh, which is very dense there.
    big_=np.linalg.norm(np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]),axis=1); aw=np.zeros(n)
    for k in range(3): np.add.at(aw,T[:,k],big_)
    for side in (-1,1):
        ids=np.where((breast[used]>.3)&(x[:,0]*side>0))[0]
        if not way: tips[side]=ids[np.argmax(x[ids,2])]  # the same point for every way, or it jumps
        tip=x[tips[side]]
        for _ in range(3):
            d=np.linalg.norm(x-tip,axis=1); I=np.where(d<1)[0]; w=np.exp(-(d[I]/.5)**4)
            D=((x[I][:,None]-x[None])**2).sum(2); K=np.exp(-D/(2*.17**2))*aw
            y=x.copy(); y[I]+=(K@x/K.sum(1,keepdims=True)-x[I])*w[:,None]; x=y
    x=chest(x,.09 if sex=='female' else 0)
    x,J=posed(v,plain(x,J),J,sex)
    y=finer(x,G)[:,1]; lo=y.min(); h=y.max()-lo
    N=lambda p:((np.array(p)-[0,lo,0])/h)
    x=N(x)
    jj={k:N(J[k]).round(5).tolist() for k in J if any(s in k for s in('shoulder','elbow','hand','upper-leg','knee','ankle'))}
    if way:
        moves.append(calm(x-standard)); bones.append([(np.array(jj[k])-J0[k]).round(5).tolist() for k in J0])
        if way==WAYS:
            at,d=spread(standard,np.stack([s[used] for s in S],1),moves); big=np.abs(d).max((1,2))
            out['people'][sex]['ways']={'at':b64(at,'<u2'),'size':big.round(6).tolist(),'moves':b64((d/big[:,None,None]*32767).round(),'<i2'),'joints':{k:[b[i] for b in bones] for i,k in enumerate(J0)}}
        continue
    standard,J0,moves,bones=x,jj,[],[]
    out['people'][sex]={'xyz':b64((x*30000).round(),'<i2'),'joints':jj}
json.dump(out,open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'site/body3d.json'),'w'),separators=(',',':'))
