"""Scores the exported model alone and together with the built-in list.
names_dev.csv was used to choose settings. Keep names_test.csv for the final score."""
import csv,pickle,random,re,sys,numpy as np
from model import *
A='../../'; THR=.5
raw=open(A+'assets/shop-model/shop-model.bin','rb').read(); h=np.frombuffer(raw[:4+4*K],'<f4'); W=np.frombuffer(raw[4+4*K:],np.int8).reshape(-1,K)*h[0]
def table(f,start,end):
    s=open(A+'lib/struct/bankMessages/'+f).read(); s=s[s.index(start):]; return s[:s.index(end)]
order=lambda x:(-len(x[0].strip()),x[0])
def split(s): # ShopType.x: {"name": "a|b"} or ShopType.x: "a|b"
    out=[]
    for t,body in re.findall(r'ShopType\.(\w+):(.*?)(?=\n  ShopType|\Z)',s,re.S):
        if '{' in body: vals=re.findall(r'"(?:[^"\\]|\\.)*":\s*((?:"[^"]*"\s*)+)',body)
        else: vals=[body]
        out+=[(k,t) for v in vals for k in ''.join(re.findall('"([^"]*)"',v)).split('|')]
    return sorted(out,key=order)
KS=[('bistro','dining')]+split(table('knownBrands.dart','knownBrands = {','\n};'))+split(table('knownShops.dart','_words = {','\n};'))+[(k,t) for t,k in re.findall(r'\(ShopType\.(\w+), "([^"]+)"\)',table('knownShops.dart','_lastWords = [','\n];'))]
def listed(n):
    n=f' {norm(n)} '
    return next((t for k,t in KS if (f' {k} ' in n if len(k)<=4 else k in n)),None)
def guess(ns): return [None if len(norm(n))<4 or L[r.argmax()]=='other' or r.max()<THR else L[r.argmax()] for n,r in zip(ns,pred([norm(n) for n in ns],W,h[1:],BITS))]
ok=lambda a,b:a==b or {a,b}=={'tea','dining'}
def rep(name,rows):
    g=guess([n for n,_ in rows]); l=[listed(n) for n,_ in rows]; print(name,len(rows))
    for nm,p in (('list',l),('model',g),('list+model',[a or b for a,b in zip(l,g)])):
        s=[(a,y) for a,(_,y) in zip(p,rows) if y!='other']; o=[a for a,(_,y) in zip(p,rows) if y=='other']; r=sum(ok(a,y) for a,y in s); n=sum(a is None for a,_ in s)
        print(f'  {nm}: '+(f'right {r/len(s):.1%} wrong {(len(s)-r-n)/len(s):.1%} none {n/len(s):.1%} ' if s else '')+(f'| other guessed {sum(a is not None for a in o)/len(o):.1%}' if o else ''))
if __name__=='__main__':
    print(len(KS),'texts')
    for f in ('names_dev.csv','names_test.csv'):
        r=list(csv.DictReader(open(f)))
        for k in ('brand','local'): rep(f'{f} {k}',[(x['payee'],x['type']) for x in r if x['kind']==k])
        rep(f,[(x['payee'],x['type']) for x in r])
    if len(sys.argv)>1:
        D=pickle.load(open('d.pkl','rb')); random.seed(9); by={}
        for n,k in D['test']: by.setdefault(k,[]).append(n)
        rep('held-out map names',[(n,k) for k,v in by.items() for n in random.sample(v,min(600,len(v)))]); rep('held-out people',D['ptest'])
