import pickle,random,collections,numpy as np
from model import *; import shop_words
from hand import H
D=pickle.load(open('d.pkl','rb')); bad=pickle.load(open('bad.pkl','rb')); R=random.Random(0)
hand={' '.join(norm(x).split()[:2]) for v in H.values() for x in v}
by=collections.defaultdict(list)
for n,k in D['train']:
    if ' '.join(n.split()[:2]) not in hand and n not in bad: by[k].append(n)
S=[]
for k,v in by.items():
    R.shuffle(v); v=v[:250000 if k=='other' else 90000]
    # The third value is how much an example counts
    w=1.5 if k=='other' else max(1,min(6,20000/len(v)))
    S+=[(aug(n,R),k,w) for n in v]
S+=[(aug(n,R),k,4.) for n,k in D['ptrain']]
S+=[(aug(n,R),k,1.) for n,k in shop_words.make(12000)]
print(len(S)); W,b=train(S,BITS,4); np.savez('m.npz',W=W,b=b)
