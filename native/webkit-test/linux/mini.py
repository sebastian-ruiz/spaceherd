import gi,sys,os,threading,http.server,functools
gi.require_version('Gtk','4.0'); gi.require_version('WebKit','6.0')
from gi.repository import Gtk,WebKit,GLib
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(s,*a): pass
for p in (48301,48302): threading.Thread(target=http.server.ThreadingHTTPServer(('127.0.0.1',p),functools.partial(H,directory='/w/linux/mini')).serve_forever,daemon=True).start()
C={'same origin':('http://127.0.0.1:48301','http://127.0.0.1:48301'),'same host, other port':('http://127.0.0.1:48301','http://127.0.0.1:48302'),
'x.localhost in localhost':('http://localhost:48301','http://x.localhost:48302'),'x.localhost in 127.0.0.1':('http://127.0.0.1:48301','http://x.localhost:48302'),'a.localhost in b.localhost':('http://b.localhost:48301','http://a.localhost:48302')}
M=os.environ.get('MODES')
if M: C={m:('http://127.0.0.1:48301',f'http://x{i}.localhost:48302',m) for i,m in enumerate(M.split(','))}
else: C={k:(*v,'') for k,v in C.items()}
off=[x for x in os.environ.get('OFF','').split(',') if x]
def go(app):
    print('webkit',WebKit.get_major_version(),WebKit.get_minor_version(),WebKit.get_micro_version(),'off',off)
    if os.environ.get('LIST'):
        L=WebKit.Settings.get_all_features(); print([f.get_identifier() for f in (L.get(i) for i in range(L.get_length())) if any(k in f.get_identifier().lower() for k in os.environ['LIST'].split(','))])
    w=Gtk.ApplicationWindow(application=app,default_width=900,default_height=700); b=Gtk.Box(orientation=1); w.set_child(b); vs={}; dead={}
    for n,(t,f,m) in C.items():
        s=WebKit.Settings(); L=WebKit.Settings.get_all_features()
        for i in range(L.get_length()):
            if L.get(i).get_identifier() in off: s.set_feature_enabled(L.get(i),False)
        v=WebKit.WebView(network_session=WebKit.NetworkSession.new_ephemeral(),settings=s,vexpand=True); v.connect('web-process-terminated',lambda _v,r,n=n:dead.__setitem__(n,int(r)))
        b.append(v); v.load_uri(f'{t}/top.html#{f}/frame.html?m={m}'); vs[n]=v
    w.present()
    def end():
        for n,v in vs.items(): print(f'  {n:28}','KILLED' if n in dead else 'ok    ',v.get_title())
        app.quit()
    GLib.timeout_add(6000,end)
a=Gtk.Application(application_id='mini.a'+str(os.getpid())); a.connect('activate',go); a.run([])
