import pickle,numpy as np,scipy.sparse as sp,random,sys,time,zlib
from hand import H
from data_fn import norm
D=pickle.load(open('d.pkl','rb')); L=['other','tea','dining','groceries','shopping','transit','travel','entertainment','health','beauty']
BITS=16; N=1<<BITS; rng=np.random.default_rng(0); random.seed(0)
def feats(names,W=None):
    """n-grams of 3 to 6 bytes of ' name ', FNV-1a, bucket = (h ^ h>>16) & mask"""
    enc=[b' '+n.encode()+b' ' for n in names]; b=np.frombuffer(b''.join(enc),np.uint8).astype(np.uint32)
    ln=np.array([len(e) for e in enc]); end=np.repeat(np.cumsum(ln),ln); row=np.repeat(np.arange(len(names)),ln); pos=np.arange(len(b))
    R=[];I=[]
    h=np.full(len(b),2166136261,np.uint32)
    for k in range(6):
        ok=pos+k<end; ch=np.zeros(len(b),np.uint32); ch[:len(b)-k]=b[k:]
        h=(h^ch)*np.uint32(16777619)
        if k>=2: R.append(row[ok]); I.append(((h^(h>>np.uint32(16)))&np.uint32(N-1))[ok])
    R=np.concatenate(R);I=np.concatenate(I)
    X=sp.csr_matrix((np.ones(len(R),np.float32),(R,I)),shape=(len(names),N)) # repeated n-grams add up
    c=np.bincount(R,minlength=len(names)); X=sp.diags((1/np.sqrt(np.maximum(c,1))).astype(np.float32))@X
    return X.tocsr().astype(np.float32)
if __name__=='__main__':
    t=time.time()
    hand={' '.join(norm(x).split()[:2]) for v in H.values() for x in v}
    tr=[r for r in D['train'] if ' '.join(r[0].split()[:2]) not in hand]; by={}
    for n,k in tr: by.setdefault(k,[]).append(n)
    cap={'other':230000}; S=[]
    for k,v in by.items():
        random.shuffle(v); S+=[(n,k) for n in v[:cap.get(k,110000)]]
        m=len(v)
        if m<45000: S+=[(n,k) for n in v]*(min(4,45000//m)-0)
    S+=D['ptrain']; random.shuffle(S)
    # Banks cut names off, some at 15 to 25 characters, and drop spaces in UPI IDs
    def aug(n):
        r=random.random()
        if r<.25: n=n[:random.randint(12,25)].strip()
        elif r<.35: n=n.replace(' ','')
        return n
    y=np.array([L.index(k) for _,k in S]); X=feats([aug(n) for n,_ in S]); print(X.shape,X.nnz,time.time()-t)
    K=len(L); W=np.zeros((N,K),np.float32); G=np.full((N,K),1e-6,np.float32); bi=np.zeros(K,np.float32)
    B=4096; n=len(y); E=5
    for e in range(E):
        p=rng.permutation(n); ls=0; lr=.5*(1-e/E)
        for i in range(0,n,B):
            j=p[i:i+B]; x=X[j]; u=np.unique(x.indices); xs=x[:,u] if 0 else sp.csr_matrix((x.data,np.searchsorted(u,x.indices),x.indptr),shape=(len(j),len(u)))
            z=xs@W[u]+bi; z-=z.max(1,keepdims=True); q=np.exp(z); q/=q.sum(1,keepdims=True); ls-=np.log(q[np.arange(len(j)),y[j]]+1e-9).sum()
            q[np.arange(len(j)),y[j]]-=1; g=(xs.T@q)/len(j)+2e-8*W[u]; G[u]+=g*g; W[u]-=lr*.2*g/np.sqrt(G[u]); bi-=.2*lr*q.mean(0)
        print(e,ls/n,time.time()-t,flush=True)
    np.savez(f'm{BITS}.npz',W=W,b=bi)
