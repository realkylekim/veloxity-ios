// Runs in its own content world. A page can neither see nor change what is kept here.
(() => {
  if (window.vx) return;
  const ids = new WeakMap(), refs = new Map();
  let next = 1, changes = 0, touched = performance.now();
  new MutationObserver(list => { changes += list.length; touched = performance.now(); })
    .observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ["hidden", "aria-expanded", "aria-hidden", "disabled", "open", "value", "class", "style"] });

  const clean = (text, most = 160) => { text = (text || "").replace(/\s+/g, " ").trim(); return text.length > most ? text.slice(0, most - 1) + "…" : text; };
  const refOf = el => { let id = ids.get(el); if (!id) { id = "e" + next++; ids.set(el, id); refs.set(id, new WeakRef(el)); } return id; };
  const find = id => { const el = refs.get(String(id).replace(/[\[\]\s]/g, ""))?.deref(); return el && el.isConnected ? el : null; };

  // Children in the order they are drawn, through open shadow roots and frames of the same site.
  const inside = el => {
    if (el.shadowRoot) return [...el.shadowRoot.children];
    if (el.tagName === "SLOT") { const given = el.assignedElements(); if (given.length) return given; }
    if (el.tagName === "IFRAME") { try { return el.contentDocument?.body ? [el.contentDocument.body] : []; } catch { return []; } }
    return [...el.children];
  };
  const viewOf = el => el.ownerDocument.defaultView || window;
  const box = el => {
    const r = el.getBoundingClientRect(); let x = r.left, y = r.top, w = viewOf(el);
    while (w !== window && w.frameElement) { const f = w.frameElement.getBoundingClientRect(); x += f.left; y += f.top; w = w.parent; }
    return { x, y, w: r.width, h: r.height };
  };
  const seen = el => {
    if (el.closest?.("[aria-hidden=true],[inert]")) return false;
    if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
    const r = el.getBoundingClientRect(); return r.width > 1 && r.height > 1;
  };
  const kinds = { A: "link", BUTTON: "button", SELECT: "menu", TEXTAREA: "field", SUMMARY: "button", OPTION: "option" };
  const boxes = { checkbox: "checkbox", radio: "radio", submit: "button", button: "button", reset: "button", image: "button", file: "file", range: "slider" };
  const roles = new Set(["button", "link", "checkbox", "radio", "switch", "tab", "menuitem", "menuitemcheckbox", "menuitemradio", "option", "combobox", "searchbox", "textbox", "slider", "spinbutton", "treeitem"]);
  const roleOf = el => {
    const said = el.getAttribute("role");
    if (roles.has(said)) return said === "searchbox" || said === "textbox" ? "field" : said === "combobox" ? (el.tagName === "INPUT" ? "field" : "menu") : said;
    if (el.tagName === "A") return el.hasAttribute("href") ? "link" : null;
    if (el.tagName === "INPUT") return el.type === "hidden" ? null : boxes[el.type] || "field";
    if (kinds[el.tagName]) return kinds[el.tagName];
    if (el.isContentEditable && el.parentElement && !el.parentElement.isContentEditable) return "field";
    // Pages also make buttons out of plain boxes.
    if (el.hasAttribute("onclick") || (el.tabIndex >= 0 && el.hasAttribute("tabindex") && getComputedStyle(el).cursor === "pointer")) return "button";
    return null;
  };
  const nameOf = el => {
    const by = el.getAttribute("aria-labelledby");
    if (by) { const text = by.split(/\s+/).map(id => el.getRootNode().getElementById?.(id)?.textContent || "").join(" "); if (text.trim()) return clean(text); }
    const label = el.getAttribute("aria-label"); if (label?.trim()) return clean(label);
    if (["INPUT", "SELECT", "TEXTAREA"].includes(el.tagName)) {
      if (["submit", "button", "reset"].includes(el.type)) return clean(el.value || el.type);
      const text = el.labels?.length ? el.labels[0].innerText : ""; if (text?.trim()) return clean(text);
      return clean(el.placeholder || el.title || el.name || el.type || "");
    }
    return clean(el.innerText) || clean(el.querySelector("img[alt],svg[aria-label]")?.getAttribute("alt") || el.querySelector("svg title")?.textContent || el.title || "");
  };
  const secret = el => el.type === "password" || /cc-|one-time-code|current-password|new-password/.test(el.autocomplete || "") || /(^|[^a-z])(cvc|cvv|otp|iban|ssn|passcode)([^a-z]|$)|card.?number|password/i.test([el.name, el.id, el.getAttribute("aria-label"), el.placeholder].join(" "));
  const facts = el => {
    const role = roleOf(el) || "text", item = { ref: refOf(el), role, name: nameOf(el) }, form = el.form || el.closest?.("form");
    if (role === "link") item.href = el.href || "";
    if (role === "field") { item.value = secret(el) ? "" : clean(el.isContentEditable ? el.innerText : el.value, 80); if (secret(el)) item.secret = true; item.kind = el.type || "text"; }
    if (role === "menu" && el.options) { item.value = clean(el.selectedOptions[0]?.text, 60); item.options = [...el.options].slice(0, 40).map(o => clean(o.text, 60)); }
    if (["checkbox", "radio", "switch"].includes(role)) item.checked = el.checked ?? el.getAttribute("aria-checked") === "true";
    if (el.getAttribute("aria-expanded")) item.expanded = el.getAttribute("aria-expanded") === "true";
    if (el.tagName === "SUMMARY") item.expanded = !!el.parentElement?.open;
    if (el.disabled || el.getAttribute("aria-disabled") === "true") item.disabled = true;
    if (el.hasAttribute("download")) item.download = true;
    if (form) {
      item.form = (form.method || "get").toLowerCase();
      item.submits = (el.tagName === "BUTTON" && (el.type || "submit") === "submit") || ["submit", "image"].includes(el.type);
      item.private = [...form.elements].some(secret);
    }
    return item;
  };

  const snapshot = most => {
    const items = []; let hidden = 0;
    const walk = el => {
      if (["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "HEAD"].includes(el.tagName)) return;
      const role = roleOf(el), heading = /^H[1-4]$/.test(el.tagName);
      if (role || heading) {
        if (seen(el)) {
          const at = box(el), inView = at.y < innerHeight && at.y + at.h > 0;
          if (items.length < most) items.push(Object.assign(heading && !role ? { role: "heading", name: clean(el.innerText) } : facts(el), { inView }));
          else hidden++;
        }
        if (role && role !== "menu") { if (!el.querySelector("a,button,input,select,textarea")) return; } else if (role) return;
      }
      for (const child of inside(el)) walk(child);
    };
    if (document.body) walk(document.body);
    const dialog = [...document.querySelectorAll("dialog[open],[role=dialog],[role=alertdialog]")].find(seen);
    return { url: location.href, title: document.title, lang: document.documentElement.lang, items: items.filter(i => i.name || i.role === "field"), hidden,
      y: Math.round(scrollY), height: document.documentElement.scrollHeight, view: innerHeight, dialog: dialog ? clean(dialog.innerText, 240) : "", check: blocked() };
  };
  // Tests for people are for people.
  // A page that is only a test. A small check inside a page with something to read does not count.
  const blocked = () => {
    const text = clean(document.body?.innerText, 1600);
    if (/^just a moment/i.test(document.title) || /unusual traffic|verify (that )?you are (a )?human|are you a robot|checking your browser|verification successful\. waiting/i.test(text)) return true;
    return text.length < 700 && !!document.querySelector("iframe[src*=recaptcha i][title*=challenge i],iframe[src*=hcaptcha i],iframe[src*='challenges.cloudflare' i],#challenge-form,form[action*=captcha i],[class*=anomaly-modal]");
  };
  const state = () => ({ url: location.href, title: document.title, changes, quiet: performance.now() - touched, ready: document.readyState, y: Math.round(scrollY),
    focus: document.activeElement && document.activeElement !== document.body ? refOf(document.activeElement) : "", check: blocked() });

  const locate = async (id, text) => {
    let el = id ? find(id) : null;
    if (!el && text) el = seek(text)[0];
    if (!el) return { gone: true };
    const at = box(el);
    if (at.y < 60 || at.y + at.h > innerHeight - 60) { el.scrollIntoView({ block: "center", behavior: "instant" }); await new Promise(r => setTimeout(r, 60)); }
    const now = box(el), x = now.x + Math.min(now.w / 2, 260), y = now.y + Math.min(now.h / 2, 80);
    return Object.assign(facts(el), { x, y, w: now.w, h: now.h, visible: seen(el), hit: covers(el, x, y) });
  };
  const covers = (el, x, y) => { const top = deep(x, y); return !top || el === top || el.contains(top) || top.contains(el) || el.getRootNode().host?.contains(top) ? "" : clean(top.innerText || top.tagName, 60); };
  const deep = (x, y) => { let top = document.elementFromPoint(x, y); while (top?.shadowRoot) { const inner = top.shadowRoot.elementFromPoint(x, y); if (!inner || inner === top) break; top = inner; } return top; };
  const at = (x, y) => { let el = deep(x, y); while (el && !roleOf(el) && el.parentElement) el = el.parentElement; el = el && roleOf(el) ? el : deep(x, y); return el ? Object.assign(facts(el), { x, y }) : { gone: true }; };
  const press = el => {
    const r = el.getBoundingClientRect(), W = viewOf(el), o = { bubbles: true, cancelable: true, composed: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, button: 0, view: W };
    const p = { ...o, pointerId: 1, pointerType: "touch", isPrimary: true };
    for (const [make, name] of [[W.PointerEvent, "pointerover"], [W.PointerEvent, "pointerdown"], [W.MouseEvent, "mousedown"]]) el.dispatchEvent(new make(name, make === W.PointerEvent ? p : o));
    el.focus?.({ preventScroll: true });
    el.dispatchEvent(new W.PointerEvent("pointerup", p)); el.dispatchEvent(new W.MouseEvent("mouseup", o));
    el.click();
  };
  const click = id => { const el = find(id); if (!el) return false; press(el); return true; };
  const put = (el, value) => {
    const W = viewOf(el);
    if (el.isContentEditable) { el.focus(); document.execCommand("selectAll"); document.execCommand("insertText", false, value); return; }
    const proto = el.tagName === "TEXTAREA" ? W.HTMLTextAreaElement.prototype : W.HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, "value").set.call(el, value);
    el.dispatchEvent(new W.InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: value.slice(-1) }));
  };
  // One piece at a time, so what is shown is what the page receives.
  const type = (id, value, last) => {
    const el = find(id); if (!el || secret(el)) return false;
    el.focus({ preventScroll: true }); put(el, value);
    if (last) el.dispatchEvent(new (viewOf(el).Event)("change", { bubbles: true }));
    return (el.isContentEditable ? el.innerText : el.value) === value;
  };
  const key = name => {
    const el = document.activeElement || document.body, W = viewOf(el), o = { key: name, code: name, keyCode: { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38, ArrowLeft: 37, ArrowRight: 39, " ": 32 }[name] || 0, bubbles: true, cancelable: true, composed: true };
    const go = el.dispatchEvent(new W.KeyboardEvent("keydown", o)); el.dispatchEvent(new W.KeyboardEvent("keypress", o)); el.dispatchEvent(new W.KeyboardEvent("keyup", o));
    if (!go) return "handled";
    if (name === "Enter") {
      if (el.form && (el.tagName === "INPUT" || (el.tagName === "TEXTAREA" && el.form.method === "get"))) { const send = [...el.form.elements].find(e => e.type === "submit"); el.form.requestSubmit(send && !send.disabled ? send : undefined); return "sent"; }
      if (["BUTTON", "A", "SUMMARY"].includes(el.tagName)) { press(el); return "pressed"; }
    }
    if (name === "Tab") { const all = [...document.querySelectorAll("a[href],button,input,select,textarea,[tabindex]")].filter(e => seen(e) && e.tabIndex >= 0); all[(all.indexOf(el) + 1) % all.length]?.focus(); return "moved"; }
    if (name === "PageDown") scrollBy({ top: innerHeight * 0.85, behavior: "smooth" });
    if (name === "PageUp") scrollBy({ top: -innerHeight * 0.85, behavior: "smooth" });
    return "pressed";
  };
  const choose = (id, want) => {
    const el = find(id); if (!el?.options) return null;
    const low = want.toLowerCase(), pick = [...el.options].find(o => o.text.trim().toLowerCase() === low || o.value === want) || [...el.options].find(o => o.text.toLowerCase().includes(low));
    if (!pick || pick.disabled) return null;
    el.value = pick.value; el.dispatchEvent(new Event("input", { bubbles: true })); el.dispatchEvent(new Event("change", { bubbles: true }));
    return clean(pick.text);
  };
  const seek = text => {
    const low = text.toLowerCase(), out = [], walk = el => {
      if (["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE"].includes(el.tagName) || out.length > 40) return;
      const name = roleOf(el) ? nameOf(el) : [...el.childNodes].filter(n => n.nodeType === 3).map(n => n.data).join(" ");
      if (name.toLowerCase().includes(low) && seen(el)) { out.push(el); if (roleOf(el)) return; }
      for (const child of inside(el)) walk(child);
    };
    if (document.body) walk(document.body);
    return out.sort((a, b) => !!roleOf(b) - !!roleOf(a));
  };
  const scroll = async (way, id) => {
    const el = id ? find(id) : null; if (el) { el.scrollIntoView({ block: "center", behavior: "smooth" }); return state(); }
    // The part that scrolls is not always the page.
    let part = document.scrollingElement;
    if (part.scrollHeight <= innerHeight + 4) { let e = deep(innerWidth / 2, innerHeight / 2); while (e && !(e.scrollHeight > e.clientHeight + 20 && /auto|scroll/.test(getComputedStyle(e).overflowY))) e = e.parentElement; part = e || part; }
    const step = part.clientHeight * 0.82, from = part.scrollTop;
    const to = way === "top" ? 0 : way === "bottom" ? part.scrollHeight : from + (way === "up" ? -step : step);
    part.scrollTo({ top: to, behavior: "smooth" });
    for (let i = 0; i < 24; i++) { await new Promise(r => setTimeout(r, 40)); if (Math.abs(part.scrollTop - to) < 2) break; }
    return { moved: Math.round(part.scrollTop - from), end: part.scrollTop + part.clientHeight >= part.scrollHeight - 4 };
  };

  // MARK: reading
  const junk = "script,style,noscript,template,nav,footer,aside,form,button,iframe,svg,[aria-hidden=true],[role=navigation],[role=banner],[role=complementary],.navbox,.reflist,.mw-editsection,.noprint,[class*=cookie i],[id*=cookie i],[class*=newsletter i],[class*=share i]";
  const body = () => {
    const long = el => clean(el.innerText, 1e6).length;
    let best = null, most = 0;
    for (const el of document.querySelectorAll("article,main,[role=main],#content,#mw-content-text,.markdown-body,[itemprop=articleBody]")) { const n = long(el); if (n > most) { most = n; best = el; } }
    if (most > 300 && most > long(document.body) * 0.25) return best;
    // Otherwise the box that holds the most running text itself.
    const score = new Map();
    for (const p of document.querySelectorAll("p,li,td,pre,blockquote")) { const n = clean(p.innerText, 1e5).length; if (n < 40) continue; let e = p.parentElement; for (let i = 0; e && i < 3; i++, e = e.parentElement) score.set(e, (score.get(e) || 0) + n / (i + 1)); }
    for (const [el, n] of score) if (n > most * 0.6 && (!best || n > (score.get(best) || 0))) best = el;
    return best || document.body;
  };
  const table = el => [...el.rows].slice(0, 80).map((row, i) => { const line = "| " + [...row.cells].slice(0, 12).map(c => clean(c.innerText, 90).replace(/\|/g, "/")).join(" | ") + " |"; return i === 0 ? line + "\n" + "|" + " --- |".repeat(Math.min(row.cells.length, 12)) : line; }).join("\n");
  const prose = root => {
    const out = [], say = text => { if (text && text !== out[out.length - 1]) out.push(text); };
    const walk = el => {
      if (el.matches?.(junk) && el !== root) return;
      const tag = el.tagName;
      if (/^H[1-6]$/.test(tag)) return say("#".repeat(+tag[1]) + " " + clean(el.innerText, 200));
      if (tag === "TABLE" && el.rows.length > 1 && !el.querySelector("table") && el.rows[0].cells.length > 1) return say(table(el));
      if (tag === "PRE") return say("```\n" + el.innerText.slice(0, 4000) + "\n```");
      if (tag === "IMG") { if (el.alt?.length > 12) say("(Picture: " + clean(el.alt, 200) + ")"); return; }
      if (tag === "MATH" || el.classList?.contains("mwe-math-element")) return say(clean(el.querySelector("annotation")?.textContent || el.innerText, 300));
      if (["P", "LI", "BLOCKQUOTE", "DT", "DD", "FIGCAPTION", "CAPTION"].includes(tag) && !el.querySelector("p,ul,ol,table,pre")) return say((tag === "LI" ? "- " : "") + clean(el.innerText, 4000));
      const own = [...el.childNodes].filter(n => n.nodeType === 3).map(n => n.data).join(" ").trim();
      if (own.length > 30 && !el.querySelector("p,div,ul,ol,table,section,article,h1,h2,h3,pre")) return say(clean(el.innerText, 4000));
      for (const child of inside(el)) walk(child);
    };
    walk(root); return out;
  };
  const meta = (...names) => { for (const n of names) { const v = document.querySelector(`meta[property="${n}"],meta[name="${n}"],meta[itemprop="${n}"]`)?.content; if (v) return clean(v, 300); } return ""; };
  const linked = () => { const out = {}; for (const s of document.querySelectorAll("script[type='application/ld+json']")) { try { const all = [].concat(JSON.parse(s.textContent)).flatMap(o => o["@graph"] || [o]); for (const o of all) { out.date ||= o.datePublished || o.dateCreated; out.changed ||= o.dateModified; out.author ||= [].concat(o.author || []).map(a => a.name || a).filter(a => typeof a === "string").join(", "); out.based ||= typeof o.isBasedOn === "string" ? o.isBasedOn : ""; } } catch {} } return out; };
  const open = () => { let n = 0; for (const d of document.querySelectorAll("details:not([open])")) { d.open = true; n++; } return n; };
  const read = () => {
    open();
    const root = body(), ld = linked(), parts = prose(root);
    const links = [...root.querySelectorAll("a[href^=http]")].filter(a => seen(a) && clean(a.innerText).length > 6).slice(0, 60).map(a => ({ ref: refOf(a), name: clean(a.innerText, 90), href: a.href }));
    const more = [...document.querySelectorAll("a,button")].filter(e => seen(e) && (e.rel === "next" || /^(load|show|read|view|see) more|^next( page)?$|更多|下一頁|下一页|次へ|もっと|suivant|weiter|siguiente|더 보기/i.test(nameOf(e)))).slice(0, 4).map(e => ({ ref: refOf(e), name: nameOf(e) }));
    return { url: location.href, title: clean(meta("og:title") || document.title, 200), site: meta("og:site_name", "application-name") || location.hostname.replace(/^www\./, ""), lang: document.documentElement.lang || "",
      author: ld.author || meta("author", "article:author", "citation_author"), published: ld.date || meta("article:published_time", "date", "citation_publication_date", "citation_date", "dc.date", "datePublished") || document.querySelector("article time[datetime],main time[datetime]")?.dateTime || "",
      changed: ld.changed || meta("article:modified_time", "og:updated_time"), canonical: document.querySelector("link[rel=canonical]")?.href || "", based: ld.based || "", doi: meta("citation_doi", "dc.identifier"),
      parts, links, more, images: root.querySelectorAll("img").length, pdf: document.contentType === "application/pdf" };
  };
  const plain = href => { try { const u = new URL(href); for (const k of ["uddg", "url", "q", "u", "RU"]) { const v = u.searchParams.get(k); if (!v) continue; if (/^https?:/.test(v)) return v; if (k === "u" && v.startsWith("a1")) { const t = atob(v.slice(2).replace(/-/g, "+").replace(/_/g, "/")); if (/^https?:/.test(t)) return t; } } } catch {} return href; };
  // The results on any search page: links that lead away from it, each with the words around it.
  // Some engines count the press on their own address first.
  const passes = (u, a) => /^\/(goto|url|ck|link|rd|l)\b/.test(u.pathname) && !!a.querySelector("h1,h2,h3,[role=heading]");
  const largest = a => {
    const parts = [...a.querySelectorAll("*")].filter(e => [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim().length > 3) && seen(e)).map(e => [parseFloat(getComputedStyle(e).fontSize), e]);
    if (parts.length < 2) return null;
    const top = Math.max(...parts.map(p => p[0])), pick = parts.filter(p => p[0] === top);
    return top > Math.min(...parts.map(p => p[0])) && pick.length === 1 ? pick[0][1] : null;
  };
  // Search pages also link to their own app and company. That answers nothing, unless it is what was asked for.
  const brands = /duckduckgo|duck\.ai|startpage|startmail|spreadprivacy|donttrack/i;
  const promotes = u => {
    if (brands.test(new URLSearchParams(location.search).get("q") || new URLSearchParams(location.search).get("query") || "")) return false;
    return brands.test(u.hostname) || (/^(apps\.apple|itunes\.apple|play\.google|addons\.mozilla|chromewebstore\.google|microsoftedge\.microsoft)\./.test(u.hostname) && brands.test(u.href));
  };
  const results = () => {
    const base = h => h.split(".").slice(-2).join("."), own = base(location.hostname), out = [], had = new Set();
    for (const a of document.querySelectorAll("a[href]")) {
      if (!seen(a) || a.closest("nav,footer,header,[role=navigation]")) continue;
      const href = plain(a.href); let u; try { u = new URL(href); } catch { continue; }
      if (!/^https?:$/.test(u.protocol) || (base(u.hostname) === own && !passes(u, a)) || had.has(u.origin + u.pathname + u.search)) continue;
      if (promotes(u)) continue;
      if (/\/(aclk|y\.js)|ad_domain|adurl|googleadservices/.test(a.href)) continue;
      const head = a.querySelector("h1,h2,h3,h4,[role=heading]") || a.closest("h1,h2,h3,h4,[role=heading]") || largest(a), title = clean((head || a).innerText, 140);
      if (title.length < 4 || (!head && title.length < 18) || /https?:\/\/|^www\.|^[\w.-]+\.\w+( ›|$)/.test(title)) continue;
      // Everything around it that belongs to no other result.
      let block = a; while (block.parentElement && block.parentElement !== document.body && block.parentElement.innerText.length < 900 && ![...block.parentElement.querySelectorAll("a[href]")].some(o => { if (block.contains(o)) return false; try { const v = new URL(plain(o.href)); return base(v.hostname) !== own && v.origin + v.pathname !== u.origin + u.pathname && o.innerText.trim().length > 12; } catch { return false; } })) block = block.parentElement;
      if (/^(ad|ads|sponsored|廣告|广告|広告|광고|annonce|anzeige|anuncio|sponsorisé)\b/im.test(block.innerText.slice(0, 80))) continue;
      had.add(u.origin + u.pathname + u.search);
      out.push({ ref: refOf(a), title, href, host: (base(u.hostname) === own && /([\w-]+\.)+[a-z]{2,}/i.exec(block.innerText.replace(title, ""))?.[0] || u.hostname).replace(/^www\./, ""), text: clean(block.innerText.replace(title, ""), 260), head: !!head });
      if (out.length > 24) break;
    }
    const heads = out.filter(o => o.head); return (heads.length > 3 ? heads : out).slice(0, 10);
  };
  const searchField = () => {
    const all = [...document.querySelectorAll("input,textarea,[role=searchbox],[role=combobox]")].filter(e => seen(e) && !e.disabled && ["text", "search", "textarea", "url", ""].includes(e.type || ""));
    const pick = all.find(e => e.type === "search" || e.getAttribute("role") === "searchbox" || e.closest("[role=search]") || /^(q|query|search|wd|p|text)$/i.test(e.name)) || all[0];
    return pick ? refOf(pick) : "";
  };
  const extract = fields => {
    const rows = [...document.querySelectorAll("table")].filter(t => seen(t) && t.rows.length > 1).slice(0, 4).map(t => ({ caption: clean(t.caption?.innerText), rows: [...t.rows].slice(0, 100).map(r => [...r.cells].slice(0, 14).map(c => clean(c.innerText, 120))) }));
    const pairs = [...document.querySelectorAll("dl")].slice(0, 6).flatMap(d => [...d.querySelectorAll("dt")].map(t => [clean(t.innerText), clean(t.nextElementSibling?.innerText)]));
    const data = []; for (const s of document.querySelectorAll("script[type='application/ld+json']")) { try { data.push(JSON.parse(s.textContent)); } catch {} }
    const named = {}; for (const f of fields) { const hit = seek(f)[0]; if (hit) { const near = hit.nextElementSibling || hit.parentElement; named[f] = clean((hit.tagName === "TH" ? hit.parentElement : near)?.innerText || hit.innerText, 240); } }
    return { tables: rows, pairs, data: JSON.stringify(data).slice(0, 6000), named };
  };
  const mark = passage => {
    const words = passage.replace(/\s+/g, " ").trim(); if (!words) return false;
    for (const size of [90, 48, 24]) { getSelection().removeAllRanges(); if (window.find(words.slice(0, size), false, false, true)) {
      const range = getSelection().getRangeAt(0); let el = range.startContainer.parentElement; el = el.closest("p,li,td,blockquote,h1,h2,h3,dd") || el;
      const css = new CSSStyleSheet(); css.replaceSync("::highlight(vx){background:#e7704e55}"); document.adoptedStyleSheets = [...document.adoptedStyleSheets, css];
      const whole = document.createRange(); whole.selectNodeContents(el); CSS.highlights?.set("vx", new Highlight(whole)); getSelection().removeAllRanges();
      el.scrollIntoView({ block: "center" }); return true; } }
    return false;
  };
  window.vx = { snapshot, state, locate, at, click, type, key, choose, scroll, read, results, searchField, extract, mark, open, seek: t => seek(t).slice(0, 12).map(el => Object.assign(facts(el), { text: clean(el.innerText, 200) })) };
})();
