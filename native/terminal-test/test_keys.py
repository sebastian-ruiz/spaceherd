# What a program receives directly from the terminal: run with probe.py plain mouse, or kitty.
from g import *
print('ready',wait(lambda:'READY' in text()),call(op='size'))
def got(f):
    b=text().count('got '); f(); wait(lambda:text().count('got ')>b,2); time.sleep(.1); return [l[4:] for l in text().splitlines() if l.startswith('got ')][b:]
for n,f in {'a':lambda:key('a'),'shift+a':lambda:key('A','shift'),'enter':lambda:key('enter'),'shift+enter':lambda:key('enter','shift'),'ctrl+c':lambda:key('c','ctrl'),'ctrl+b':lambda:key('b','ctrl'),'esc':lambda:key('esc'),'tab':lambda:key('tab'),'shift+tab':lambda:key('tab','shift'),'up':lambda:key('up'),'alt+left':lambda:key('left','alt'),'backspace':lambda:key('bs'),'ctrl+enter':lambda:key('enter','ctrl')}.items(): print(f'{n:12}',got(f))
print('IME marked  ',call(op='mark',s='に'),'sent while composing:',got(lambda:time.sleep(.2))); call(op='snap',file=D+f'/build/ime{P}.png')
print('IME commit  ',got(lambda:call(op='commit',s='日本')))
call(op='clip',s='line1\nline2'); print('paste       ',got(lambda:key('v','cmd')))
print('click       ',got(lambda:print(call(op='mouse',**{'from':[5,3]})))); print('drag        ',got(lambda:call(op='mouse',**{'from':[5,3],'to':[9,4]})))
print('wheel       ',got(lambda:call(op='mouse',scroll=1.0,**{'from':[5,3]}))); print(call(op='log'))
