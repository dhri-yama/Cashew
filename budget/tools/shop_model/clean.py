"""Finds places with a wrong type in the map data: a model trained on one half of
the names is sure of another type for a name in the other half. Writes bad.pkl."""
import pickle,random,collections,zlib,numpy as np
from concurrent.futures import ProcessPoolExecutor
from model import *; import shop_words
def half(n): return zlib.crc32((' '.join(n.split()[:2])+'x').encode())%2
def run(f):
    D=pickle.load(open('d.pkl','rb'))['train']; tr=[r for r in D if half(r[0])==f]; te=[r for r in D if half(r[0])!=f]
    R=random.Random(f); R.shuffle(tr); c=collections.Counter(k for _,k in tr); kept=collections.Counter(); S=[]
    for n,k in tr:
        if kept[k]<(120000 if k=='other' else 50000): kept[k]+=1; S.append((aug(n,R),k,max(1,min(6,10000/c[k]))))
    S+=[(aug(n,R),k,1.) for n,k in shop_words.make(3000,seed=50+f)]
    W,b=train(S,17,2); bad=[]
    for i in range(0,len(te),200000):
        t=te[i:i+200000]; q=pred([n for n,_ in t],W,b,17); y=np.array([L.index(k) for _,k in t]); a=q.argmax(1); m=q.max(1); own=q[np.arange(len(t)),y]
        x=(a!=y)&(((y==0)&(m>.7))|((y>0)&(m>.9)&(own<.03))); bad+=[t[j][0] for j in np.flatnonzero(x)]
    return bad
if __name__=='__main__':
    with ProcessPoolExecutor(2) as ex: bad={n for r in ex.map(run,(0,1)) for n in r}
    print(len(bad),'dropped'); pickle.dump(bad,open('bad.pkl','wb'))
