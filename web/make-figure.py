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
def body(sex):
    """Average weight, with a little more muscle than average below the neck: knees, calves and shoulders get their form from it."""
    a,b=(target(f'universal-{sex}-young-{m}muscle-averageweight') for m in('average','max'))
    return a+(b-a)*(MUSCLE[sex]*(1-head))[:,None]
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
LENGTHS={'male':dict(upperarm=.158,lowerarm=.154,hand=.110,foot=.154,shoulders=.004),'female':dict(upperarm=.157,lowerarm=.149,hand=.110,foot=.150,shoulders=.006)}
def sized(v,J,sex):
    """The body before posing, with arms, hands and feet of those lengths."""
    h=np.ptp(v[used,1]); L=LENGTHS[sex]; v=v.copy(); J=dict(J); move=np.zeros_like(v)
    for s in 'LR':
        o=1 if s=='L' else -1; j=lambda n:J[s.lower()+'-'+n]; far=lambda a,b:np.linalg.norm(a-b)
        def along(a,b,want): u=unit(b-a); return np.eye(3)+(want*h/far(a,b)-1)*np.outer(u,u)
        sh,el,wr,an=j('shoulder'),j('elbow'),j('hand'),j('ankle')
        out=np.array([o*L['shoulders']*h,0,0]); up=along(sh,el,L['upperarm']); low=along(el,wr,L['lowerarm'])
        el2=sh+out+up@(el-sh); wr2=el2+low@(wr-el)
        line=[wr]+[j(f'finger-3-{k}') for k in(1,2,3,4)]; hand=np.eye(3)*L['hand']*h/(sum(far(a,b) for a,b in zip(line,line[1:]))+TIP*h)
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
def turns(v,J,s):
    """Each moving bone of one side: {name: (turn, where its start was, where it goes)}."""
    o=1 if s=='L' else -1; j=lambda n:J[s.lower()+'-'+n]; out=(lambda x,y,z:np.array([o*x,y,z],float)); B={}
    def put(name,G,a,parent=None):
        P=B.get(parent); B[name]=(G,a,a if P is None else P[0]@(a-P[1])+P[2]); return G
    tip=lambda n:v[RIG[n+'.'+s]['tail']['vertex_indices']].mean(0)
    # Arms. The collarbone drops a little with the arm.
    G=put('clavicle',spin([0,0,1],-o*3),j('clavicle')); put('shoulder01',G,j('scapula'),'clavicle')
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
    for f,(fan,*bend) in {2:(1,13,28,39),3:(0,17,34,45),4:(-1,21,39,50),5:(-2,25,43,53)}.items():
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
def plain(x,J):
    """Soft and neutral between the legs, for both."""
    at=(J['l-upper-leg']+J['r-upper-leg'])/2; d=(x-at-[0,-.48,1.2])/[.55,.75,.8]; w=np.clip(1.25-(d**2).sum(1),0,1)
    return smooth(x,14,w)
fingers=weight(lambda b:b.startswith(('finger','metacarpal')))[used]
def posed(v,x,J):
    """The skin (x, at the points in `used`) and the joints in the new pose: dual quaternions, so nothing collapses where it twists."""
    B={**turns(v,J,'L'),**turns(v,J,'R')}; q=np.zeros((len(V),4)); d=np.zeros((len(V),4)); left=tot.copy()
    for b,(G,a,to) in B.items():
        r=quat(G); t=to-G@a; e=times(np.array([0,*t]),r)/2
        for i,w in W[b]: q[i]+=w*r; d[i]+=w*e; left[i]-=w
    q[:,0]+=np.maximum(left,0); q,d=q[used],d[used]
    l=np.linalg.norm(q,axis=1,keepdims=True); q/=l; d/=l; c=q*[1,-1,-1,-1]
    y=times(times(q,np.concatenate([np.zeros((n,1)),x],1)),c)[:,1:]+2*times(d,c)[:,1:]
    # Bent knuckles, a little rounder: there and back, so that fingers don't get thinner.
    for k in range(6): y=smooth(y,1,fingers*(.9 if k%2==0 else -.94))
    J=dict(J)
    for s in 'LR':
        for k,b in {'shoulder':'upperarm01','elbow':'lowerarm01','hand':'wrist','upper-leg':'upperleg01','knee':'lowerleg01','ankle':'foot'}.items(): J[s.lower()+'-'+k]=B[b+'.'+s][2]
    return y,J

# --- Finer skin: the trunk, arms and legs are coarse in MakeHuman (hands and feet aren't), so each of their faces becomes four. ---
def finer(tris,count):
    """Catmull-Clark for those faces, given the final triangles and the number of points: the new triangles, and how to
    get the new points from the old. Points that were there keep their numbers; new ones come after them."""
    close=weight(lambda b:b.startswith(('finger','head','jaw','neck','eye','levator','oculi','orbic','oris','risor','special','tempor','tongue')))[used]
    Q=np.array([[new[i] for i in f] for f in F]); Q=Q[close[Q].max(1)<.5]; key=lambda a:[tuple(r) for r in np.sort(a,1).tolist()]
    mine=set(key(Q[:,[0,1,2]]))|set(key(Q[:,[0,2,3]])); keep=[t for t,k in zip(tris.tolist(),key(tris)) if k not in mine]
    edge={}; faces=[]; near={}
    for i,q in enumerate(Q.tolist()):
        for k in range(4): edge.setdefault((min(q[k],q[k-1]),max(q[k],q[k-1])),[]).append(i)
    number={e:count+i for i,e in enumerate(edge)}; middle=count+len(edge)
    for i,q in enumerate(Q.tolist()):
        m=[number[min(q[k],q[(k+1)%4]),max(q[k],q[(k+1)%4])] for k in range(4)]
        for k in range(4): faces.append([q[k],m[k],middle+i,m[k-1]])
    for e,f in edge.items():
        for p in e: near.setdefault(p,[]).append(e)
    still={p for e,f in edge.items() if len(f)==1 for p in e}  # where it meets what isn't refined
    def points(x):
        """Any values at the points (places, weights), made finer."""
        mid=x[Q].mean(1); e=np.array(list(edge)); half=x[e].mean(1); a=half.copy()
        two=np.array([len(f)==2 for f in edge.values()]); a[two]=(half[two]+mid[np.array([f for f in edge.values() if len(f)==2])].mean(1))/2
        y=x.copy(); place=dict(zip(edge,range(len(edge))))
        for p,es in near.items():
            if p in still: continue
            k=len(es); fs=sorted({f for q in es for f in edge[q]})
            y[p]=(mid[fs].mean(0)+2*half[[place[q] for q in es]].mean(0)+(k-3)*x[p])/k
        return np.concatenate([y,a,mid])
    for a,b,c in keep:  # a neighbour that isn't refined is split where a shared edge got a new point
        r=[]
        for p,q in((a,b),(b,c),(c,a)): r.append(p); r+=[number[k] for k in[(min(p,q),max(p,q))] if k in number]
        o=next((i for i in range(len(r)) if r[i]>=count),0); r=r[o:]+r[:o]
        faces+=[[r[0],r[i],r[i+1]] for i in range(1,len(r)-1)]
    return np.array([[f[0],f[i],f[i+1]] for f in faces for i in range(1,len(f)-1)]),points

made={}; drop=None
out={'tris':None,'people':{}}
for sex in('male','female'):
    v=V+sum(target(f'{r}-{sex}-young') for r in('african','asian','caucasian'))/3+body(sex)
    J={k:v[sorted(i)].mean(0) for k,i in joints.items()}
    v,J=sized(v,J,sex)
    x=v[used]
    # Chest: no detail. Smoothed by distance, not by mesh, which is very dense there.
    area=np.linalg.norm(np.cross(x[T[:,1]]-x[T[:,0]],x[T[:,2]]-x[T[:,0]]),axis=1); aw=np.zeros(n)
    for k in range(3): np.add.at(aw,T[:,k],area)
    for side in (-1,1):
        ids=np.where((breast[used]>.3)&(x[:,0]*side>0))[0]; tip=x[ids[np.argmax(x[ids,2])]]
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
    drop=inside if drop is None else drop|inside
    x,J=posed(v,plain(x,J),J)
    made[sex]=(x,J)
tris,points=finer(T[~drop],n)
for sex,(x,J) in made.items():
    x=points(x); lo=x[:,1].min(); h=x[:,1].max()-lo
    N=lambda p:((np.array(p)-[0,lo,0])/h)
    x=N(x)
    jj={k:N(J[k]).round(5).tolist() for k in J if any(s in k for s in('shoulder','elbow','hand','upper-leg','knee','ankle'))}
    out['people'][sex]={'xyz':base64.b64encode((x*30000).round().astype('<i2').tobytes()).decode(),'joints':jj}
out['tris']=base64.b64encode(tris.astype('<u2').tobytes()).decode()
out['weights']=base64.b64encode((points(np.stack([s[used] for s in S],1))*255).round().astype('u1').tobytes()).decode()
json.dump(out,open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'site/body3d.json'),'w'),separators=(',',':'))
