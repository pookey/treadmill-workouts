"""Makes site/body3d.json: a plain figure, like a shop mannequin, for a man and a woman, from MakeHuman's base mesh and shapes (CC0).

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
    d=np.zeros_like(V)
    for l in gzip.open(R+f'targets/{folder}/{n}.target.gz','rt'):
        p=l.split()
        if len(p)==4 and p[0]!='#': d[int(p[0])]=[float(x) for x in p[1:]]
    return d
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
    """Pairs of points that meet when the mouth and the eyes are shut: [[keep, join], ...]."""
    m=ring(F,494,7243); out=[[m[k],m[19-k]] for k in range(-9,10)]   # from the middle of the lower lip, 19 on is the upper
    lid=np.array(ring(F,13353,13352)); other=np.array([mirror(i) for i in lid])
    for l in (lid,other):
        k=int(np.argmin(abs(V[l,0]))); l=np.roll(l,-k); out+=[[l[i],l[-i]] for i in range(1,14)]   # from the corner by the nose
    return np.array(out),[m,list(lid),list(other)]
def head_closed(F):
    """Sews the lips and the lids together, and leaves out the mouth and the eye sockets behind them."""
    cut={frozenset((r[i-1],r[i])) for r in RINGS for i in range(len(r))}; at={}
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
SEAMS,RINGS=seams(); NOSTRILS=nostrils(); OUTSIDE=int(np.argmax([abs(V[f,0]).max() for f in F]))   # a fingertip is surely outside
SHUT=sum(target(f'{r}/eye-{e}-closure','expression/units') for r in('african','asian','caucasian') for e in('left','right'))/3
ramp=lambda x,a,b:(lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))
# Small changes to the average faces, from MakeHuman's own: {folder/shape: how much}.
FACE={'ears/ear-wing-decr':.4,'ears/ear-lobe-decr':.5,'ears/ear-shape-round':.5,'mouth/mouth-angles-up':.5,'mouth/mouth-scale-horiz-incr':.25,'chin/chin-prominent-incr':.3,'nose/nose-base-down':.5}
OWN={'male':{'ears/ear-scale-incr':.35},'female':{'cheek/cheek-volume-incr':.3,'chin/chin-width-decr':.35}}
def head_shape(v,sex):
    """A calm face with its eyes and mouth shut, and the head as big as people's are: the chin stays on the neck, and the whole height stays."""
    v=v+SHUT
    for f,k in {**FACE,**OWN[sex]}.items():
        folder,name=f.split('/')
        for side in (('l-','r-') if folder in('ears','cheek') else ('',)): v=v+k*target(side+name,folder)
    for a,b in SEAMS: v[a]=v[b]=(v[a]+v[b])/2
    v[SEAMS[:19,0],2]-=.012   # a line between the lips
    for _ in range(60):
        for p,q in NOSTRILS.items(): v[p]=v[q].mean(0)+[0,.0005,0]
    for l in RINGS[1:]:   # shut eyes show less of the ball
        c=v[l].mean(0); v[:,2]-=.022*np.exp(-(((v[:,:2]-c[:2])/[.16,.12])**2).sum(1))*ramp(v[:,2],0,.5)
    # Against its height a man's head is 1/7.55 and a woman's 1/7.45 (ANSUR), and both are wider above the ears than the averages.
    wide,tall,deep={'male':(1.065,1.02,.975),'female':(1.055,1.05,1.01)}[sex]
    top=v[BODY,1].max(); y=top-v[:,1]; head=1-ramp(y,2.1,3.1); upper=1-ramp(y,.6,1.9)
    mid=v[EARS,2].mean()
    v[:,0]*=1+(wide-1)*head*(.35+.65*upper*ramp(y,-.2,.7))
    v[:,0]*=1-.03*np.exp(-(y/.4)**2)   # a rounder crown
    v[:,2]=mid+(v[:,2]-mid)*(1+(deep-1)*head)
    v[:,1]=top-(y+(tall-1)*np.minimum(y,2.2)*head)
    return v
def head_keep():
    """1 where the skin keeps its detail (the face, the ears), 0 on the body, which gets smoothed."""
    y=V[used,1]; return ramp(y,y.max()-3.4,y.max()-2.7)
def head_nape(x):
    """The back of the neck runs on into the skull and the back, without a ledge."""
    y=V[used,1].max()-V[used,1]; back=1-ramp(V[used,2],-.35,.15)
    return smooth(x,25,back*ramp(y,1.2,1.9)*(1-ramp(y,2.5,3.5))*.8)
def head_fine(G):
    """The faces that get four times as many points: everything above the collarbones."""
    y=V[used,1]; return [y[f].mean()>y.max()-3.9 for f in G]
def halved(faces,which):
    """Each of these faces in four (Catmull-Clark), and the ones next to them joined on without gaps."""
    n=max(max(f) for f in faces)+1; edge={}; mid=[]; mine=[f for f,w in zip(faces,which) if w]; rest=[f for f,w in zip(faces,which) if not w]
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
    return dict(faces=out,n=n,mine=mine,edges=[tuple(e) for e in E],by=list(edge.values()))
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
F=head_closed(F)
W=json.load(open(R+'rigs/standard/weights.default.json'))['weights']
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
# Above the collarbones there are four times as many points, so that close up the head is round.
G=[[new[i] for i in f] for f in F]; G=halved(G,head_fine(G))
out={'tris':None,'people':{}}
for sex in('male','female'):
    v=V+sum(target(f'{r}-{sex}-young') for r in('african','asian','caucasian'))/3+target(f'universal-{sex}-young-averagemuscle-averageweight')
    v=head_shape(v,sex)
    J={k:v[sorted(i)].mean(0) for k,i in joints.items()}
    x=v[used]
    y=smooth(x,6,None); x=y+(x-y)*head_keep()[:,None]; x=head_nape(x)
    # Chest: no detail. Smoothed by distance, not by mesh, which is very dense there.
    area=np.linalg.norm(np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]),axis=1); aw=np.zeros(n)
    for k in range(3): np.add.at(aw,T[:,k],area)
    for side in (-1,1):
        ids=np.where((breast[used]>.3)&(x[:,0]*side>0))[0]; tip=x[ids[np.argmax(x[ids,2])]]
        for _ in range(3):
            d=np.linalg.norm(x-tip,axis=1); I=np.where(d<1)[0]; w=np.exp(-(d[I]/.5)**4)
            D=((x[I][:,None]-x[None])**2).sum(2); K=np.exp(-D/(2*.17**2))*aw
            y=x.copy(); y[I]+=(K@x/K.sum(1,keepdims=True)-x[I])*w[:,None]; x=y
    # Arms lowered a little, as in the check-in photos.
    for k,side in ((0,'r'),(1,'l')):
        c=J[side+'-shoulder'].copy(); a=np.radians(17)*(1 if side=='r' else -1); w=S[k][used]
        def turn(q,w):
            b=a*w; d=q-c; o=q.copy()
            o[...,0]=c[0]+d[...,0]*np.cos(b)-d[...,1]*np.sin(b); o[...,1]=c[1]+d[...,0]*np.sin(b)+d[...,1]*np.cos(b); return o
        x=turn(x,w)
        for j in J:
            if j.startswith(side+'-') and ('elbow' in j or 'hand' in j): J[j]=turn(J[j],1.)
    x=finer(x,G)
    lo=x[:,1].min(); h=x[:,1].max()-lo
    N=lambda p:((np.array(p)-[0,lo,0])/h)
    x=N(x)
    jj={k:N(J[k]).round(5).tolist() for k in J if any(s in k for s in('shoulder','elbow','hand','upper-leg','knee','ankle'))}
    out['people'][sex]={'xyz':base64.b64encode((x*30000).round().astype('<i2').tobytes()).decode(),'joints':jj}
out['tris']=base64.b64encode(np.array([[f[0],f[i],f[i+1]] for f in G['faces'] for i in range(1,len(f)-1)]).astype('<u2').tobytes()).decode()
out['weights']=base64.b64encode((finer(np.stack([s[used] for s in S],1),G,True)*255).round().astype('u1').tobytes()).decode()
json.dump(out,open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'site/body3d.json'),'w'),separators=(',',':'))
