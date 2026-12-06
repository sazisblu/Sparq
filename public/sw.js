const CACHE = "sparq-v2";
// Static files that don't change per build. Note: '/' is NOT included on purpose.
const APP_SHELL = [
  "/manifest.json",
  "/icon.svg",
  "/sparq-logo.jpg",
  "/reaction-respect.svg",
  "/reaction-proof.svg",
  "/reaction-rip.svg",
];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(APP_SHELL)));
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    (async () => {
      // Delete old caches (including sparq-v1 with the stale index.html)
      const keys = await caches.keys();
      await Promise.all(
        keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)),
      );
      await self.clients.claim();
    })(),
  );
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  // Let Supabase and other cross-origin requests go straight to the network
  if (url.origin !== self.location.origin) return;

  // Pages: network first, so the HTML always points to the current build's files.
  // Falls back to the cached copy only when offline.
  if (req.mode === "navigate") {
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res.ok) {
            const copy = res.clone();
            caches.open(CACHE).then((c) => c.put("/index.html", copy));
          }
          return res;
        })
        .catch(() => caches.match("/index.html")),
    );
    return;
  }

  // Everything else: cache first, otherwise network. Never cache failed responses.
  event.respondWith(
    caches.match(req).then(
      (cached) =>
        cached ||
        fetch(req).then((res) => {
          if (
            res.ok &&
            (url.pathname.startsWith("/assets/") ||
              APP_SHELL.includes(url.pathname))
          ) {
            const copy = res.clone();
            caches.open(CACHE).then((c) => c.put(req, copy));
          }
          return res;
        }),
    ),
  );
});

self.addEventListener("push", (event) => {
  const payload = event.data ? event.data.json() : {};
  const icon = payload.icon
    ? new URL(payload.icon, self.registration.scope).href
    : "/sparq-logo.jpg";
  event.waitUntil(
    self.registration.showNotification(payload.title || "Sparq", {
      body: payload.body || "Your accountability partner sent an update.",
      icon,
      badge: payload.badge || "/sparq-logo.jpg",
      data: { url: payload.url || "/" },
    }),
  );
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil(
    clients
      .matchAll({ type: "window", includeUncontrolled: true })
      .then((windows) => {
        const target = event.notification.data?.url || "/";
        const existing = windows.find((client) => "focus" in client);
        if (existing) {
          existing.navigate(target);
          return existing.focus();
        }
        return clients.openWindow(target);
      }),
  );
});
