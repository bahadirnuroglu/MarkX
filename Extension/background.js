// Hands the page, link or image to the MarkX app, which opens its Quick Add panel
// so you can type keywords and press Return.
const ENDPOINT = "http://127.0.0.1:48921/add";

async function send(payload, tabId) {
  try {
    const response = await fetch(ENDPOINT, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-BookmarkX": "1" },
      body: JSON.stringify(payload),
    });
    if (!response.ok) throw new Error(String(response.status));
    flash(tabId, "✓", "#1f9d55", "MarkX'e Kaydet");
    return true;
  } catch {
    flash(tabId, "!", "#d64545", "MarkX açık değil. Uygulamayı açıp yeniden dene.");
    return false;
  }
}

function flash(tabId, text, color, title) {
  chrome.action.setBadgeBackgroundColor({ color });
  chrome.action.setBadgeText({ text, tabId });
  chrome.action.setTitle({ title, tabId });
  setTimeout(() => chrome.action.setBadgeText({ text: "", tabId }), 2500);
}

// On X's own bookmarks page (or one of its folders) the icon means "bring these over":
// the address of that page is of no use to anyone.
const onXBookmarks = (url) => /^https:\/\/(www\.|mobile\.)?(x|twitter)\.com\/i\/bookmarks(\/|\?|#|$)/.test(url || "");

chrome.action.onClicked.addListener((tab) => {
  if (onXBookmarks(tab.url)) return void saveXBookmarks(tab);
  send({ url: tab.url, title: tab.title }, tab.id);
});

// One entry, so Chrome shows it directly in the right-click menu instead of a submenu.
// What gets saved depends on what was clicked: image > video > link > selected text > page.
chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: "save",
      title: "MarkX'e Kaydet",
      contexts: ["page", "link", "image", "video", "selection"],
    });
    // On the toolbar icon's own menu, so the page menu keeps its single entry.
    chrome.contextMenus.create({
      id: "save-all",
      title: "Bu sayfadaki tüm görselleri kaydet",
      contexts: ["action"],
    });
  });
});

// Runs inside the page. Scrolls to the end so lazily loaded images (Pinterest boards,
// Cosmos collections, any masonry grid) all get a turn, and notes each one with the link it sits in.
async function collectImages() {
  const found = new Map();
  const best = (img) => {
    let src = img.currentSrc || img.src || "";
    const set = img.getAttribute("srcset");
    if (set) {
      const parts = set.split(",").map((part) => part.trim().split(/\s+/)).filter((part) => part[0]);
      parts.sort((a, b) => (parseFloat(b[1]) || 0) - (parseFloat(a[1]) || 0));
      if (parts[0]) {
        try { src = new URL(parts[0][0], location.href).href; } catch {}
      }
    }
    // Cosmos serves each image at the width asked for; grids ask for 400.
    if (/^https:\/\/cdn\.cosmos\.so\//.test(src)) return src.replace(/([?&]w=)\d+/, "$11600");
    // Pinterest grids show small renditions; the same path has a larger one.
    return src.replace(/(i\.pinimg\.com)\/\d+x\d*(?:_RS)?\//, "$1/736x/");
  };
  const scan = () => {
    for (const img of document.images) {
      const box = img.getBoundingClientRect();
      if (box.width < 120 || box.height < 120) continue;
      const src = best(img);
      if (!/^https?:/.test(src) || found.has(src)) continue;
      // The link is usually around the image; on some grids it sits beside it in the same card.
      let link = img.closest("a[href]");
      for (let el = img.parentElement, depth = 0; !link && el && depth < 6; depth++, el = el.parentElement) {
        if (el.querySelectorAll("img").length > 1) break;
        link = el.querySelector("a[href]");
      }
      const pin = img.closest("[data-test-pin-id]")?.getAttribute("data-test-pin-id");
      let alt = (img.alt || "").trim();
      // Cosmos describes instead of naming: keep a quoted page title, drop "An image uploaded on …".
      const described = alt.match(/^An? .*?(?:"(.+)" )?(?:uploaded|added|saved)\b.*? on /);
      if (described) alt = described[1] || "";
      found.set(src, {
        image: src,
        url: link ? link.href : pin ? `${location.origin}/pin/${pin}/` : location.href,
        title: alt.length > 3 ? alt.slice(0, 200) : "",
      });
    }
  };
  // The page itself usually scrolls; some apps (Cosmos) lock it and scroll the body or an inner pane instead.
  let scroller = document.scrollingElement || document.documentElement;
  let room = getComputedStyle(scroller).overflowY === "hidden" ? 0 : scroller.scrollHeight - scroller.clientHeight;
  for (const el of document.querySelectorAll("body, main, div, section")) {
    const extra = el.scrollHeight - el.clientHeight;
    if (extra > room + 50 && /(auto|scroll)/.test(getComputedStyle(el).overflowY)) { room = extra; scroller = el; }
  }
  const start = scroller.scrollTop;
  const began = Date.now();
  let still = 0;
  scan();
  while (still < 4 && found.size < 1500 && Date.now() - began < 90000) {
    const before = found.size;
    const height = scroller.scrollHeight;
    scroller.scrollBy(0, scroller.clientHeight * 0.9);
    await new Promise((done) => setTimeout(done, 700));
    scan();
    still = found.size === before && scroller.scrollHeight === height ? still + 1 : 0;
  }
  scroller.scrollTo(0, start);
  // "habit tracker screens — by @design / Cosmos" → "habit tracker screens": it becomes the folder's name.
  // The board or collection name is the page's heading; the tab title is the fallback
  // ("habit tracker screens — by @design / Cosmos" → "habit tracker screens"). Empty when all it says is the site.
  const heading = (document.querySelector("h1")?.innerText || "").trim().split("\n")[0];
  let title = heading || document.title.replace(/^\(\d+\)\s*/, "")
    .replace(/\s*[—|/]\s*(by @\S+\s*\/\s*)?(Cosmos|Pinterest)\s*$/i, "").replace(/\s+—\s+by @\S+$/i, "").trim();
  if (/^(cosmos|pinterest)$/i.test(title)) title = "";
  return { title: title.slice(0, 80), items: [...found.values()] };
}

// Runs inside X's bookmarks page, in the user's own signed-in tab. X only keeps the posts near the
// screen in the page, so it scrolls through the list and notes each post as it goes by. That can take
// minutes, longer than the extension's worker is kept alive: the page does the work and calls the
// worker at the end. A small panel shows how far it is and can stop it early.
function collectXBookmarks() {
  if (window.__markxCollecting) { window.__markxCollecting.stop = true; return; }
  const run = (window.__markxCollecting = { stop: false });
  const posts = new Map();

  const panel = document.createElement("div");
  panel.style.cssText = "position:fixed;right:20px;bottom:20px;z-index:2147483647;display:flex;align-items:center;gap:14px;" +
    "padding:12px 12px 12px 18px;border-radius:999px;background:#111;color:#fff;border:1px solid #3a3a3a;" +
    "box-shadow:0 12px 40px rgba(0,0,0,.45);font:500 13px -apple-system,system-ui,sans-serif";
  const label = document.createElement("span");
  const button = document.createElement("button");
  button.textContent = "Durdur ve kaydet";
  button.style.cssText = "border:0;border-radius:999px;padding:8px 14px;background:#fff;color:#000;font:600 12px -apple-system,system-ui,sans-serif;cursor:pointer";
  button.onclick = () => { run.stop = true; };
  panel.append(label, button);
  document.body.append(panel);

  const picture = /^https:\/\/pbs\.twimg\.com\/(media|ext_tw_video_thumb|amplify_video_thumb|tweet_video_thumb|card_img)\//;
  const large = (src) => {
    const url = new URL(src);
    if (url.searchParams.has("name")) url.searchParams.set("name", "large");
    return url.href;
  };
  const scan = () => {
    for (const post of document.querySelectorAll("article")) {
      // The post's own link is the one around its date; a quoted post further down has its own.
      const link = post.querySelector('a[href*="/status/"] time')?.closest("a") || post.querySelector('a[href*="/status/"]');
      const parts = link?.href.match(/\.com\/([^/]+)\/status\/(\d+)/);
      if (!parts) continue;
      const known = posts.get(parts[2]) || { url: `https://x.com/${parts[1]}/status/${parts[2]}`, handle: parts[1], name: "", text: "", images: new Set() };
      known.text ||= (post.querySelector('[data-testid="tweetText"]')?.innerText || "").trim();
      known.name ||= (post.querySelector('[data-testid="User-Name"]')?.innerText || "").split("\n")[0].trim();
      // Pictures come in a moment after the post does, so a post already noted is looked at again.
      for (const el of post.querySelectorAll("img, video")) {
        const src = el.tagName === "VIDEO" ? el.poster : el.src;
        if (picture.test(src || "")) known.images.add(large(src));
      }
      posts.set(parts[2], known);
    }
  };
  const wait = (ms) => new Promise((done) => setTimeout(done, ms));

  (async () => {
    const page = document.scrollingElement;
    const start = page.scrollTop;
    page.scrollTo(0, 0);
    await wait(900);
    let still = 0;
    while (!run.stop && posts.size < 5000) {
      // X draws nothing in a tab that is not showing: wait for it to come back rather than take that for the end.
      if (document.hidden) { await wait(1000); continue; }
      const before = posts.size;
      scan();
      label.textContent = `MarkX: ${posts.size} gönderi · bu sekme açık kalsın`;
      const bottom = page.scrollTop + page.clientHeight >= page.scrollHeight - 8;
      still = posts.size === before && bottom ? still + 1 : 0;
      // More is still loading: be patient. Nothing is: that was the end.
      if (still >= (document.querySelector('main [role="progressbar"]') ? 25 : 6)) break;
      page.scrollBy(0, page.clientHeight * 0.8);
      await wait(850);
    }
    scan();
    page.scrollTo(0, start);
    button.remove();

    const items = [];
    for (const post of posts.values()) {
      const note = [post.text, `${post.name || post.handle} (@${post.handle})`].filter(Boolean).join("\n\n");
      const title = (post.text.split("\n").find((line) => line.trim()) || post.name || `@${post.handle}`).trim().slice(0, 120);
      const base = { url: post.url, title, note };
      if (post.images.size) for (const image of post.images) items.push({ ...base, image });
      else items.push(base);
    }
    // A bookmark folder has its number in the address and its name in the heading.
    const heading = /\/i\/bookmarks\/\d+/.test(location.pathname)
      ? (document.querySelector('[data-testid="primaryColumn"] h2')?.innerText || "").trim().split("\n")[0] : "";
    label.textContent = items.length ? `MarkX: ${posts.size} gönderi gönderiliyor…` : "MarkX: burada yer işareti bulunamadı";
    let ok = false;
    if (items.length) {
      try { ok = await chrome.runtime.sendMessage({ xBookmarks: { items, title: (heading || "X yer işaretleri").slice(0, 80) } }); } catch {}
      label.textContent = ok ? `MarkX: ${posts.size} gönderi hazır · MarkX çubuğunda ↵ ile kaydet` : "MarkX açık değil";
    }
    if (items.length && !ok) {
      // Minutes of scrolling are not thrown away because the app was closed: open it and try again.
      const again = document.createElement("button");
      again.textContent = "MarkX'i açtım, gönder";
      again.style.cssText = button.style.cssText;
      again.onclick = async () => {
        let sent = false;
        try { sent = await chrome.runtime.sendMessage({ xBookmarks: { items, title: (heading || "X yer işaretleri").slice(0, 80) } }); } catch {}
        if (sent) { label.textContent = "MarkX çubuğunda ↵ ile kaydet"; again.remove(); setTimeout(() => panel.remove(), 6000); }
      };
      panel.append(again);
    } else {
      setTimeout(() => panel.remove(), 6000);
    }
    delete window.__markxCollecting;
  })();
}

async function saveXBookmarks(tab) {
  try {
    await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: collectXBookmarks });
  } catch {
    flash(tab.id, "!", "#d64545", "Bu sayfa okunamıyor.");
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message?.xBookmarks || !sender.tab) return;
  send({ ...message.xBookmarks, url: sender.tab.url }, sender.tab.id).then(reply);
  return true; // the reply comes later
});

async function saveAll(tab) {
  if (!tab?.id) return;
  if (onXBookmarks(tab.url)) return void saveXBookmarks(tab);
  chrome.action.setBadgeBackgroundColor({ color: "#666666" });
  chrome.action.setBadgeText({ text: "…", tabId: tab.id });
  try {
    const [run] = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: collectImages });
    const result = run?.result;
    if (!result || result.items.length === 0) {
      flash(tab.id, "0", "#d64545", "Bu sayfada görsel bulunamadı.");
      return;
    }
    await send({ items: result.items, title: result.title, url: tab.url }, tab.id);
  } catch {
    flash(tab.id, "!", "#d64545", "Bu sayfa okunamıyor.");
  }
}

chrome.commands.onCommand.addListener((command, tab) => {
  if (command === "save-all") saveAll(tab);
});

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId === "save-all") return void saveAll(tab);
  const page = info.pageUrl || tab?.url;
  if (info.mediaType === "image" && info.srcUrl) {
    send({ image: info.srcUrl, url: page, title: tab?.title }, tab?.id);
  } else if (info.mediaType === "video" && info.srcUrl) {
    send({ url: info.srcUrl, title: tab?.title }, tab?.id);
  } else if (info.linkUrl) {
    send({ url: info.linkUrl }, tab?.id);
  } else if (info.selectionText) {
    send({ text: info.selectionText, url: page }, tab?.id);
  } else {
    send({ url: page, title: tab?.title }, tab?.id);
  }
});
