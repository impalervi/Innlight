import os
os.chdir(os.path.dirname(os.path.abspath(__file__)))  # paths below are relative to Tools/innkeepers/
import requests,re,os,time,json
H={'User-Agent':'Innlight-DataPipeline/1.0 (addon dev)'}
os.makedirs('cache',exist_ok=True)
def get(url,fn):
    p='cache/'+fn
    if os.path.exists(p): return open(p,encoding='utf-8').read()
    r=requests.get(url,headers=H,timeout=30); time.sleep(1.1)
    if r.status_code!=200: print('ERR',r.status_code,url); return None
    open(p,'w',encoding='utf-8').write(r.text); return r.text
# Out of Games innkeeper list (all Forever innkeepers), then per NPC: Wowhead tooltip JSON + OOG NPC page.
t=get('https://outof.games/realms/forever/npcs/innkeepers/','oog_innkeepers.html')
paths=sorted(set(re.findall(r'/realms/forever/npc/[^"]+',t)))
for pth in paths:
    nid=pth.split('/')[4].split('-')[0]
    get('https://nether.wowhead.com/forever/tooltip/npc/'+nid,'tt_%s.json'%nid)
    get('https://outof.games'+pth,'oog_npc_%s.html'%nid)
print('done',len(paths))
