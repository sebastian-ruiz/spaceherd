import os,subprocess as sp,time
N=os.environ['N']; os.environ['DISPLAY']=':'+N; LOG=f'/tmp/probe{N}.log'
def sh(c): return sp.run(c,shell=True,capture_output=True,text=True).stdout.strip()
def key(*k): sp.run(['xdotool','key','--clearmodifiers','--delay','30',*k])
def typ(s): sp.run(['xdotool','type','--delay','15',s])
def click(x,y,b=1,*mods):
    for m in mods: sh('xdotool keydown '+m)
    sh(f'xdotool mousemove {x} {y} click {b}')
    for m in mods: sh('xdotool keyup '+m)
def drag(x,y,X,Y,mod=''):
    if mod: sh('xdotool keydown '+mod)
    sh(f'xdotool mousemove {x} {y} mousedown 1; sleep .1; xdotool mousemove {(x+X)//2} {(y+Y)//2}; sleep .1; xdotool mousemove {X} {Y}; sleep .1; xdotool mouseup 1')
    if mod: sh('xdotool keyup '+mod)
def lines():
    try: return open(LOG).read().splitlines()
    except FileNotFoundError: return []
def wait(f,t=10):
    t0=time.time()
    while time.time()-t0<t:
        if f(): return round(time.time()-t0,2)
        time.sleep(.05)
def got(f,t=1.5):
    b=len(lines()); f(); wait(lambda:len(lines())>b,t); time.sleep(.12); return [l[4:] for l in lines()[b:]]
def snap(n): sh(f'import -window root /tmp/{n}.png')
def keys():
    for n,k in {'a':'a','shift+a':'A','enter':'Return','shift+enter':'shift+Return','ctrl+enter':'ctrl+Return','ctrl+c':'ctrl+c','ctrl+b':'ctrl+b','esc':'Escape','tab':'Tab','shift+tab':'shift+Tab','up':'Up','alt+left':'alt+Left','backspace':'BackSpace'}.items(): print(f'{n:12}',got(lambda:key(k)))
WL=N in('12','22')
def setclip(s): sp.run(['sh','-c',f'printf "{s}" | '+(f'XDG_RUNTIME_DIR=/tmp/run{N} WAYLAND_DISPLAY=wl{N} wl-copy' if WL else 'xclip -selection clipboard -i')+' >/dev/null 2>&1']); time.sleep(.5)
def getclip(): return sh(f'XDG_RUNTIME_DIR=/tmp/run{N} WAYLAND_DISPLAY=wl{N} timeout 3 wl-paste -n' if WL else 'timeout 3 xclip -selection clipboard -o')
