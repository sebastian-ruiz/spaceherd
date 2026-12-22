# The same through herdr, then images, resizing, copying, links and output speed.
from g import *
print('herdr up',wait(lambda:len(text().strip())>40,12),call(op='size')); time.sleep(1)
typ('python3 '); call(op='commit',s=D+'/probe.py kitty mouse'); key('enter'); print('probe in pane',wait(lambda:'READY' in text()))
row=lambda:[i for i,l in enumerate(text().splitlines()) if 'READY' in l][0]; col=lambda:text().splitlines()[row()].index('READY')
def got(f):
    b=text().count('got '); f(); wait(lambda:text().count('got ')>b,2); time.sleep(.15); return [l[l.index('got ')+4:].rstrip(' │') for l in text().splitlines() if 'got ' in l][b:]
for n,f in {'enter':lambda:key('enter'),'shift+enter':lambda:key('enter','shift'),'ctrl+c':lambda:key('c','ctrl'),'alt+left':lambda:key('left','alt'),'IME commit':lambda:call(op='commit',s='日本')}.items(): print(f'{n:12}',got(f))
call(op='clip',s='line1\nline2'); print('paste       ',got(lambda:key('v','cmd')))
print('click       ',got(lambda:call(op='mouse',**{'from':[col()+3,row()+2]}))); print('wheel       ',got(lambda:call(op='mouse',scroll=1.0,**{'from':[col()+3,row()+2]})))
key('q'); time.sleep(.4); typ('clear'); key('enter'); time.sleep(.3)
typ('python3 '); call(op='commit',s=D+'/img.py'); key('enter'); print('image',wait(lambda:'IMG-DONE' in text())); time.sleep(1); call(op='snap',file=D+'/build/image.png')
a=call(op='size'); 
for w,h in ((700,420),(1240,760),(1000,640)): call(op='resize',w=w,h=h); time.sleep(.25)
time.sleep(.6); print('resize',a,'->',call(op='size'),'text intact','IMG-DONE' in text()); call(op='resize',w=1240,h=760); time.sleep(.6); print('larger',call(op='size')); call(op='snap',file=D+'/build/larger.png')
typ('clear'); key('enter'); time.sleep(.3); call(op='commit',s='echo copy-me-please'); key('enter'); time.sleep(.6)
L=text().splitlines(); r=[i for i,l in enumerate(L) if 'copy-me-please' in l and 'echo' not in l][0]; c=L[r].index('copy-me')
call(op='clip',s=''); call(op='mouse',mods=['shift'],**{'from':[c,r],'to':[c+13,r]}); time.sleep(.2); key('c','cmd'); time.sleep(.3); print('shift+drag, cmd+c     ->',repr(call(op='clip')))
call(op='commit',s='echo https://example.com/abc'); key('enter'); time.sleep(.6)
L=text().splitlines(); r=[i for i,l in enumerate(L) if 'https://' in l and 'echo' not in l][0]; c=L[r].index('https://')
for m in (['cmd'],['cmd','shift']):   # herdr holds the mouse, so plain cmd+click goes to herdr
    call(op='log'); call(op='mouse',mods=m,hover=1,**{'from':[1,1]}); call(op='mouse',mods=m,**{'from':[c+2,r]}); time.sleep(.4); print('click link','+'.join(m),call(op='log'))
call(op='commit',s='time seq 1 200000 | tail -c +1 && echo SEQ-DONE'); t=time.time(); key('enter'); print('200k lines',wait(lambda:'SEQ-DONE' in text().replace('echo SEQ-DONE',''),30),'s')
