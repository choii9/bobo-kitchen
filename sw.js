/* 啵啵私厨 Service Worker
   策略：
   · 页面本体 → 网络优先，失败才用缓存（保证每次打开都是最新版）
   · 静态资源（图片/字体）→ 缓存优先（快，且离线可用）
   · 数据在 localStorage / IndexedDB，跟 SW 无关，更新不影响数据

   发版时改 VERSION 即可，旧缓存会被清掉。 */

const VERSION = "bobo-v1";
const APP_SHELL = [
  "./index.html",
  "./manifest.webmanifest",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/apple-touch-icon.png"
];

/* ---------- 安装 ---------- */
self.addEventListener("install", (e) => {
  e.waitUntil(
    caches.open(VERSION).then((c) => c.addAll(APP_SHELL)).catch(() => {})
  );
  self.skipWaiting();          // 新版本立刻接管，不用等所有标签关掉
});

/* ---------- 激活：清掉旧版本缓存 ---------- */
self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((k) => k !== VERSION && k.startsWith("bobo-"))
        .map((k) => caches.delete(k)))
    ).then(() => self.clients.claim())
  );
});

/* ---------- 请求 ---------- */
self.addEventListener("fetch", (e) => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;   // 跨域不管

  // 1) 页面本体：网络优先，2 秒拿不到就用缓存
  if (req.mode === "navigate" || url.pathname.endsWith(".html")) {
    e.respondWith(
      Promise.race([
        fetch(req).then((res) => {
          const copy = res.clone();
          caches.open(VERSION).then((c) => c.put(req, copy)).catch(() => {});
          return res;
        }),
        new Promise((_, reject) => setTimeout(() => reject("timeout"), 2000))
      ]).catch(() =>
        caches.match(req).then((hit) => hit || caches.match("./index.html"))
      )
    );
    return;
  }

  // 2) 静态资源：缓存优先
  e.respondWith(
    caches.match(req).then((hit) => {
      if (hit) return hit;
      return fetch(req).then((res) => {
        if (res && res.status === 200 && res.type === "basic") {
          const copy = res.clone();
          caches.open(VERSION).then((c) => c.put(req, copy)).catch(() => {});
        }
        return res;
      }).catch(() => hit);
    })
  );
});

/* ---------- 允许页面主动要求跳过等待 ---------- */
self.addEventListener("message", (e) => {
  if (e.data === "skipWaiting") self.skipWaiting();
});