// SPDX-License-Identifier: LicenseRef-Akroa
// The page's buttons, and moving between pages without loading the frame again.
// No library, nothing loaded from anywhere else. Every listener sits on the document,
// so a pane can be replaced without wiring anything a second time.
(() => {
  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

  // `action` is [label, what it does]: one button in the toast, for taking back what was just done.
  function toast(text, bad = false, action = null) {
    const el = document.createElement("div");
    el.className = "toast" + (bad ? " bad" : "");
    el.textContent = text;
    const leave = () => { el.classList.add("out"); setTimeout(() => el.remove(), 150); };
    if (action) {
      const b = document.createElement("button");
      b.type = "button"; b.textContent = action[0];
      b.addEventListener("click", () => { leave(); action[1](); });
      el.append(b);
    }
    $(".toasts").append(el);
    setTimeout(leave, bad ? 5000 : action ? 7000 : 2600);
  }

  async function call(path, body, method = "POST") {
    let response;
    try {
      response = await fetch(path, {
        method, credentials: "same-origin",
        headers: { "Content-Type": "application/json", "X-Requested-With": "akroa" },
        body: method === "GET" ? undefined : JSON.stringify(body || {}),
      });
    } catch {
      throw new Error("The server did not answer. Check the connection.");
    }
    if (response.status === 401) { location.href = "/login"; throw new Error("Signed out"); }
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error((data.error && data.error.message) || "That did not work.");
    return data;
  }

  async function busy(el, work) {
    el.setAttribute("data-busy", "");
    try { return await work(); }
    catch (e) { toast(e.message, true); throw e; }
    finally { el.removeAttribute("data-busy"); }
  }

  // Answers true or false. With `other`, a second way to say yes, it answers "other" for that one.
  // `plain` is for a yes that removes nothing: its button is not the red one.
  function ask(title, text, yes = "Delete", other = "", plain = false) {
    const dialog = $("dialog.ask"), alt = $("[data-ask-alt]", dialog), go = $("[data-ask-yes]", dialog);
    $("[data-ask-title]", dialog).textContent = title;
    $("[data-ask-text]", dialog).textContent = text;
    go.textContent = yes;
    go.classList.toggle("danger", !plain); go.classList.toggle("primary", plain);
    alt.textContent = other; alt.hidden = !other;
    dialog.returnValue = "";                       // Escape must not repeat the last answer
    dialog.showModal();
    return new Promise((resolve) => dialog.addEventListener("close", () =>
      resolve(dialog.returnValue === "alt" && other ? "other" : dialog.returnValue === "yes"), { once: true }));
  }

  // What a form holds, as the server wants it: a company is a number or null.
  // An empty meaning is left out when something is added, so it never erases one that is there.
  function fields(form, adding = false) {
    const out = Object.fromEntries(new FormData(form));
    if ("company_id" in out) out.company_id = out.company_id ? Number(out.company_id) : null;
    if (adding && "meaning" in out && !out.meaning.trim()) delete out.meaning;
    return out;
  }

  // Takes an answered card off the page. Its size is fixed first, so the stylesheet can close
  // it to nothing and what is below moves up. The timer, not an animation event, removes it,
  // so it also leaves with reduced motion or in a hidden tab.
  function leave(el, then) {
    const box = el.getBoundingClientRect();
    el.style.height = box.height + "px";
    el.style.width = box.width + "px";
    void el.offsetHeight;                          // the fixed size has to be drawn once before it closes
    el.classList.add("leaving");
    setTimeout(() => { el.remove(); if (then) then(); }, 220);
  }

  function bumpReview(by) {
    const badge = $("[data-review-count]");
    if (!badge) return;
    const n = Math.max(0, parseInt(badge.textContent, 10) + by);
    badge.textContent = n;
    badge.hidden = n === 0;
  }

  // The line a point or a search result came from.
  function light(line) {
    $$(".line.lit").forEach((el) => el.classList.remove("lit"));
    if (line && line.classList.contains("line")) line.classList.add("lit");
  }

  // --- moving between pages ---------------------------------------------------
  // A page is fetched whole and only the part that differs is put in place: the open
  // recording, the list, or everything right of the sidebar. The list keeps its search
  // and its scroll position while recordings open beside it.

  const parser = new DOMParser();
  const here = () => location.pathname + location.search;
  let trip = 0, listTrip = 0, shown = here(), timers = [];
  const later = (fn, ms) => timers.push(setTimeout(fn, ms));
  const every = (fn, ms) => timers.push(setInterval(fn, ms));
  const stopTimers = () => { timers.forEach(clearTimeout); timers = []; };
  const visible = (el) => !!el && el !== document.body && document.contains(el) && el.getClientRects().length > 0;

  async function fetchPage(url, options = {}) {
    let response;
    try { response = await fetch(url, { credentials: "same-origin", ...options }); }
    catch { throw new Error("The server did not answer. Check the connection."); }
    if (new URL(response.url).pathname === "/login") {            // signed out: let the server ask again
      location.href = options.method === "POST" ? "/login" : url;
      return null;
    }
    if (!response.ok && response.status !== 404) throw new Error("The server answered with an error.");
    return { doc: parser.parseFromString(await response.text(), "text/html"), at: new URL(response.url) };
  }

  function put(doc, which) {
    const part = (root) => (which === "main" ? $("main", root) : $("#" + which, root));
    const from = part(document), to = part(doc);
    if (!from || !to) return false;
    from.replaceWith(document.adoptNode(to));
    return true;
  }

  function markOpen() {
    $$("#list a.row:not(.hit)").forEach((a) => {
      if (a.pathname === location.pathname) a.setAttribute("aria-current", "true"); else a.removeAttribute("aria-current");
    });
  }

  function settle(doc, which) {
    // The sidebar is brought up to date link by link, so the link under the keyboard stays where it is.
    const now = $$("[data-nav] a", doc);
    $$("[data-nav] a").forEach((a, i) => {
      const b = now[i];
      if (!b) return;
      if (b.hasAttribute("aria-current")) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
      if (a.innerHTML !== b.innerHTML) a.innerHTML = b.innerHTML;
    });
    if (which !== "list") document.title = doc.title;
    if (which === "detail") $("main").className = $("main", doc).className;
    markOpen();
    start();
  }

  function failed(pane, message, retry) {
    const box = document.createElement("div"), h = document.createElement("h2"), p = document.createElement("p"), b = document.createElement("button");
    box.className = "state"; box.setAttribute("role", "alert");
    h.textContent = "This did not load"; p.textContent = message;
    b.type = "button"; b.textContent = "Try again"; b.addEventListener("click", retry);
    box.append(h, p, b);
    pane.replaceChildren(box);
  }

  async function go(href, { push = true, whole = false, keep = false } = {}) {
    const to = new URL(href, location.href), mine = ++trip;
    const split = to.pathname === "/" || to.pathname.startsWith("/recordings/");
    let which = !whole && split && $("#detail") ? "detail" : "main";
    const pane = which === "main" ? $("main") : $("#detail");
    const slow = setTimeout(() => pane.setAttribute("data-loading", ""), 150);
    let got;
    try { got = await fetchPage(to.pathname + to.search); }
    catch (e) { if (mine === trip) failed(pane, e.message, () => go(href, { push, whole: which === "main" })); return; }
    finally { clearTimeout(slow); pane.removeAttribute("data-loading"); }
    if (!got || mine !== trip) return;
    const had = document.activeElement;
    stopTimers();
    if (!put(got.doc, which)) { which = "main"; put(got.doc, "main"); }
    if (push) history.pushState(null, "", got.at.pathname + got.at.search + to.hash);
    shown = here();
    settle(got.doc, which);
    // New content comes in with a short fade. A quiet refresh of the same page does not.
    if (!keep) (which === "main" ? $("main") : $("#detail")).classList.add("swap-in");
    const line = to.hash && document.getElementById(to.hash.slice(1));
    if (line) { line.scrollIntoView({ block: "center" }); light(line); }
    if ((which === "main" && !keep) || !visible(had)) {
      const main = $("main");
      const rest = which === "main" ? main : main.classList.contains("has-open") ? $("#detail") : ($("#list a.row[aria-current]") || $("#list"));
      if (rest) { if (!rest.hasAttribute("tabindex") && !rest.matches("a")) rest.setAttribute("tabindex", "-1"); rest.focus({ preventScroll: true }); }
    }
  }

  const refresh = () => go(location.href, { push: false, whole: !$("#detail"), keep: true });

  function listRequest(q, show, company) {
    const ask = new URLSearchParams();
    if (q) ask.set("q", q);
    if (q || (show && show !== "all")) ask.set("show", show || "all");
    if (company) ask.set("company", company);
    if (q) return ["/search", { method: "POST", body: ask }];
    const rest = ask.toString();
    return ["/" + (rest ? "?" + rest : ""), {}];
  }

  async function loadList(url, options) {
    if (!$("#list")) return;
    const mine = ++listTrip;
    let got;
    try { got = await fetchPage(url, options); } catch (e) { toast(e.message, true); return; }
    if (!got || mine !== listTrip || !$("#list")) return;
    const had = document.activeElement, inList = $("#list").contains(had);
    const again = had && had.matches(".search input") ? ".search input" : ".filter [aria-current]";
    const top = $(".list-body").scrollTop, same = options.quiet;
    stopTimers();
    put(got.doc, "list");
    settle(got.doc, "list");
    if (same) $(".list-body").scrollTop = top;
    if (inList) {
      const el = $(again, $("#list"));
      if (el) { el.focus({ preventScroll: true }); if (el.matches("input")) el.setSelectionRange(el.value.length, el.value.length); }
    }
  }

  // The list as the server last made it, asked for again: after a title, a mode or a status changed.
  function refreshList() {
    const list = $("#list");
    if (!list) return;
    const [url, options] = listRequest(list.dataset.searched ? $(".search input", list).defaultValue : "", list.dataset.show, list.dataset.company);
    loadList(url, { ...options, quiet: true });
  }

  addEventListener("popstate", () => {
    if (here() === shown) { light(location.hash && document.getElementById(location.hash.slice(1))); return; }   // only the line changed
    go(location.href, { push: false });
  });
  addEventListener("hashchange", () => light(location.hash && document.getElementById(location.hash.slice(1))));

  // What starts again each time a pane is put in place: looking for news while something is worked on.
  function start() {
    const rec = $(".rec");
    // The strip's marks carry where they sit as numbers. A page may not carry styles of its own.
    $$("[data-strip-bar] [data-l]").forEach((el) => { el.style.left = el.dataset.l + "%"; el.style.width = el.dataset.w + "%"; });
    const settled = ["done", "failed", "waiting", "unprocessed"];
    if (rec && !settled.includes(rec.dataset.status)) every(async () => {
      try {
        const now = await call(`/web/recordings/${rec.dataset.id}/status`, null, "GET");
        if (now.status !== rec.dataset.status) { refresh(); refreshList(); }
      } catch { stopTimers(); }
    }, 4000);
    const waiting = () => $$("#list [data-status]").filter((row) => !settled.includes(row.dataset.status));
    if (waiting().length) every(async () => {
      for (const row of waiting()) {
        try {
          const now = await call(`/web/recordings/${row.dataset.recording}/status`, null, "GET");
          if (now.status !== row.dataset.status) { refreshList(); return; }
        } catch { return; }
      }
    }, 6000);
  }

  // --- cutting parts out --------------------------------------------------------
  // Two ways in. On the strip: drag across a stretch. In the lines: press the scissors on the
  // first line, then click the last one. Either way nothing is cut before "Cut out" is pressed,
  // and a cut only hides: the sound stays whole and the part can be put back.

  const clock = (ms) => {
    const s = Math.max(0, Math.round(ms / 1000)), h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = String(s % 60).padStart(2, "0");
    return h ? `${h}:${String(m).padStart(2, "0")}:${sec}` : `${m}:${sec}`;
  };
  const span = (ms) => {
    const s = Math.max(1, Math.round(ms / 1000));
    return s < 60 ? `${s} s` : `${Math.floor(s / 60)} min` + (s % 60 ? ` ${s % 60} s` : "");
  };

  async function cutOut(rec, button, body) {
    const base = `/web/recordings/${rec.dataset.id}`, before = $$(".strip-cut", rec).map((b) => b.dataset.cutRestore);
    let data;
    try { data = await busy(button, () => call(`${base}/cuts`, body)); } catch { return; }
    cutClear();
    // Taking it back from the toast is offered when this made one new cut, not when it grew an older one.
    const added = data.cuts.filter((c) => !before.includes(String(c.id)));
    const undo = added.length === 1 && data.cuts.length === before.length + 1
      ? ["Undo", async () => { try { await call(`${base}/cuts/${added[0].id}/restore`); } catch (e) { toast(e.message, true); return; } await refresh(); refreshList(); }]
      : null;
    toast("Cut out", false, undo);
    await refresh(); refreshList();
  }

  let cutFrom = null;                      // the line a cut was started from
  function cutMark(to) {
    const list = cutFrom.closest(".lines"), bar = $("[data-cutbar]", list.parentElement);
    const all = $$(".line:not(.is-cut)", list), a = all.indexOf(cutFrom), b = to ? all.indexOf(to) : a;
    const lo = Math.min(a, b), hi = Math.max(a, b);
    all.forEach((line, i) => {
      line.classList.toggle("in-cut", i >= lo && i <= hi);
      line.classList.toggle("first", i === lo); line.classList.toggle("last", i === hi);
    });
    const n = hi - lo + 1, say = $("[data-cutbar-say]", bar);
    say.replaceChildren();
    const strong = document.createElement("b");
    strong.textContent = n === 1 ? `Line at ${all[lo].dataset.at}` : `${all[lo].dataset.at} to ${all[hi].dataset.at}, ${n} lines`;
    say.append(strong, to ? "" : ". Click the line where the cut should end.");
    bar.hidden = false;
  }
  function cutStart(line) {
    cutClear();
    cutFrom = line;
    line.closest(".lines").classList.add("cutting");
    cutMark(null);
  }
  function cutClear() {
    cutFrom = null;
    $$(".lines.cutting").forEach((l) => l.classList.remove("cutting"));
    $$(".line.in-cut").forEach((l) => l.classList.remove("in-cut", "first", "last"));
    $$("[data-cutbar]").forEach((b) => (b.hidden = true));
    $$("[data-strip]").forEach((s) => stripClear(s.closest(".rec")));
  }
  // While a cut is being marked, a click on any line sets where it ends.
  document.addEventListener("click", (e) => {
    if (!cutFrom || !e.target.closest) return;
    const line = e.target.closest(".lines.cutting .line:not(.is-cut)");
    if (!line || e.target.closest("button")) return;
    e.preventDefault();
    cutMark(line);
  }, true);
  document.addEventListener("keydown", (e) => { if (e.key === "Escape" && cutFrom) { e.preventDefault(); cutClear(); } });

  function stripClear(rec) {
    const strip = rec && $("[data-strip]", rec);
    if (!strip) return;
    $("[data-strip-sel]", strip).hidden = true;
    const say = $("[data-strip-say]", strip);
    if (say.dataset.rest !== undefined) { say.textContent = say.dataset.rest; delete say.dataset.rest; }
  }
  let drag = null;
  const stripAt = (bar, x) => { const box = bar.getBoundingClientRect(); return Math.max(0, Math.min(1, (x - box.left) / box.width)); };
  document.addEventListener("pointerdown", (e) => {
    const bar = e.target.closest && e.target.closest("[data-strip-bar]");
    if (!bar || e.button !== 0 || e.target.closest(".strip-cut")) return;
    const rec = bar.closest(".rec");
    if (!["done", "failed"].includes(rec.dataset.status)) return;
    cutClear();
    drag = { bar, from: stripAt(bar, e.clientX), to: null, x: e.clientX };
    bar.setPointerCapture(e.pointerId);
    e.preventDefault();
  });
  document.addEventListener("pointermove", (e) => {
    if (!drag) return;
    drag.to = stripAt(drag.bar, e.clientX);
    const sel = $("[data-strip-sel]", drag.bar), lo = Math.min(drag.from, drag.to), hi = Math.max(drag.from, drag.to);
    sel.style.left = lo * 100 + "%"; sel.style.width = (hi - lo) * 100 + "%"; sel.hidden = false;
  });
  document.addEventListener("pointerup", (e) => {
    if (!drag) return;
    const { bar, from, x } = drag, to = stripAt(bar, e.clientX), strip = bar.closest("[data-strip]"), rec = bar.closest(".rec");
    drag = null;
    const length = Number(strip.dataset.length), lo = Math.round(Math.min(from, to) * length), hi = Math.round(Math.max(from, to) * length);
    if (Math.abs(e.clientX - x) < 5 || hi - lo < 500) {
      // A click, not a drag: go to what was said there.
      stripClear(rec);
      const lines = $$(".line:not(.is-cut)", rec), at = from * length;
      const secs = (l) => l.dataset.at.split(":").reduce((sum, part) => sum * 60 + Number(part), 0) * 1000;
      const line = lines.filter((l) => secs(l) <= at).pop() || lines[0];
      if (line) { line.scrollIntoView({ block: "center" }); light(line); }
      return;
    }
    const say = $("[data-strip-say]", strip);
    if (say.dataset.rest === undefined) say.dataset.rest = say.textContent;
    say.replaceChildren();
    const strong = document.createElement("b"), go = document.createElement("button"), no = document.createElement("button");
    strong.textContent = `${clock(lo)} to ${clock(hi)}`;
    go.type = no.type = "button"; go.className = "primary"; no.className = "quiet";
    go.textContent = "Cut out"; go.dataset.stripCut = ""; go.dataset.from = lo; go.dataset.to = hi;
    no.textContent = "Cancel"; no.dataset.stripCancel = "";
    say.append(strong, span(hi - lo), go, no);
  });
  document.addEventListener("pointercancel", () => { if (drag) { stripClear(drag.bar.closest(".rec")); drag = null; } });

  // --- reading a long recording ---------------------------------------------------
  // Find in this recording: only the lines that hold the words stay, each with its voice and time.
  // The words are compared without accents, Arabic marks or letter case, and the page's own text
  // is not touched, so a line can still be fixed while a search is on.
  const plain = (s) => s.normalize("NFKD").replace(/[\u0300-\u036f\u064b-\u065f\u0670\u0640]/g, "").toLowerCase();
  document.addEventListener("input", (e) => {
    if (!e.target.matches || !e.target.matches("[data-find]")) return;
    const block = e.target.closest(".block"), list = $(".lines", block), count = $("[data-find-n]", block);
    const words = plain(e.target.value).split(/\s+/).filter(Boolean);
    let n = 0;
    for (const line of $$(".line:not(.is-cut)", list)) {
      const text = plain($("[data-text]", line).textContent + " " + ($("b", line) || {}).textContent);
      const hit = words.length > 0 && words.every((w) => text.includes(w));
      line.classList.toggle("found", hit);
      if (hit) n += 1;
    }
    list.classList.toggle("finding", words.length > 0);
    count.textContent = words.length ? (n ? `${n}` : "none") : "";
  });
  // The time of a found line leads to it among the others: the search ends and the page goes there.
  document.addEventListener("click", (e) => {
    const at = e.target.closest && e.target.closest(".lines.finding a.at");
    if (!at) return;
    const box = $("[data-find]", at.closest(".block"));
    box.value = ""; box.dispatchEvent(new Event("input", { bubbles: true }));
  }, true);
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && e.target.matches && e.target.matches("[data-find]") && e.target.value) {
      e.preventDefault(); e.target.value = ""; e.target.dispatchEvent(new Event("input", { bubbles: true }));
    }
  });

  // The strip stays at the top while the page scrolls, and a mark on it shows where the page is:
  // the time of the first line in view.
  let stripTick = 0;
  function stripHere() {
    stripTick = 0;
    const strip = $("[data-strip]"), mark = strip && $("[data-strip-here]", strip);
    if (!mark) return;
    const edge = strip.getBoundingClientRect().bottom + 6, lines = $$(".lines .line:not([hidden])");
    const first = lines.find((l) => l.getBoundingClientRect().bottom > edge);
    const off = !first || (first === lines[0] && first.getBoundingClientRect().top > edge);
    strip.classList.toggle("stuck", !off);
    if (off) { mark.hidden = true; return; }
    const secs = first.dataset.at.split(":").reduce((sum, part) => sum * 60 + Number(part), 0);
    mark.style.left = Math.min(100, (secs * 1000 * 100) / Number(strip.dataset.length)) + "%";
    mark.hidden = false;
  }
  document.addEventListener("scroll", () => { if (!stripTick) stripTick = requestAnimationFrame(stripHere); }, true);

  // --- run again -----------------------------------------------------------------
  function againKind(form, what) {
    form.dataset.what = what;
    $$("[data-what]", form).forEach((b) => b.setAttribute("aria-checked", String(b.dataset.what === what)));
    $$("[data-for-what]", form).forEach((el) => (el.hidden = !el.dataset.forWhat.split(" ").includes(what)));
  }

  // --- teach this ---------------------------------------------------------------
  // Selecting a word or a name in a line of a Work recording offers to teach it, next to the
  // selection. One small form then says what it is: a word, a person or a company.

  const HINTS = { word: "What it means, in your words", person: "A note about this person, in your words",
                  company: "What it does, who and what belongs to it" };

  function place(el, box) {
    const rec = el.closest(".rec"), frame = rec.getBoundingClientRect();
    el.hidden = false;
    el.style.top = Math.round(box.bottom - frame.top + 6) + "px";
    el.style.left = Math.round(Math.max(0, Math.min(box.left - frame.left, frame.width - el.offsetWidth))) + "px";
  }

  function closeTeach() {
    $$("[data-teach-open], [data-teach-form]").forEach((el) => (el.hidden = true));
  }

  function teachKind(form, kind) {
    form.dataset.kind = kind;
    $$("[data-kind]", form).forEach((b) => b.setAttribute("aria-checked", String(b.dataset.kind === kind)));
    $$("[data-for-kind]", form).forEach((el) => (el.hidden = el.dataset.forKind !== kind));
    form.elements.meaning.placeholder = HINTS[kind];
    form.elements.text.maxLength = kind === "word" ? 40 : 60;
  }

  document.addEventListener("selectionchange", () => {
    const tip = $("[data-teach-open]"), form = $("[data-teach-form]");
    if (!tip || !form.hidden) return;
    const sel = document.getSelection();
    const text = sel.rangeCount && !sel.isCollapsed ? sel.toString().replace(/\s+/g, " ").trim() : "";
    const node = (n) => (n && n.nodeType === 3 ? n.parentElement : n);
    const from = text && node(sel.anchorNode), to = text && node(sel.focusNode);
    const line = from && from.closest("[data-teach] [data-text]");
    if (!line || !to || to.closest("[data-text]") !== line || text.length < 2 || text.length > 60) { tip.hidden = true; return; }
    tip.dataset.text = text;
    place(tip, sel.getRangeAt(0).getBoundingClientRect());
  });

  // Pressing the offer must not take the selection away before the click arrives.
  document.addEventListener("mousedown", (e) => {
    if (e.target.closest && e.target.closest("[data-teach-open]")) e.preventDefault();
  });

  document.addEventListener("keydown", (e) => {
    const form = $("[data-teach-form]");
    if (e.key === "Escape" && form && !form.hidden) { e.preventDefault(); closeTeach(); }
  });

  // --- keys -------------------------------------------------------------------

  document.addEventListener("keydown", (e) => {
    if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return;
    const at = document.activeElement, typing = /INPUT|TEXTAREA|SELECT/.test(at.tagName) || at.isContentEditable;
    const field = $(".search input");
    if (e.key === "/" && field && !typing && visible(field)) { e.preventDefault(); field.focus(); field.select(); return; }
    if (e.key === "Escape" && at === field) { field.blur(); return; }
    // Up and down walk the list. Enter opens, as on any link.
    if ((e.key === "ArrowDown" || e.key === "ArrowUp") && !typing) {
      const list = $("#list");
      if (!visible(list) || !(list.contains(at) || at === document.body || at.matches("main, #detail"))) return;
      const rows = $$("a.row", list);
      if (!rows.length) return;
      let i = rows.indexOf(at);
      if (i < 0) i = rows.findIndex((r) => r.hasAttribute("aria-current"));       // start from the open one
      else i += e.key === "ArrowDown" ? 1 : -1;
      e.preventDefault();
      rows[Math.max(0, Math.min(rows.length - 1, i))].focus();
      return;
    }
    // Fields that save themselves: Enter keeps the change, Escape puts the old text back.
    const own = e.target.closest ? e.target.closest("[data-title], [data-speaker], [data-text]") : null;
    if (!own) return;
    if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); own.blur(); }
    if (e.key === "Escape") {
      if (own.matches("input")) own.value = own.dataset.was; else own.textContent = own.dataset.shown;
      own.blur();
    }
  });

  // --- taking the notes out ---------------------------------------------------
  // A browser lets a page copy or share only right at a click, not after a wait. So the text is
  // asked for when the menu opens, and Copy and Share have it in hand when they are pressed.
  let notesHeld = null;
  function notesText(menu) {
    const url = menu.dataset.export + ".txt" + ($("[data-export-transcript]", menu).checked ? "?transcript=1" : "");
    if (notesHeld && notesHeld.url === url) return notesHeld;
    const held = { url, text: undefined };
    held.ready = fetch(url, { credentials: "same-origin", cache: "no-store" })
      .then((r) => { if (!r.ok || r.redirected) throw new Error("The notes did not load"); return r.text(); })
      .then((text) => (held.text = text));
    held.ready.catch(() => { if (notesHeld === held) notesHeld = null; });
    return (notesHeld = held);
  }
  document.addEventListener("toggle", (e) => {
    const menu = e.target;
    if (!(menu instanceof Element) || !menu.matches("[data-export]") || !menu.open) return;
    $("[data-export-share]", menu).hidden = !navigator.share;
    notesHeld = null;                                           // a line or the title may have been fixed since
    notesText(menu);
  }, true);
  document.addEventListener("keydown", (e) => {
    const menu = e.key === "Escape" && $("details.menu[open]");
    if (menu) { menu.open = false; $("summary", menu).focus(); }
  });

  // --- clicks -----------------------------------------------------------------

  document.addEventListener("click", async (e) => {
    const plain = e.button === 0 && !e.metaKey && !e.ctrlKey && !e.shiftKey && !e.altKey;

    // An open menu closes on a click anywhere else, and after one of its own links.
    $$("details.menu[open]").forEach((m) => { if (!m.contains(e.target) || e.target.closest("a")) m.open = false; });

    // Links inside the app stay inside the frame.
    const a = e.target.closest("a[href]");
    if (a && plain && $("main#main") && !a.target && !a.hasAttribute("download") && !a.hasAttribute("data-native")
        && a.origin === location.origin && !a.pathname.startsWith("/static/")) {
      const samePage = a.pathname === location.pathname && a.search === location.search;
      if (samePage && a.hash) return;                         // a line on this page: the browser scrolls to it
      e.preventDefault();
      if (a.dataset.swap === "list") loadList(a.pathname + a.search, {});
      else go(a.href, { whole: !!a.closest(".side"), push: !samePage });
      return;
    }

    const button = e.target.closest("button");
    if (!button) return;

    // Dark or light. Dark is the look; a choice of light is kept in this browser only.
    if (button.matches("[data-theme-toggle]")) {
      const root = document.documentElement, light = root.dataset.theme !== "light";
      if (light) root.dataset.theme = "light"; else delete root.dataset.theme;
      try { if (light) localStorage.setItem("theme", "light"); else localStorage.removeItem("theme"); } catch {}
      return;
    }

    // Yes and no: one request, then the card leaves.
    if (button.dataset.act) {
      if (button.dataset.confirm && !(await ask(button.dataset.confirm, button.dataset.confirmText || "", button.dataset.confirmYes))) return;
      try { await busy(button, () => call(button.dataset.act)); } catch { return; }
      toast(button.dataset.done || "Done");
      if (location.pathname === "/review") bumpReview(-1);
      const item = button.closest("[data-item]");
      if (item) leave(item, () => { if (button.dataset.then === "refresh" || !$("[data-item]")) refresh(); });
      return;
    }

    // Voices: who a voice is, remembering it, and the answer to a guess.
    if (button.dataset.voice) {
      const row = button.closest("li"), input = $("[data-speaker]", row), rec = button.closest(".rec");
      const kind = button.dataset.voice, me = row.hasAttribute("data-me");
      const name = input.value.replace(/\s+/g, " ").trim() || input.dataset.was;      // what is typed, saved or not
      let body;
      if (kind === "me") body = { me: true, remember: false };
      else if (kind === "yes" || kind === "no") body = { confirm: kind === "yes" };
      else {
        const text = "It will be looked for in your Work recordings and named when it is heard. "
          + "Only remember a voice when that person agrees. You can forget it on the Memory page.";
        if (!(await ask(me ? "Remember your voice?" : `Remember the voice of ${name}?`, text, "Remember", "", true))) return;
        body = me ? { me: true, remember: true }
          : row.dataset.person ? { person_id: Number(row.dataset.person), remember: true } : { name, remember: true };
      }
      let data;
      try { data = await busy(button, () => call(`/web/recordings/${rec.dataset.id}/speakers`, { label: input.dataset.speaker, ...body })); } catch { return; }
      toast(kind === "me" ? "This voice is you"
        : kind === "no" ? "Taken off. It will not be suggested for this voice again"
        : kind === "yes" ? `Named ${data.name}` + (data.remembered ? ". Voice sample kept" : "")
        : me ? "Your voice is remembered" : `The voice of ${data.name} is remembered`);
      refresh(); refreshList();
      return;
    }

    // Removing a company asks what happens to the words that belong to it.
    if (button.dataset.removeCompany) {
      const d = button.dataset, n = Number(d.recordings), w = Number(d.words);
      const text = `Its tags come off ${n === 1 ? "1 recording" : n + " recordings"}. Recordings are not touched.`
        + (w ? ` ${w === 1 ? "1 word belongs" : w + " words belong"} to it: keep ${w === 1 ? "it" : "them"} for all companies, or remove ${w === 1 ? "it" : "them"} too.` : "");
      const answer = await ask(`Remove ${d.name}?`, text, w ? "Remove, keep words" : "Remove", w ? "Remove words too" : "");
      if (!answer) return;
      try { await busy(button, () => call(`/web/companies/${d.removeCompany}/remove`, { words: answer === "other" ? "remove" : "keep" })); } catch { return; }
      toast(`${d.name} is removed`);
      leave(button.closest("[data-item]"), refresh);
      return;
    }

    // Teach this: the offer opens the form where it stands.
    if (button.matches("[data-teach-open]")) {
      const form = $("[data-teach-form]"), box = button.getBoundingClientRect();
      form.reset();
      form.elements.text.value = button.dataset.text || "";
      teachKind(form, "word");
      button.hidden = true;
      place(form, { bottom: box.top - 6, left: box.left });
      form.elements.meaning.focus({ preventScroll: true });
      return;
    }
    if (button.matches("[data-teach-form] [data-kind]")) { teachKind(button.form, button.dataset.kind); return; }
    if (button.matches("[data-teach-close]")) { closeTeach(); return; }
    if (button.matches("[data-offer-close]")) { leave(button.closest(".offer")); return; }

    // Connect page: copy what a box shows, and put the real token in for a minute.
    if (button.matches("[data-copy]")) {
      const text = $("pre", button.closest(".codebox")).textContent;
      try { await navigator.clipboard.writeText(text); toast(text.includes("\u2022") ? "Copied without the token" : "Copied"); }
      catch { toast("Could not copy. Select the text instead.", true); }
      return;
    }
    if (button.matches("[data-show-codes]")) {
      const part = button.closest("[data-codes]"), note = $("[data-codes-note]", part);
      let data;
      try { data = await busy(button, () => call("/web/connect-codes", { for: part.dataset.codes })); } catch { return; }
      const boxes = $$("[data-code]", part).filter((pre) => pre.dataset.code in data.codes);
      const masked = boxes.map((pre) => pre.textContent);
      boxes.forEach((pre) => { pre.textContent = data.codes[pre.dataset.code]; pre.closest(".codebox").classList.add("shown"); });
      button.hidden = true; note.hidden = false;
      later(() => {
        boxes.forEach((pre, i) => { pre.textContent = masked[i]; pre.closest(".codebox").classList.remove("shown"); });
        button.hidden = false; note.hidden = true;
      }, 60000);
      return;
    }

    if (button.matches("[data-storage-sync]")) {
      try { await busy(button, () => call("/web/storage/sync")); } catch { return; }
      toast("The bucket is in step");
      await refresh();
      return;
    }
    if (button.matches("[data-storage-unlink]")) {
      const answer = await ask("Unlink the bucket?", `Copying stops. What is in ${button.dataset.where} can be removed now, or left there, where this server will no longer remove anything.`, "Unlink and remove the copies", "Unlink, leave the copies");
      if (!answer) return;
      try { await busy(button, () => call("/web/storage/unlink", { remove: answer !== "other" })); } catch { return; }
      toast("Unlinked");
      await refresh();
      return;
    }

    // The pairing code is fetched on demand and hidden again after a minute.
    if (button.matches("[data-show-code]")) {
      let data;
      try { data = await busy(button, () => call("/web/pair-code")); } catch { return; }
      const box = button.closest("[data-qr]"), link = $("[data-pair-link]");
      box.replaceChildren();
      box.insertAdjacentHTML("afterbegin", data.svg);
      box.classList.add("shown");
      link.href = data.link; link.hidden = false;
      toast("Code shown for one minute");
      later(() => { box.replaceChildren(button); box.classList.remove("shown"); link.hidden = true; link.removeAttribute("href"); }, 60000);
      return;
    }

    const rec = button.closest(".rec");
    if (!rec) return;
    const base = `/web/recordings/${rec.dataset.id}`;

    // --- cutting parts out ---
    if (button.matches("[data-cut-from]")) {
      // The first press starts a cut at this line. A press on another line sets where it ends,
      // so the whole thing can be done from the keyboard.
      const line = button.closest(".line");
      if (cutFrom && cutFrom !== line && cutFrom.isConnected) cutMark(line); else cutStart(line);
      return;
    }
    if (button.matches("[data-cutbar-cancel]")) { cutClear(); return; }
    if (button.matches("[data-cutbar-go]")) {
      const lines = $$(".line.in-cut", rec);
      if (!lines.length) return;
      const body = { from_line: Number(lines[0].dataset.n), to_line: Number(lines[lines.length - 1].dataset.n) };
      await cutOut(rec, button, body);
      return;
    }
    if (button.matches("[data-strip-cut]")) {
      await cutOut(rec, button, { start_ms: Number(button.dataset.from), end_ms: Number(button.dataset.to) });
      return;
    }
    if (button.matches("[data-strip-cancel]")) { stripClear(rec); return; }
    if (button.matches("[data-cut-restore]")) {
      try { await busy(button, () => call(`${base}/cuts/${button.dataset.cutRestore}/restore`)); } catch { return; }
      toast("Put back");
      await refresh(); refreshList();
      return;
    }
    if (button.matches("[data-cut-show]")) {
      const open = button.getAttribute("aria-expanded") !== "true", id = button.closest(".cutrow").dataset.cut;
      button.setAttribute("aria-expanded", String(open));
      button.textContent = open ? "Hide" : "Show";
      $$(`.line[data-in-cut="${id}"]`, rec).forEach((line) => (line.hidden = !open));
      return;
    }

    // --- run again ---
    if (button.matches("[data-again-form] [data-what]")) {
      againKind(button.closest("form"), button.dataset.what);
      return;
    }

    if (button.matches("[data-mode-switch] button")) {
      if (button.getAttribute("aria-checked") === "true") return;
      const mode = button.dataset.mode, group = button.parentElement;
      const keptOnly = rec.hasAttribute("data-private-kept-only");
      const loss = keptOnly
        ? "Its transcript, its points and what it added to memory are removed. The sound stays, and Claude can no longer read it."
        : "What this recording added to memory is removed, and Claude can no longer read it.";
      if (mode === "private" && !(await ask("Make this Private?", loss, "Make Private"))) return;
      const set = (m) => {
        $$("button", group).forEach((b) => b.setAttribute("aria-checked", String(b.dataset.mode === m)));
        $$("[data-mode-hint] [data-for]", rec).forEach((s) => (s.hidden = s.dataset.for !== m));
      };
      set(mode);
      let now;
      try { now = await call(`${base}/mode`, { mode }); }
      catch (err) { set(mode === "work" ? "private" : "work"); toast(err.message, true); return; }
      toast(mode === "work" ? "Now a Work recording. Its memory is made again." : keptOnly ? "Now Private. Transcript and memory removed." : "Now Private. Removed from memory.");
      const memory = $("[data-memory]", rec);
      if (memory) leave(memory);
      refreshList();
      // Back to Work means its memory is built again: show that it is being worked on.
      if (now.status !== rec.dataset.status) later(refresh, 900);
      return;
    }

    if (button.matches("[data-decide]")) {
      const decision = button.dataset.decide;
      if (decision === "delete") { $("[data-delete]", rec).click(); return; }
      try { await busy(button, () => call(`${base}/decision`, { decision })); } catch { return; }
      toast({ work: "Processing as Work", private: "Kept as Private", transcribe: "Transcribing for your eyes only" }[decision]);
      const box = button.closest("[data-gate]");
      if (box) leave(box);
      later(() => { refresh(); refreshList(); }, 500);
      return;
    }

    if (button.matches("[data-export-copy], [data-export-share]")) {
      const menu = button.closest("[data-export]"), want = notesText(menu);
      if (button.matches("[data-export-copy]")) {
        try {
          if (want.text !== undefined) await navigator.clipboard.writeText(want.text);
          else if (window.ClipboardItem && navigator.clipboard.write) {
            await navigator.clipboard.write([new ClipboardItem({ "text/plain": want.ready.then((text) => new Blob([text], { type: "text/plain" })) })]);
          } else await navigator.clipboard.writeText(await want.ready);
          toast("Copied");
        } catch { toast("Could not copy. Download the file instead.", true); }
      } else {
        try { await navigator.share({ title: $("[data-title]", rec).textContent.trim(), text: want.text !== undefined ? want.text : await want.ready }); }
        catch (err) { if (err.name !== "AbortError") toast("Could not share. Copy the notes instead.", true); return; }
      }
      menu.open = false;
      return;
    }

    if (button.matches("[data-delete]")) {
      if (!(await ask("Delete this recording?", "The sound, the words, the points and anything it added to memory are removed. This cannot be undone."))) return;
      try { await busy(button, () => call(`${base}/delete`)); } catch { return; }
      toast("Deleted");
      await go("/");
      refreshList();
      return;
    }

    if (button.matches("[data-redo]")) {
      try { await busy(button, () => call(`${base}/redo`)); } catch { return; }
      toast("Making the points again");
      later(() => { refresh(); refreshList(); }, 600);
    }
  });

  // --- forms and fields -------------------------------------------------------

  document.addEventListener("submit", async (e) => {
    const form = e.target;
    if (form.matches("[data-again-form]")) {
      e.preventDefault();
      const rec = form.closest(".rec"), what = form.dataset.what, data = new FormData(form), body = { what };
      if (what === "points" && data.get("company")) body.company = data.get("company") === "none" ? "none" : Number(data.get("company"));
      if (what === "transcript") body.language = data.get("language") || "auto";
      if (what !== "points") {
        // A number of people is sent when one is chosen, or when one that was set is taken away.
        const counts = {};
        let touched = false;
        for (const select of $$("select[name^=speakers_]", form)) {
          counts[select.name.slice(9)] = select.value ? Number(select.value) : null;
          if (select.value !== select.dataset.was) touched = true;
        }
        if (touched || (what === "transcript" && Object.keys(counts).length)) body.speakers = counts;
      }
      const hears = what === "transcript" || body.speakers;
      if (hears && !(await ask("Hear it again?", "The sound is transcribed again and the lines are replaced. Fixes you made to lines by hand are lost. Names of voices and your cuts stay.", "Hear it again", "", true))) return;
      const button = $("button[type=submit]", form);
      try { await busy(button, () => call(`/web/recordings/${rec.dataset.id}/again`, body)); } catch { return; }
      form.closest("details").open = false;
      toast(hears ? "Hearing it again" : what === "points" ? "Making the points again" : "Looking for the voices again");
      later(() => { refresh(); refreshList(); }, 600);
      return;
    }
    if (form.matches("[data-busy-form]")) { $("button", form).setAttribute("data-busy", ""); return; }
    if (form.matches("[data-swap=list]")) {                       // search and its filters: only the list changes
      e.preventDefault();
      const data = new FormData(form);
      if (e.submitter && e.submitter.name) data.set(e.submitter.name, e.submitter.value);
      loadList(...listRequest((data.get("q") || "").trim(), data.get("show") || "all", data.get("company") || ""));
      return;
    }
    if (form.matches("[data-add]")) {                             // add a person, a word or a company
      e.preventDefault();
      const which = `form[data-add="${form.dataset.add}"] input`;
      try { await busy($("button[type=submit]", form), () => call(form.dataset.add, fields(form, true))); } catch { return; }
      toast(form.dataset.done || "Added");
      await refresh();
      const field = $(which);
      if (field) field.focus();
      return;
    }
    if (form.matches("[data-storage]")) {                         // link a bucket: the server tries the key first
      e.preventDefault();
      const body = { ...Object.fromEntries(new FormData(form)), sound: form.elements.sound.checked };
      try { await busy(e.submitter || $("button[type=submit]", form), () => call("/web/storage", body)); } catch { return; }
      toast("Linked. The copy is on its way.");
      await refresh();
      return;
    }
    if (form.matches("[data-save]")) {                            // a meaning, a note, a company: saved with its own button
      e.preventDefault();
      const save = $("button[type=submit]", form);
      try { await busy(save, () => call(form.dataset.save, fields(form))); } catch { return; }
      save.disabled = true;
      toast(form.dataset.done || "Saved");
      return;
    }
    if (form.matches("[data-teach-form]")) {                      // teach what was selected
      e.preventDefault();
      const kind = form.dataset.kind || "word", f = fields(form, true), name = f.text.replace(/\s+/g, " ").trim();
      const [path, body] = kind === "word" ? ["/web/words", { word: name, company_id: f.company_id, ...("meaning" in f ? { meaning: f.meaning } : {}) }]
        : kind === "person" ? ["/web/people", { name, note: f.meaning || "" }]
        : ["/web/companies", { name, note: f.meaning || "" }];
      if (!("company_id" in f)) delete body.company_id;
      try { await busy($("button[type=submit]", form), () => call(path, body)); } catch { return; }
      toast(`Taught ${name}`);
      closeTeach();
      refresh();                                                  // the page now offers to make the points again
      return;
    }
    if (form.matches("[data-offer]")) {                           // after a correction: the word that would have told it
      e.preventDefault();
      const word = form.elements.word.value.replace(/\s+/g, " ").trim();
      try { await busy($("button[type=submit]", form), () => call("/web/words", { word, company_id: Number(form.dataset.offer) })); } catch { return; }
      toast(`${word} now belongs to ${form.dataset.name}`);
      refresh();
    }
  });

  // A form that saves with its own button: the button wakes when something was changed.
  document.addEventListener("input", (e) => {
    const form = e.target.closest ? e.target.closest("form[data-save]") : null;
    if (form) $("button[type=submit]", form).disabled = false;
  });

  // After a point was given another company: which word or name would have told it?
  // The owner types it. Nothing is guessed.
  function offerWord(item, id, name) {
    $$(".offer").forEach((el) => el.remove());
    const form = document.createElement("form"), label = document.createElement("span"), field = document.createElement("input");
    const add = document.createElement("button"), no = document.createElement("button");
    form.className = "offer"; form.dataset.offer = id; form.dataset.name = name;
    label.textContent = `Which word or name would have told it was ${name}?`;
    field.name = "word"; field.maxLength = 40; field.required = true; field.dir = "auto"; field.autocomplete = "off";
    field.setAttribute("aria-label", `A word or name that belongs to ${name}`);
    add.type = "submit"; add.textContent = "Add word";
    no.type = "button"; no.className = "quiet"; no.textContent = "Not now"; no.setAttribute("data-offer-close", "");
    form.append(label, field, add, no);
    item.append(form);
  }

  document.addEventListener("change", async (e) => {
    const keep = e.target;

    if (keep.matches("[data-export-transcript]")) {               // with or without the transcript: the links follow
      const menu = keep.closest("[data-export]");
      $$("[data-export-link]", menu).forEach((a) => { a.search = keep.checked ? "?transcript=1" : ""; });
      notesText(menu);
      return;
    }

    if (keep.matches("[data-point-company]")) {                   // one point is about another company
      const item = keep.closest("[data-point]"), id = keep.value ? Number(keep.value) : null;
      try { await call(`/web/points/${item.dataset.point}/company`, { company_id: id }); }
      catch (err) { keep.value = keep.dataset.was; toast(err.message, true); return; }
      const name = keep.selectedOptions[0].textContent;
      keep.dataset.was = keep.value;
      keep.classList.toggle("set", !!id);
      toast(id ? `This point is about ${name}` : "This point is about no company");
      refreshList();
      if (id) offerWord(item, id, name); else $$(".offer", item).forEach((el) => el.remove());
      return;
    }

    if (keep.matches("[data-company-all]")) {                     // all of the recording belongs to one company
      const rec = keep.closest(".rec"), id = keep.value === "none" ? null : Number(keep.value);
      try { await call(`/web/recordings/${rec.dataset.id}/company`, { company_id: id }); }
      catch (err) { toast(err.message, true); refresh(); return; }
      toast(id ? `All of it is about ${keep.selectedOptions[0].textContent}` : "This recording has no company");
      refresh(); refreshList();
      return;
    }

    if (!keep.matches("[data-keep]")) return;
    const rec = keep.closest(".rec");
    try { await call(`/web/recordings/${rec.dataset.id}/keep`, { keep: keep.checked }); }
    catch (err) { keep.checked = !keep.checked; toast(err.message, true); return; }
    const hint = $("[data-keep-hint]", rec);
    if (hint) hint.hidden = keep.checked;
    toast(keep.checked ? "The sound will be kept" : "The sound will be removed on schedule");
  });

  document.addEventListener("focusin", (e) => {
    const own = e.target.closest ? e.target.closest("[data-title], [data-text]") : null;
    if (own) own.dataset.shown = own.textContent;
  });

  // Title, voices and lines save when they are left.
  document.addEventListener("focusout", async (e) => {
    const el = e.target, rec = el.closest ? el.closest(".rec") : null;
    if (!rec || !document.contains(el)) return;
    const base = `/web/recordings/${rec.dataset.id}`;

    if (el.matches("[data-title]")) {
      const was = (el.dataset.shown || "").trim(), now = el.textContent.replace(/\s+/g, " ").trim();
      if (!now || now === was) { el.textContent = was; return; }
      try { await call(`${base}/title`, { title: now }); el.textContent = now; toast("Title saved"); refreshList(); }
      catch (err) { el.textContent = was; toast(err.message, true); }
      return;
    }

    if (el.matches("[data-speaker]")) {                           // a new name shows on every line at once
      // A new name changes what its row offers, so the list is drawn again, but only
      // once the keyboard has left the list: naming three voices in a row keeps its place.
      const list = el.closest(".voices"), staying = !!e.relatedTarget && list.contains(e.relatedTarget);
      const name = el.value.replace(/\s+/g, " ").trim();
      if (name === el.dataset.was) { if (!staying && "stale" in list.dataset) refresh(); return; }
      try {
        const data = await call(`${base}/speakers`, { label: el.dataset.speaker, name });
        el.value = el.dataset.was = data.name;
        // One person heard on both sides of a call has two labels and one name.
        (data.labels || [el.dataset.speaker]).forEach((label) =>
          $$(`.said b[data-label="${CSS.escape(label)}"]`, rec).forEach((b) => (b.textContent = data.name)));
        toast(data.sample_removed ? `Now called ${data.name}. The voice sample from this recording is removed` : `Now called ${data.name}`);
        if (staying) list.dataset.stale = ""; else refresh();
      } catch (err) { el.value = el.dataset.was; toast(err.message, true); }
      return;
    }

    if (el.matches("[data-text]")) {
      const shown = el.dataset.shown || "", text = el.textContent.replace(/\s+/g, " ").trim();
      if (!text || text === shown.trim()) { el.textContent = shown; return; }
      const line = el.closest("[data-line]");
      try {
        const data = await call(`/web/lines/${line.dataset.line}`, { text });
        el.textContent = data.text; el.dataset.was = data.text;
        line.classList.remove("failed");
        $(".edited", line).hidden = !data.edited;
        el.classList.add("saved");
        setTimeout(() => el.classList.remove("saved"), 900);
        toast(data.words ? `Saved. ${data.words} new ${data.words === 1 ? "word" : "words"} to review` : "Line saved");
      } catch (err) { el.textContent = shown; toast(err.message, true); }
    }
  });

  markOpen();
  start();
  light(location.hash && document.getElementById(location.hash.slice(1)));
})();
