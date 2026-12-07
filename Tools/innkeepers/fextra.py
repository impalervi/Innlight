import os
os.chdir(os.path.dirname(os.path.abspath(__file__)))  # paths below are relative to Tools/innkeepers/
import requests,re,html,os,time,sys
H={'User-Agent':'Innlight-DataPipeline/1.0 (addon dev)'}
for z in sys.argv[1:]:
    fn='cache/fextra_%s.html'%z.replace("'",'').replace('%27','')
    if not os.path.exists(fn):
        r=requests.get('https://wowforever.wiki.fextralife.com/'+z,headers=H,timeout=30); time.sleep(1.1)
        print(z,r.status_code)
        if r.status_code!=200: continue
        open(fn,'w',encoding='utf-8').write(r.text)
    t=open(fn,encoding='utf-8').read()
    t=re.sub(r'<script.*?</script>|<style.*?</style>','',t,flags=re.S)
    txt=html.unescape(re.sub(r'<[^>]+>',' ',t)); txt=re.sub(r'\s+',' ',txt)
    print('=====',z)
    for m in re.finditer(r'Innkeeper',txt): print('  ..',txt[max(0,m.start()-120):m.start()+120])
    m=re.search(r'Areas Every named area.*?Zones',txt)
    if m: print('  AREAS:',m.group(0)[:1500])
