"""The model: a linear classifier over hashed pieces of 3 to 6 letters, whole words
and pairs of words. lib/struct/bankMessages/shopModel.dart does the same sums."""
import re
import numpy as np
from numba import njit
BITS=18
def norm(s): return re.sub('[^a-z]+',' ',re.sub("['’`]",'',s.lower().split('@')[0])).strip()
L=['other','tea','dining','groceries','shopping','transit','travel','entertainment','health','beauty','bills']; K=len(L)
@njit(cache=True)
def _feats(b,off,mask):
    out=np.empty(len(b)*6+8,np.int64); o=np.empty(len(off),np.int64); n=0; o[0]=0
    for r in range(len(off)-1):
        s,e=off[r],off[r+1]
        for a in range(s,e):
            h=2166136261
            for i in range(6):
                if a+i>=e: break
                h=((h^b[a+i])*16777619)&0xFFFFFFFF
                if i>=2: out[n]=(h^(h>>16))&mask; n+=1
        # whole words, and pairs of neighbouring words
        ph=0
        h=2166136262
        for a in range(s+1,e):
            if b[a]==32:
                out[n]=(h^(h>>16))&mask; n+=1
                if ph: 
                    g=((ph^h)*16777619)&0xFFFFFFFF; out[n]=(g^(g>>16))&mask; n+=1
                ph=(h*31)&0xFFFFFFFF; h=2166136262
            else: h=((h^b[a])*16777619)&0xFFFFFFFF
        o[r+1]=n
    return out[:n].copy(),o
def feats(names,bits):
    enc=[b' '+n.encode()+b' ' for n in names]; off=np.cumsum([0]+[len(e) for e in enc])
    return _feats(np.frombuffer(b''.join(enc),np.uint8).astype(np.int64),off,(1<<bits)-1)
@njit(cache=True,fastmath=True)
def _train(I,O,y,w,W,b,E,lr0,l2,seed):
    np.random.seed(seed); n=len(y); K=W.shape[1]; G=np.full_like(W,1e-2); z=np.zeros(K,np.float32); g=np.zeros(K,np.float32)
    for e in range(E):
        p=np.random.permutation(n); lr=lr0*(1-e/E)
        for j in p:
            s,t=O[j],O[j+1]; c=1/np.sqrt(max(t-s,1)); z[:]=b
            for q in range(s,t):
                for k in range(K): z[k]+=c*W[I[q],k]
            z-=z.max(); z=np.exp(z); z/=z.sum()
            for k in range(K): g[k]=z[k]*w[j]
            g[y[j]]-=w[j]
            for k in range(K): b[k]-=.002*lr*g[k]
            for q in range(s,t):
                f=I[q]
                for k in range(K):
                    d=g[k]*c+l2*W[f,k]; G[f,k]+=d*d; W[f,k]-=lr*d/np.sqrt(G[f,k])
def train(S,bits,E=4,lr=.1,l2=1e-6,seed=0):
    I,O=feats([a for a,_,_ in S],bits); y=np.array([L.index(k) for _,k,_ in S]); w=np.array([c for *_,c in S],np.float32)
    W=np.zeros((1<<bits,K),np.float32); b=np.zeros(K,np.float32); _train(I,O,y,w,W,b,E,lr,l2,seed); return W,b
@njit(cache=True)
def _z(I,O,W,b):
    Z=np.zeros((len(O)-1,W.shape[1]))
    for r in range(len(O)-1):
        for q in range(O[r],O[r+1]): Z[r]+=W[I[q]]
        Z[r]=Z[r]/np.sqrt(max(O[r+1]-O[r],1))+b
    return Z
def pred(names,W,b,bits):
    I,O=feats(names,bits); z=_z(I,O,W,b); q=np.exp(z-z.max(1,keepdims=True)); return q/q.sum(1,keepdims=True)
def aug(n,R):
    """Banks cut names off, some at 12 to 25 characters, and drop spaces in UPI IDs"""
    r=R.random()
    if r<.25: n=n[:R.randint(12,25)].strip()
    elif r<.37: n=n.replace(' ','')
    return n
