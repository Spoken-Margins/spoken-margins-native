import sys,re,base64,collections
log,out,prefix=sys.argv[1:4]
parts=collections.defaultdict(dict); tot={}
for line in open(log,errors="ignore"):
    m=re.search(r"SMSHOT (\S+) (\d+)/(\d+) (\S+)",line)
    if m:
        n,i,t,d=m.groups(); parts[n][int(i)]=d; tot[n]=int(t)
for n,p in parts.items():
    if len(p)==tot[n]:
        open(f"{out}/{prefix}{n}.png","wb").write(base64.b64decode("".join(p[i] for i in sorted(p))))
        print("ok",n)
    else: print("incomplete",n,len(p),tot[n])
