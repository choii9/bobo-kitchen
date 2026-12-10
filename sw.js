/* 啵啵私厨 Service Worker
   策略：
   · 页面本体 → 网络优先，失败才用缓存（保证每次打开都是最新版）
   · 静态资源（图片/字体/图标）→ 缓存优先（快，且离线可用）
   · 数据在 localStorage / IndexedDB，跟 SW 无关，更新不影响数据

   发版时改 VERSION 即可，旧缓存会被清掉。 */

const VERSION = "bobo-v14";

/* 首装就预缓存整包：页面 + manifest + 图标 + 所有界面插图
   这样第二次打开即使完全断网，界面也不会缺图。 */
const APP_SHELL = [
  "./index.html",
  "./manifest.webmanifest",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/icon-mask-512.png",
  "./icons/apple-touch-icon.png",
  "./favicon.ico",
  "./icons/startup.jpg",
  /* 启动页 / 首页 */
  "./assets/hero.jpg",
  /* 首页功能入口图标 */
  "./assets/dine.png",
  "./assets/take.png",
  "./assets/order.png",
  "./assets/prep.png",
  "./assets/wish.png",
  "./assets/coin.png",
  "./assets/menu.png",
  "./assets/vip-pig.png",
  /* 头像与点餐页海报 */
  "./assets/av-bao.png",
  "./assets/av-bo.png",
  "./assets/poster-bao.jpg",
  "./assets/poster-bo.jpg"
];

/* ---------- 安装：一次性把整包塞进缓存 ---------- */
self.addEventListener("install", (e) => {
  e.waitUntil(
    caches.open(VERSION).then((c) => {
      /* 逐个 add，一张图失败不至于整包失败 */
      return Promise.all(
        APP_SHELL.map((u) =>
          c.add(new Request(u, { cache: "reload" })).catch(() => {})
        )
      );
    })
  );
  self.skipWaiting();          // 新版本立刻接管，不用等所有标签关掉
});

/* ---------- 激活：清掉旧版本缓存，并把版本号广播给页面 ---------- */
self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((k) => k !== VERSION && k.startsWith("bobo-"))
        .map((k) => caches.delete(k)))
    )
      .then(() => self.clients.claim())
      .then(tellVersion)
  );
});

/* 把本 SW 的版本号发给所有页面，页面靠它判断「是否真的换了新版本」 */
function tellVersion(){
  return self.clients.matchAll({ includeUncontrolled: true, type: "window" })
    .then((cs) => cs.forEach((c) => c.postMessage({ t: "BOBO_SW", v: VERSION })))
    .catch(() => {});
}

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
        caches.match(req).then((hit) =>
          hit || caches.match("./index.html", { ignoreSearch: true })
        )
      )
    );
    return;
  }

  // 2) 静态资源：缓存优先（忽略 ?v= 之类的查询串，避免破缓存参数导致重复下载）
  e.respondWith(
    caches.match(req, { ignoreSearch: true }).then((hit) => {
      if (hit) {
        /* 命中后后台静默刷新，下次打开就是新的 */
        fetch(req).then((res) => {
          if (res && res.status === 200) {
            caches.open(VERSION).then((c) => c.put(req, res.clone())).catch(() => {});
          }
        }).catch(() => {});
        return hit;
      }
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