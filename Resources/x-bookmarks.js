// Runs inside X's bookmarks page, in SaveX's own window (see XBookmarks.swift), signed in as the user.
// X only keeps the posts near the screen in the page, so this scrolls through the list and notes each
// post as it goes by, telling the window how far it is and handing everything over at the end.
(() => {
  if (window.__markxCollecting) return;
  const run = (window.__markxCollecting = { stop: false });
  const tell = (message) => window.webkit.messageHandlers.markx.postMessage(message);
  const posts = new Map();
  // Asked only for what is new: the posts SaveX has had before. The list is newest first, so a good run
  // of those means the rest is known too. (One or two among new ones prove nothing.)
  const had = new Set(window.__markxKnown || []);
  delete window.__markxKnown;
  const caughtUp = () => {
    if (!had.size) return false;
    let run = 0;
    for (const id of posts.keys()) { run = had.has(id) ? run + 1 : 0; if (run >= 8) return true; }
    return false;
  };

  const picture = /^https:\/\/pbs\.twimg\.com\/(media|ext_tw_video_thumb|amplify_video_thumb|tweet_video_thumb|card_img)\//;
  const large = (src) => {
    const url = new URL(src);
    if (url.searchParams.has("name")) url.searchParams.set("name", "large");
    return url.href;
  };
  // Where the page tells bookmarked posts apart (the filled button), only those are taken: X shows
  // likes in a tab beside them.
  // The bookmark button is the last of a post's on/off buttons, after repost and like.
  const bookmarked = (post) => !!post.querySelector('[data-testid="removeBookmark"]')
    || [...post.querySelectorAll("button[aria-pressed]")].at(-1)?.getAttribute("aria-pressed") === "true";
  const marked = [...document.querySelectorAll("article")].some(bookmarked);
  // X changes how it labels things; each is looked for the old way and the new. A quoted post sits in
  // a box of its own (role=link), and its words are not this post's.
  const words = (post) => {
    const own = [...post.querySelectorAll('[data-testid="tweetText"], div[dir="auto"][lang]')].find((el) => !el.closest('[role="link"]') && el.closest("article") === post);
    return (own?.innerText || "").replace(/\s*…?\s*(daha fazla(sı| göster)?|show more)…?\s*$/i, "").trim();
  };
  const author = (post, handle) => {
    const el = post.querySelector('[data-testid="User-Name"]')
      || [...post.querySelectorAll(`a[href="/${handle}"] div[dir="auto"]`)].find((one) => one.innerText.trim());
    return (el?.innerText || "").trim().split("\n")[0].trim();
  };
  const scan = () => {
    for (const post of document.querySelectorAll("article")) {
      if (post.parentElement.closest("article")) continue; // a quoted post, inside the one that quotes it
      if (marked && !bookmarked(post)) continue;
      // The post's own link is the one around its date; a quoted post further down has its own.
      const link = post.querySelector('a[href*="/status/"] time')?.closest("a") || post.querySelector('a[href*="/status/"]');
      const parts = link?.href.match(/\.com\/([^/]+)\/status\/(\d+)/);
      if (!parts) continue;
      const known = posts.get(parts[2]) || { url: `https://x.com/${parts[1]}/status/${parts[2]}`, handle: parts[1], name: "", text: "", images: new Set() };
      known.text ||= words(post);
      known.name ||= author(post, parts[1]);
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
      if (caughtUp()) break;
      const bottom = page.scrollTop + page.clientHeight >= page.scrollHeight - 8;
      still = posts.size === before && bottom ? still + 1 : 0;
      // More is still loading: be patient. Nothing is: that was the end.
      if (still >= (document.querySelector('main [role="progressbar"]') ? 25 : 12)) break;
      page.scrollBy(0, page.clientHeight * 0.8);
      await wait(850);
    }
    scan();
    page.scrollTo(0, 0);

    const items = [];
    for (const [id, post] of posts) {
      if (had.has(id)) continue;
      const note = [post.text, `${post.name || post.handle} (@${post.handle})`].filter(Boolean).join("\n\n");
      const title = (post.text.split("\n").find((line) => line.trim()) || post.name || `@${post.handle}`).trim().slice(0, 120);
      const base = { url: post.url, title, note };
      if (post.images.size) for (const image of post.images) items.push({ ...base, image });
      else items.push(base);
    }
    // A bookmark folder has its number in the address; its name is on the chosen tab or in the heading.
    const named = document.querySelector('[role="tab"][aria-selected="true"]') || document.querySelector('[data-testid="primaryColumn"] h2');
    const heading = /\/\d+\/?$/.test(location.pathname) ? (named?.innerText || "").trim().split("\n")[0] : "";
    delete window.__markxCollecting;
    tell({ done: true, count: posts.size, ids: [...posts.keys()], items, title: heading.slice(0, 80) });
  })();
})();
