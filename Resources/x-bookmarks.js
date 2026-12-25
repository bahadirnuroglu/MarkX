// Runs inside X's bookmarks page, in MarkX's own window (see XBookmarks.swift), signed in as the user.
// X only keeps the posts near the screen in the page, so this scrolls through the list and notes each
// post as it goes by, telling the window how far it is and handing everything over at the end.
(() => {
  if (window.__markxCollecting) return;
  const run = (window.__markxCollecting = { stop: false });
  const tell = (message) => window.webkit.messageHandlers.markx.postMessage(message);
  const posts = new Map();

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
    page.scrollTo(0, 0);
    await wait(900);
    let still = 0;
    while (!run.stop && posts.size < 5000) {
      // X draws nothing in a window that is not showing: wait for it rather than take that for the end.
      if (document.hidden) { tell({ count: posts.size, hidden: true }); await wait(1000); continue; }
      const before = posts.size;
      scan();
      tell({ count: posts.size });
      const bottom = page.scrollTop + page.clientHeight >= page.scrollHeight - 8;
      still = posts.size === before && bottom ? still + 1 : 0;
      // More is still loading: be patient. Nothing is: that was the end.
      if (still >= (document.querySelector('main [role="progressbar"]') ? 25 : 6)) break;
      page.scrollBy(0, page.clientHeight * 0.8);
      await wait(850);
    }
    scan();
    page.scrollTo(0, 0);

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
    delete window.__markxCollecting;
    tell({ done: true, count: posts.size, items, title: heading.slice(0, 80) });
  })();
})();
