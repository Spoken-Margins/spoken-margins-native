import re,os,sys,collections
root=sys.argv[1]
files=[]
for d,_,fs in os.walk(os.path.join(root,'App')):
    for f in fs:
        if f.endswith('.swift'):
            p=os.path.join(d,f); t=open(p,encoding='utf-8',errors='ignore').read()
            if 'import SwiftUI' in t: files.append((p,t))
pats={'UIKit-only':r'\bUI(View|ViewController|Screen|Application|Image|Color|Font|Pasteboard|Device|Impact|Notification|Selection|Activity|Document|Hosting|Accessibility|Responder|Window|TraitCollection|Graph|Menu|Scene|ContentSizeCategory|Edge|Rect)\w*',
 'Representable':r'UI(View|ViewController)Representable',
 'iOS-only SwiftUI modifiers':r'navigationBarTitleDisplayMode|\.navigationBarItems|topBarLeading|topBarTrailing|\.textInputAutocapitalization|\.keyboardType|\.statusBarHidden|fullScreenCover|\.listRowSeparatorTint|EditButton|\.insetGrouped|PageTabViewStyle|\.page\b|UIKeyboard|\.sensoryFeedback',
 'Gate1AppModel':r'Gate1AppModel',
 'other iOS frameworks':r'import (ActivityKit|WidgetKit|MediaPlayer|PhotosUI|MessageUI|LinkPresentation|CarPlay|WatchConnectivity|PDFKit|WebKit|AVKit)',
}
counts=collections.Counter(); clean=[]; per={}
for p,t in files:
    hits={k for k,r in pats.items() if re.search(r,t)}
    for h in hits: counts[h]+=1
    per[p]=hits
    if not hits: clean.append(p)
easy=[p for p,h in per.items() if h<= {'iOS-only SwiftUI modifiers'}]
print('SwiftUI files:',len(files))
for k,v in counts.most_common(): print(f'{k}: {v}')
print('no blocker tokens at all:',len(clean))
print('only iOS-only modifiers (fixable with #if os(iOS)):',len(easy)-len(clean))
print('Gate1AppModel only (no UIKit):',sum(1 for h in per.values() if h=={'Gate1AppModel'}))
print('\nCLEAN FILES:'); [print(os.path.relpath(p,root), sum(1 for _ in open(p))) for p in sorted(clean)]
