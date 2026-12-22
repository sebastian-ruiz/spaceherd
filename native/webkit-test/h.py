from c import call as _c
import time,os,json
W=os.path.dirname(os.path.abspath(__file__)); tok=open(W+'/token').read().strip()
KC=dict(zip("asdfghzxcv",range(0,10)))|dict(b=11,q=12,w=13,e=14,r=15,y=16,t=17,o=31,u=32,i=34,p=35,l=37,j=38,k=40,n=45,m=46)|{'1':18,'2':19,'3':20,'4':21,'6':22,'5':23,'9':25,'7':26,'8':28,'0':29,' ':49,'.':47,',':43,'/':44,';':41,"'":39,'-':27,'=':24,'`':50}
SP={'enter':('\r',36),'esc':('\x1b',53),'f1':('\uf704',122),'down':('\uf701',125),'right':('\uf703',124),'tab':('\t',48),'back':('\x7f',51)}
def js(code): return _c(op='js',code=code)
def key(k,*mods):
    ch,code=SP.get(k) or (k,KC[k]); 
    return _c(op='key',ch=ch.upper() if 'shift' in mods else ch,code=code,mods=list(mods))
def typ(s):
    for ch in s:
        if ch=='\n': key('enter'); continue
        sh=ch.isupper() or ch in '>:"?()_+{}!'
        base={'>':'.',':':';','"':"'",'?':'/','(':'9',')':'0','_':'-','+':'=','{':'9','}':'9','!':'1'}.get(ch,ch.lower())
        _c(op='key',ch=ch,code=KC.get(base,0),mods=['shift'] if sh else [])
def wait(expr,t=15):
    t0=time.time()
    while time.time()-t0<t:
        if js('return !!('+expr+')')=='1': return round(time.time()-t0,2)
        time.sleep(.2)
    return None
def pal(cmd):
    key('f1'); a=wait("document.querySelector('.quick-input-widget')?.offsetHeight"); typ(cmd); time.sleep(.7)
    first=js("return document.querySelector('.quick-input-list .monaco-list-row.focused, .quick-input-list .monaco-list-row')?.textContent"); key('enter'); time.sleep(1); return a,first
def opn(name):
    r=key('p','cmd'); wait("document.querySelector('.quick-input-widget')?.offsetHeight"); typ(name); time.sleep(1); key('enter'); time.sleep(1.2); return r
def ed(): return js("return [...document.querySelectorAll('.editor-group-container.active .view-line')].map(l=>l.textContent).join('\\n')")
def snap(n): _c(op='snap',file=f'{W}/{n}.png')
def status(): return js("return 'tabs='+[...document.querySelectorAll('.tab')].map(t=>t.textContent+(t.classList.contains('dirty')?'*':''))+' active='+document.activeElement.className+' toasts='+[...document.querySelectorAll('.notification-toast')].map(t=>t.textContent)")
