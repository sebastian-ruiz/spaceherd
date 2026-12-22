# Drives the test app over its socket.
import json,os,socket,time
D=os.path.dirname(os.path.abspath(__file__)); P=int(os.environ.get('GTPORT','47992'))
def call(**k):
    s=socket.create_connection(('127.0.0.1',P),timeout=40); s.sendall(json.dumps(k).encode()); s.shutdown(1); o=b''
    while (b:=s.recv(65536)): o+=b
    return o.decode().strip()
def text(): return call(op='text')
def wait(f,t=8):
    s=time.time()
    while time.time()-s<t:
        try:
            if f(): return round(time.time()-s,2)
        except OSError: pass   # still starting
        time.sleep(.05)
    return 'TIMEOUT'
CODES=dict(zip('asdfhgzxcv',range(10)))|dict(b=11,q=12,w=13,e=14,r=15,y=16,t=17,o=31,u=32,i=34,p=35,l=37,j=38,k=40,n=45,m=46)|{'1':18,'2':19,'3':20,'4':21,'=':24,'-':27,'0':29,']':30,'[':33,"'":39,';':41,'\\':42,',':43,'/':44,'.':47,' ':49,'\r':36,'\t':48,'\x7f':51,'\x1b':53}
SP=dict(enter='\r',tab='\t',bs='\x7f',esc='\x1b',up='\uf700',down='\uf701',left='\uf702',right='\uf703'); SC=dict(up=126,down=125,left=123,right=124)
def key(k,*mods):
    raw=SP.get(k,k); code=SC[k] if k in SC else CODES[raw.lower()]; ch=raw
    if 'ctrl' in mods and len(raw)==1 and raw.isalpha(): ch=chr(ord(raw.lower())-96)
    return call(op='key',ch=ch,raw=raw,code=code,mods=list(mods))
def typ(s):
    for c in s: key(c,*(['shift'] if c.isupper() else []))
