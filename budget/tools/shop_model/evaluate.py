"""Compares the model with the built-in list, on names neither was made from."""
import re,sys,pickle,random,numpy as np
from data_fn import norm
from hand import H
src=open('../../lib/struct/bankMessages/knownShops.dart').read()
KS=re.findall(r'"([^"]+)": KnownShop\(\s*ShopType\.(\w+)',src)
def cur(n):
    n=' '+n+' '
    for k,t in KS:
        if ((' '+k+' ') in n if len(k)<=4 else k in n): return t
    return None
import train as T
L=T.L; D=T.D; m=np.load(f'm16.npz'); s=np.abs(m['W']).max()/127; W=np.round(m['W']/s).astype(np.int8).astype(np.float32)*s
def pred(ns):
    z=T.feats(ns)@W+m['b']; z=np.asarray(z); q=np.exp(z-z.max(1,keepdims=True)); return q/q.sum(1,keepdims=True)
random.seed(5)
def bal(rows,n=700):
    by={}
    for a,k in rows: by.setdefault(k,[]).append(a)
    return [(a,k) for k,v in by.items() for a in random.sample(v,min(n,len(v)))]
def rep(rows,name,thr):
    ns=[a for a,_ in rows]; y=[k for _,k in rows]; q=pred(ns); b=q.argmax(1); mo=[L[i] if L[i]!='other' and q[j,i]>=thr else None for j,i in enumerate(b)]
    c=[cur(n) for n in ns]; hy=[a or b for a,b in zip(c,mo)]
    r=[]
    for nm,p in(('current',c),('model',mo),('list+model',hy)):
        sh=[(a,b) for a,b in zip(p,y) if b!='other']; ot=[a for a,b in zip(p,y) if b=='other']
        ri=sum(a==b for a,b in sh); g=sum(a is not None for a,_ in sh)
        r.append(f'{nm}: right {ri/len(sh):.0%} wrong {(g-ri)/len(sh):.0%} none {1-g/len(sh):.0%}'+(f' | false guess on other {sum(a is not None for a in ot)/len(ot):.0%}' if ot else ''))
    print(name,len(rows),'thr',thr); print('  '+'\n  '.join(r)); return mo,c
rep(bal(D['test'],3000),'TEST held-out names',.6)
hr=[(norm(x),k) for k,v in H.items() for x in v]
mo,c=rep(hr,'HAND',.6)
q=pred([a for a,_ in hr])
print([(a,k,'->',m,'list',x) for (a,k),m,x in zip(hr,mo,c) if m!=(None if k=='other' else k)])
p=pred([a for a,_ in D['ptest']]); print('people',np.mean([L[r.argmax()]!='other' and r.max()>=.6 for r in p]))
t=bal(D['test'],3000); q=pred([a for a,_ in t])
for i,k in enumerate(L):
    j=[n for n,(a,b) in enumerate(t) if b==k]; g=[n for n in range(len(t)) if q[n].argmax()==i and q[n].max()>=.6]
    print(k,'found %.2f precision %.2f'%(np.mean([q[n].argmax()==i and q[n].max()>=.6 for n in j]),np.mean([t[n][1]==k for n in g])))
