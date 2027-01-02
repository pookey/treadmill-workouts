"""Makes site/body3d.json: a plain, faceless figure for a man and a woman, from MakeHuman's base mesh and shapes (CC0).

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
def target(n):
    d=np.zeros_like(V)
    for l in gzip.open(R+'targets/macrodetails/'+n+'.target.gz','rt'):
        p=l.split()
        if len(p)==4 and p[0]!='#': d[int(p[0])]=[float(x) for x in p[1:]]
    return d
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
    P=[]
    for _ in range(400):
        a,m,w=rng.uniform(0,.6),*np.clip(rng.normal(0,.55,2),-1,1); h,p=np.clip(rng.normal(0,(.35,.5)),-1,1); race=rng.dirichlet([1,1,1])
        x=V+sum(race[i]*((1-a)*t(f'{r}-{sex}-young')+a*t(f'{r}-{sex}-old')) for i,r in enumerate(('african','asian','caucasian')))
        x=x+mix(lambda g,k,l:f'universal-{sex}-{g}-{k}-{l}',a,m,w)
        x=x+abs(h)*mix(lambda g,k,l:f'height/{sex}-{g}-{k}-{l}-{"max" if h>0 else "min"}height',a,m,w)
        x=x+abs(p)*mix(lambda g,k,l:f'proportions/{sex}-{g}-{k}-{l}-{"ideal" if p>0 else "uncommon"}proportions',a,m,w)
        P.append(one(x).ravel())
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
    D=((q[at][:,None]-q[at][None])**2).sum(2); I=np.argsort(D,1,kind='stable')[:,:10]
    K=np.exp(-np.take_along_axis(D,I,1)/(2*.012**2)); K/=K.sum(1,keepdims=True)
    o=[]
    for m in d:
        c=m[at].copy()
        for _ in range(3): c+=m[at]-(c[I]*K[:,:,None]).sum(1)  # what spreading takes off is put on first
        o.append(c)
    return at,np.array(o)
tips={}
b64=lambda a,t:base64.b64encode(np.asarray(a).astype(t).tobytes()).decode()
drop=None
out={'tris':None,'people':{}}
# Each person is made once as the standard, and then once with each way added, all in the same steps.
for sex,way,more in [(s,i,m) for s in('male','female') for i,m in enumerate([0,*ways(s)])]:
    v=V+more+sum(target(f'{r}-{sex}-young') for r in('african','asian','caucasian'))/3+target(f'universal-{sex}-young-averagemuscle-averageweight')
    J={k:v[sorted(i)].mean(0) for k,i in joints.items()}
    x=v[used]
    x=smooth(x,6,None)
    # Chest: no detail. Smoothed by distance, not by mesh, which is very dense there.
    area=np.linalg.norm(np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]),axis=1); aw=np.zeros(n)
    for k in range(3): np.add.at(aw,T[:,k],area)
    for side in (-1,1):
        ids=np.where((breast[used]>.3)&(x[:,0]*side>0))[0]; 
        if not way: tips[side]=ids[np.argmax(x[ids,2])]  # the same point for every way, or it jumps
        tip=x[tips[side]]
        for _ in range(3):
            d=np.linalg.norm(x-tip,axis=1); I=np.where(d<1)[0]; w=np.exp(-(d[I]/.5)**4)
            D=((x[I][:,None]-x[None])**2).sum(2); K=np.exp(-D/(2*.17**2))*aw
            y=x.copy(); y[I]+=(K@x/K.sum(1,keepdims=True)-x[I])*w[:,None]; x=y
    # Head: a plain egg with no face, a low-order surface through the outside of the head.
    hw=head[used]; H=hw>.9
    c=(x[H].max(0)+x[H].min(0))/2; d=x-c; r=np.linalg.norm(d,axis=1); u=d/r[:,None]
    B=np.stack([u[:,0]**i*u[:,1]**j*u[:,2]**k for i in(0,2) for j in range(4) for k in range(4) if i+j+k<=3],1)
    ok=H.copy()
    for _ in range(8):
        q=np.linalg.lstsq(B[ok],r[ok],rcond=None)[0]; ok=H&(r>B@q-.15)
    t=np.clip((hw-.35)/.5,0,1); t=t*t*(3-2*t)
    x=c+u*(r+(B@q-r)*t)[:,None]
    m=np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]); inside=(t[T].min(1)>.5)&((m*(x[T].mean(1)-c)).sum(1)<=0)
    if not way: drop=inside if drop is None else drop|inside
    # Arms lowered a little, as in the check-in photos.
    for k,side in ((0,'r'),(1,'l')):
        c=J[side+'-shoulder'].copy(); a=np.radians(17)*(1 if side=='r' else -1); w=S[k][used]
        def turn(q,w):
            b=a*w; d=q-c; o=q.copy()
            o[...,0]=c[0]+d[...,0]*np.cos(b)-d[...,1]*np.sin(b); o[...,1]=c[1]+d[...,0]*np.sin(b)+d[...,1]*np.cos(b); return o
        x=turn(x,w)
        for j in J:
            if j.startswith(side+'-') and ('elbow' in j or 'hand' in j): J[j]=turn(J[j],1.)
    lo=x[:,1].min(); h=x[:,1].max()-lo
    N=lambda p:((np.array(p)-[0,lo,0])/h)
    x=N(x)
    jj={k:N(J[k]).round(5).tolist() for k in J if any(s in k for s in('shoulder','elbow','hand','upper-leg','knee','ankle'))}
    if way:
        moves.append(x-plain); bones.append([(np.array(jj[k])-J0[k]).round(5).tolist() for k in J0])
        if way==WAYS:
            at,d=spread(plain,np.stack([s[used] for s in S],1),moves); big=np.abs(d).max((1,2))
            out['people'][sex]['ways']={'at':b64(at,'<u2'),'size':big.round(6).tolist(),'moves':b64((d/big[:,None,None]*32767).round(),'<i2'),'joints':{k:[b[i] for b in bones] for i,k in enumerate(J0)}}
        continue
    plain,J0,moves,bones=x,jj,[],[]
    out['people'][sex]={'xyz':base64.b64encode((x*30000).round().astype('<i2').tobytes()).decode(),'joints':jj}
out['tris']=base64.b64encode(T[~drop].astype('<u2').tobytes()).decode()
out['weights']=base64.b64encode((np.stack([s[used] for s in S],1)*255).round().astype('u1').tobytes()).decode()
json.dump(out,open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'site/body3d.json'),'w'),separators=(',',':'))
