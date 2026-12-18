import re,os,sys,subprocess,collections
root=sys.argv[1]; dest=os.path.join(root,'Packages/RenderSpike/Sources/RenderSpike/AppViews')
srcdirs=['App/SpokenMarginsApp/Sources','App/Gate2Shared/Sources','App/SharedSources']
types=collections.defaultdict(set); members=collections.defaultdict(set)
for sd in srcdirs:
  for d,_,fs in os.walk(os.path.join(root,sd)):
    for f in fs:
      if not f.endswith('.swift'): continue
      p=os.path.join(d,f); t=open(p,errors='ignore').read()
      for m in re.finditer(r'^(?:@\w+\s+)*(?:public |private |fileprivate |internal |final |nonisolated )*(?:struct|enum|class|protocol|actor|typealias|func|let|var)\s+(\w+)',t,re.M):
        types[m.group(1)].add(p)
      for m in re.finditer(r'^\s+(?:@\w+\s+)*(?:static |public |internal |nonisolated |@MainActor )*(?:func|var|let)\s+(\w+)',t,re.M):
        members[m.group(1)].add(p)
mode=sys.argv[2]
if mode=='add':
  log=open(sys.argv[3]).read()
  missing=set(re.findall(r"cannot find (?:type )?'(\w+)' in scope",log))
  mem=set(re.findall(r"has no member '(\w+)'",log))
  have={os.path.realpath(os.path.join(dest,f)) for f in os.listdir(dest)}
  add=set(); unresolved=[]
  for n in missing:
    c=types.get(n,set())
    if len(c)==1: add|=c
    else: unresolved.append((n,len(c)))
  for n in mem:
    c=[p for p in members.get(n,set()) if 'Gate1AppModel' not in os.path.basename(p)]
    if len(c)==1: add|=set(c)
    else: unresolved.append(('.'+n,len(c)))
  add={os.path.realpath(p) for p in add}; add-=have
  blocked=[p for p in add if re.match(r'Gate1(AppModel|RootView)',os.path.basename(p))]
  add-=set(blocked)
  print('BLOCKED',[os.path.basename(b) for b in blocked])
  for p in add:
    os.symlink(os.path.relpath(p,dest),os.path.join(dest,os.path.basename(p)))
  print('added',sorted(os.path.basename(p) for p in add)); print('unresolved',unresolved)
