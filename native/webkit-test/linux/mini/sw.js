self.addEventListener('install',e=>e.waitUntil(self.skipWaiting()));self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()));
self.addEventListener('fetch',e=>{if(!e.request.url.includes('virtual'))return;const m=new URL(location).searchParams.get('m');e.respondWith((async()=>{
if(m==='cache'){const c=await caches.open('x');await c.put(new Request('/k'),new Response('v'));}
if(m==='locks')await navigator.locks.request('x',{ifAvailable:true},async()=>1);
if(m==='tee'){const s=new Response('abc').body.tee();await new Response(s[0].pipeThrough(new TransformStream())).blob();}
return new Response('from-sw '+m)})())});
