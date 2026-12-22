import gi,json,socket,threading,os,sys
gi.require_version('Gtk','4.0'); gi.require_version('WebKit','6.0')
from gi.repository import Gtk,WebKit,GLib,Gdk
log=[]; views={}; st={'cur':None}
def main(app):
    win=Gtk.ApplicationWindow(application=app,title='wktest',default_width=1200,default_height=800); stack=Gtk.Stack(); win.set_child(stack)
    base='/home/u/wkdata'+os.environ.get('PORT',''); ns=WebKit.NetworkSession.new(base+'/data',base+'/cache') if not os.environ.get('BARE') else WebKit.NetworkSession.get_default()
    def make(k):
        s=WebKit.Settings(); L=WebKit.Settings.get_all_features()
        for i in range(L.get_length()):
            if L.get(i).get_identifier() in os.environ.get('OFF','').split(','): s.set_feature_enabled(L.get(i),False)
        s.set_enable_developer_extras(True); s.set_enable_write_console_messages_to_stdout(True); s.set_javascript_can_access_clipboard(not os.environ.get('NOCLIP'))
        if os.environ.get('HW'): s.set_hardware_acceleration_policy(getattr(WebKit.HardwareAccelerationPolicy,os.environ['HW']))
        ucm=WebKit.UserContentManager()
        if os.environ.get('ANCHOR'):
            ucm.add_script(WebKit.UserScript.new(open('/w/mac/anchor.js').read().replace("!CSS.supports('anchor-name', '--x')","true"),WebKit.UserContentInjectedFrames.TOP_FRAME,WebKit.UserScriptInjectionTime.START,None,None))
        if os.environ.get('ENDPOINT'): ucm.add_script(WebKit.UserScript.new(open('/w/mac/'+os.environ['ENDPOINT']+'.js').read(),WebKit.UserContentInjectedFrames.TOP_FRAME,WebKit.UserScriptInjectionTime.START,None,None))
        v=WebKit.WebView(network_session=ns,settings=s,user_content_manager=ucm); v.connect('web-process-terminated',lambda _v,r:log.append(f'process died {r}'))
        def dec(_v,d,t):
            if t==WebKit.PolicyDecisionType.RESPONSE: return False
            u=d.get_navigation_action().get_request().get_uri()
            if t==WebKit.PolicyDecisionType.NEW_WINDOW_ACTION or u.split(':')[0] not in('http','https','about','blob','data'): log.append('open '+u); d.ignore(); return True
            return False
        if not os.environ.get('BARE'): v.connect('decide-policy',dec)
        if not os.environ.get('BARE'): v.connect('permission-request',lambda _v,r:(log.append('perm '+type(r).__name__),r.allow(),True)[2])
        stack.add_named(v,k); views[k]=v; return v
    def handle(r,done):
        op=r['op']
        if op=='show':
            v=views.get(r['key']) or make(r['key']); stack.set_visible_child(v); st['cur']=v; v.grab_focus()
            if r.get('url'): v.load_uri(r['url'])
            done('ok')
        elif op=='js':
            def cb(v,res):
                try: x=v.call_async_javascript_function_finish(res); done(x.to_string())
                except Exception as e: done('ERR '+str(e))
            st['cur'].call_async_javascript_function(r['code'],-1,None,None,None,None,cb)
        elif op=='close': v=views.pop(r['key']); stack.remove(v); done('ok')
        elif op=='log': done(json.dumps(log)); log.clear()
        elif op=='ver': done(f'{WebKit.get_major_version()}.{WebKit.get_minor_version()}.{WebKit.get_micro_version()} gtk {Gtk.get_major_version()}.{Gtk.get_minor_version()}')
        elif op=='quit': done('ok'); app.quit()
    def serve():
        s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(('127.0.0.1',int(os.environ.get('PORT','47991')))); s.listen(8)
        while True:
            c,_=s.accept(); b=b''
            while (x:=c.recv(65536)): b+=x
            if not b: c.close(); continue
            def done(o,c=c): 
                try: c.sendall((str(o)+'\n').encode())
                finally: c.close()
            GLib.idle_add(lambda r=json.loads(b),d=done:(handle(r,d),False)[1])
    threading.Thread(target=serve,daemon=True).start(); win.present()
a=Gtk.Application(application_id='test.wk'+os.environ.get('PORT','x')[-1].replace('1','a').replace('2','b').replace('3','c').replace('4','d')); a.connect('activate',main); a.run([])
