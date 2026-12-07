import os
os.chdir(os.path.dirname(os.path.abspath(__file__)))  # paths below are relative to Tools/innkeepers/
import re,html,json,glob
out={}
for f in glob.glob('cache/oog_npc_*.html'):
    nid=int(re.findall(r'\d+',f)[0])
    raw=open(f,encoding='utf-8').read()
    t=re.sub(r'<script.*?</script>|<style.*?</style>|<svg.*?</svg>','',raw,flags=re.S)
    txt=html.unescape(re.sub(r'<[^>]+>','\n',t)); txt=re.sub(r'[ \t]+',' ',txt); txt=re.sub(r'\s*\n\s*','\n',txt)
    m=re.search(r'/way (.+?) (-?[\d.]+) (-?[\d.]+)\n',txt)
    side=re.search(r'\nSide\n(.+?)\n',txt)
    title=re.search(r'\nTitle\n(.+?)\n',txt)
    name=re.search(r'<title>(.+?) - ',raw)
    out[nid]=dict(name=html.unescape(name.group(1)) if name else None,zone=m.group(1) if m else None,x=float(m.group(2)) if m else None,y=float(m.group(3)) if m else None,side=side.group(1) if side else None,title=title.group(1) if title else None)
json.dump(out,open('oog_parsed.json','w'),indent=1)
for k in sorted(out): print(k,out[k])
