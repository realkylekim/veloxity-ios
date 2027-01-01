import sys
from collections import Counter
a=dict((tuple(l.split()[:2]),l.split()[2]) for l in open(sys.argv[1]) if len(l.split()) > 2); b=dict((tuple(l.split()[:2]),l.split()[2]) for l in open(sys.argv[2]) if len(l.split()) > 2)
bad=Counter(); ex={}
for k,v in a.items():
    if b.get(k)!=v: bad[k[0]]+=1; ex.setdefault(k[0],(k[1],v,b.get(k)))
for n in bad: print(n,bad[n],*ex[n])
print(len(a),len(b),'wrong',sum(bad.values()))
