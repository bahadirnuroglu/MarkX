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
  } catch {
    flash(tabId, "!", "#d64545", "MarkX açık değil. Uygulamayı açıp yeniden dene.");
  }
}

function flash(tabId, text, color, title) {
  chrome.action.setBadgeBackgroundColor({ color });
  chrome.action.setBadgeText({ text, tabId });
  chrome.action.setTitle({ title, tabId });
  setTimeout(() => chrome.action.setBadgeText({ text: "", tabId }), 2500);
}

chrome.action.onClicked.addListener((tab) => {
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

async function saveAll(tab) {
  if (!tab?.id) return;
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
