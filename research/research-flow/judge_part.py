# hands a judge the sources in order, a part at a time, and logs what was handed over; the offers come only after the last part
import sys,json,time,re
from pathlib import Path
folder,judge=Path(sys.argv[1]),sys.argv[2]; log=folder/f'served-{judge}.json'
files=sorted(folder.glob('[0-9]*.txt'),key=lambda p:int(p.stem)); parts=[]
for p in files:
    t=p.read_text(); a=0
    while a<len(t):
        b=min(len(t),a+24000)
        if b<len(t): b=t.rfind(' ',a,b)
        parts.append((p.name,a,b,t[a:b])); a=b
done=json.loads(log.read_text()) if log.exists() else []
i=len(done)
if i<len(parts):
    n,a,b,t=parts[i]; done.append([n,a,b,time.time()]); log.write_text(json.dumps(done))
    print(f'[part {i+1} of {len(parts)}: {n}, characters {a} to {b}]\n{t}\n[end of part {i+1}]')
else: print(f'[all {len(parts)} parts served. Now judge these offers.]\n'+(folder/'offers.json').read_text())
