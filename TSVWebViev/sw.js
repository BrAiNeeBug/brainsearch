// network first, cache as offline fallback
self.addEventListener('install',e=>e.waitUntil(caches.open('bs1').then(c=>c.addAll(['./','index.html']))));
self.addEventListener('fetch',e=>{
  if(e.request.method!=='GET'||new URL(e.request.url).origin!==location.origin)return;
  e.respondWith(fetch(e.request).then(r=>{
    if(r.ok){const copy=r.clone();caches.open('bs1').then(c=>c.put(e.request,copy))}
    return r;
  }).catch(()=>caches.match(e.request)));
});
