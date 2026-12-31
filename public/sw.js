// Lets the installed app open with a weak or no connection.
const CACHE = 'journal-v1'

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.add('./index.html')))
  self.skipWaiting()
})
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()))

self.addEventListener('fetch', (event) => {
  const { request } = event
  const url = new URL(request.url)
  // Only our own files. Supabase and other services always go straight to the network.
  if (request.method !== 'GET' || url.origin !== self.location.origin) return
  // The update check (?check=) must see the real server.
  if (url.searchParams.has('check')) return

  event.respondWith(
    (async () => {
      const cache = await caches.open(CACHE)
      const isAsset = url.pathname.includes('/assets/') // hashed names never change
      const key = request.mode === 'navigate' ? './index.html' : request
      if (isAsset) {
        const hit = await cache.match(key, { ignoreVary: true })
        if (hit) return hit
      }
      try {
        const response = await fetch(request)
        if (response.ok) await cache.put(key, response.clone()).catch(() => {})
        return response
      } catch (error) {
        const hit = await cache.match(key, { ignoreVary: true })
        if (hit) return hit
        throw error
      }
    })(),
  )
})
