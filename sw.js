// Service worker simples: rede primeiro, cache como reserva
const CACHE = 'ed-v78';
const FILES = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './apple-touch-icon.png', './img/logo2.webp', './img/aguarela0.webp', './img/aguarela1.webp', './img/aguarela2.webp', './img/c0.webp', './img/c1.webp', './img/c2.webp', './img/c3.webp', './img/c4.webp', './img/c5.webp', './img/d0.webp', './img/d1.webp', './img/d2.webp', './img/d3.webp', './img/d4.webp', './img/d5.webp', './img/c6.webp', './img/c7.webp', './img/c8.webp', './img/c9.webp', './img/d6.webp', './img/d7.webp', './img/d8.webp', './img/d9.webp', './img/c0x.webp', './img/c1x.webp', './img/c2x.webp', './img/c3x.webp', './img/c4x.webp', './img/c5x.webp', './img/c6x.webp', './img/c7x.webp', './img/c8x.webp', './img/c9x.webp'];
self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(FILES))); self.skipWaiting(); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))); self.clients.claim(); });
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin) return;
  // HTML/JS/manifest: sempre a versão mais recente (sem a cache de 10 min do GitHub Pages); imagens: cache normal
  const fresco = e.request.mode === 'navigate' || /\.(html|js|webmanifest)$/.test(u.pathname) || u.pathname.endsWith('/');
  // imagens: primeiro da cache (aparecem logo), atualizadas em segundo plano
  if (!fresco && /\.(webp|png)$/.test(u.pathname)) {
    e.respondWith(caches.match(e.request).then(hit => {
      const net = fetch(e.request).then(r => { if (r.ok) { const copy = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); } return r; });
      return hit || net.catch(() => fetch(e.request, { cache: 'reload' }));
    }));
    return;
  }
  e.respondWith((fresco ? fetch(u.href, { cache: 'no-cache', credentials: 'same-origin' }) : fetch(e.request)).then(r => { const copy = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); return r; }).catch(() => caches.match(e.request)));
});
