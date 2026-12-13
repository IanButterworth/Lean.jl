import sys,subprocess,bisect,collections
for arg in sys.argv[1:]:
 d=collections.Counter(); sy=[]; hits=collections.Counter()
 for l in open(arg):
  if l.startswith('Module '):
   so=l.split()[1]
   for x in subprocess.check_output(['nm','-n',so]).decode().splitlines():
    v=x.split()
    if len(v)==3 and v[1] in 'tT': sy.append((int(v[0],16),v[2]))
  if l.startswith('bc '):
   _,p,n=l.split();p=int(p);n=int(n)
   b,s=sy[bisect.bisect(sy,(p,'~'))-1]
   s=s.split('_0')[0].replace('julia_','')
   d[s]+=n
  if l.startswith('Total'): print(arg,l.strip())
 for k,n in d.most_common(32):print('%7.2f %6.2f%% %s'%(n/1e6,100*n/sum(d.values()),k[:60]))
