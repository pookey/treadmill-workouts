// Opens without a connection, and keeps the two big models so they're downloaded once. Never touches check-ins or photos.
const SHELL = 'shell-10', MODELS = 'models-1';
const FILES = ['/', '/style.css', '/body3d.css', '/body3d.json', '/help.json', '/manifest.webmanifest', '/icon-192.png', ...['app', 'body', 'body3d', 'capture', 'film', 'help', 'page', 'store', 'trend', 'turn', 'worker'].map(f => `/js/${f}.js`)];

self.addEventListener('install', e => { self.skipWaiting(); e.waitUntil(caches.open(SHELL).then(c => c.addAll(FILES))); });
self.addEventListener('activate', e => e.waitUntil((async () => {
  for (const k of await caches.keys()) if (k !== SHELL && k !== MODELS) await caches.delete(k);
  await self.clients.claim();
})()));
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || url.pathname.startsWith('/api/')) return;
  const models = url.pathname.startsWith('/vendor/');
  e.respondWith((async () => {
    const cache = await caches.open(models ? MODELS : SHELL), kept = await cache.match(url.pathname);
    if (models && kept) return kept;
    try {
      const r = await fetch(e.request);
      if (r.ok) e.waitUntil(cache.put(url.pathname, r.clone()));
      return r;
    } catch (error) { if (kept) return kept; throw error; }
  })());
});
