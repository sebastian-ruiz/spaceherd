# runs inside the container
import sys,subprocess as sp,time,os; sys.path.insert(0,'/w'); os.environ.setdefault('DISPLAY',':9')
from c import call as _call
PORT=int(os.environ.get('PORT','47991'))
def call(**k): return _call(port=PORT,**k)
tok=open('/home/u/token').read().strip()
def js(c): return call(op='js',code=c)
def key(*k): sp.run(['xdotool','key','--delay','40',*k]); time.sleep(.15)
def typ(s): sp.run(['xdotool','type','--delay','25',s]); time.sleep(.3)
def wait(e,t=20):
    t0=time.time()
    while time.time()-t0<t:
        if js('return !!('+e+')')=='true': return round(time.time()-t0,2)
        time.sleep(.2)
def snap(n): sp.run(f'import -window root /tmp/{n}.png',shell=True)
def ed(): return js("return [...document.querySelectorAll('.editor-group-container.active .view-line')].map(l=>l.textContent).join('\\n')")
def opn(n): key('ctrl+p'); wait("document.querySelector('.quick-input-widget')?.offsetHeight",5); typ(n); time.sleep(.8); key('Return'); time.sleep(1.2)
