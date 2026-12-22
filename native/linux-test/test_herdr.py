# The same through herdr, then images, clipboard, VS Code and the divider. N is the display: 21 X11, 22 Wayland.
from x import *
if N=='22': click(400,420); time.sleep(1)  # give the nested compositor's window focus first
W=N=='22'; X0,Y0=(12,30) if W else (6,8)
def term(s): typ(s); key('Return')
click(400,420); time.sleep(.5); snap('h0_'+N)
term('python3 /w/probe.py kitty mouse'); print('probe in herdr pane',wait(lambda:'READY' in lines()))
for n,k in {'enter':'Return','shift+enter':'shift+Return','ctrl+enter':'ctrl+Return','ctrl+c':'ctrl+c','alt+left':'alt+Left','esc':'Escape'}.items(): print(f'{n:12}',got(lambda:key(k)))
setclip('line1\\nline2')
if W: click(420,420); time.sleep(.5)  # wl-copy can keep the focus
print('paste       ',got(lambda:key('ctrl+shift+v'))); print('click       ',got(lambda:click(420,420))); print('wheel       ',got(lambda:click(420,420,4)))
key('q'); time.sleep(.5); term('clear; python3 /w/img.py'); time.sleep(2); snap('h1_'+N)
term('clear; echo copy-me-please'); time.sleep(.8); snap('h2_'+N)
# VS Code: clipboard from another program, palette, preview
setclip(f'ext{N}'); click(1000,450); time.sleep(1); key('ctrl+p'); time.sleep(2); typ('README.md' if not W else 'index.js'); time.sleep(1.5); key('Return'); time.sleep(2); key('ctrl+End','Return','ctrl+v'); time.sleep(1); key('ctrl+s'); time.sleep(1.5)
print('VS Code paste saved',f'ext{N}' in open('/home/u/project/'+('README.md' if not W else 'index.js')).read())
typ('fromcode'); key('ctrl+shift+Left','ctrl+c'); time.sleep(.6); print('VS Code copy ->',repr(getclip()))
key('ctrl+shift+p'); time.sleep(1.2); snap('h3_'+N); key('Escape')
time.sleep(.4)
if W: key('ctrl+p'); time.sleep(1); typ('README.md'); time.sleep(1); key('Return'); time.sleep(1.5)
key('ctrl+shift+v'); time.sleep(6); snap('h4_'+N); print('page crashes',sh(f"grep -c 'page ended' /tmp/app{N}.log"))
drag(X0+597,500,800,500); time.sleep(1); snap('h5_'+N)
click(300,420); time.sleep(.4); term('stty size > /tmp/size'+N); time.sleep(.7); print('pane size after moving divider',sh('cat /tmp/size'+N))
t=time.time(); term(f'seq 1 200000; date +%s.%N > /tmp/seq{N}'); wait(lambda:os.path.exists(f'/tmp/seq{N}') and os.path.getsize(f'/tmp/seq{N}'),30); print('200k lines',round(float(open(f'/tmp/seq{N}').read())-t,2))

time.sleep(4); pid=sh(f"for p in $(pgrep -x ghostty); do tr '\\0' '\\n' </proc/$p/environ | grep -q '^DISPLAY=:{N}$' && echo $p; done").split()[-1]
cpu=lambda:sum(map(int,open(f'/proc/{pid}/stat').read().rsplit(')',1)[1].split()[11:13]))
c=cpu(); time.sleep(8); print('app idle CPU s over 8 s',(cpu()-c)/100,'app memory MB',int(sh(f"awk '/^Pss:/{{print $2}}' /proc/{pid}/smaps_rollup") or 0)//1024)
