# Keys, mouse and focus between the panes, with probe.py in the terminal. N is the display: 11 X11, 12 Wayland.
from x import *
TX,TY=(200,400); VX,VY=(1000,450); F={'11':'README.md','12':'index.js'}[N]
click(TX,TY); time.sleep(1); click(TX,TY); time.sleep(.5); keys()
setclip('line1\\nline2')
if WL: click(TX,TY); time.sleep(.5)  # wl-copy can keep the focus
print('paste       ',got(lambda:key('ctrl+shift+v')))
print('click       ',got(lambda:click(TX,TY))); print('drag        ',got(lambda:drag(TX,TY,TX+60,TY+40))); print('wheel       ',got(lambda:click(TX,TY,4)))
print('shift+drag  ',got(lambda:drag(TX,TY,TX+60,TY+40,'shift'),.5))
# focus: VS Code must get keys after a click, and the terminal none
click(VX,VY); time.sleep(.6)
def quiet(f): return got(f,.8)
print('to VS Code, seen by terminal:',quiet(lambda:key('ctrl+p'))); time.sleep(2); typ(F); time.sleep(1.5); key('Return'); time.sleep(2)
key('ctrl+End'); print('typing in VS Code, seen by terminal:',quiet(lambda:typ(f'vsc{N}x'))); time.sleep(.5); key('ctrl+s'); time.sleep(1.5); print('saved to file',f'vsc{N}x' in open('/home/u/project/'+F).read())
print('ctrl+shift+v in VS Code, seen by terminal:',quiet(lambda:key('ctrl+shift+v'))); time.sleep(.8); snap('b1_'+N)
key('ctrl+shift+p'); time.sleep(1); snap('b2_'+N); key('Escape'); time.sleep(.4)
click(TX,TY); time.sleep(.4); print('back to terminal',got(lambda:key('z')))
