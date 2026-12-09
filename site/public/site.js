// snuffle.ai's home page. One cat lives on it, as in the app. It sits on the page near what you are reading (a screen,
// a headline's word, a card) and rides it while it scrolls; once the page stops it is on screen, hopping over at most
// once. It plays each seat's mood, naps when left alone, comes out for the refresh demo, pounces on the laser dot, and
// at the end tosses you the download badges. Never more than one cat.
// Without script the hero keeps its drawn cat; with reduced motion the cat moves without hopping.
//
// State, in one place:
//   place   where it is or is going: {seat}, {point} (a spot in the page) or {edge: true} (peeking up from the window's
//           bottom, only where no seat shows at all, the footer's included)
//   flight  the hop in progress: from a fixed point on screen to a place, re-aimed every frame so scrolling during a
//           hop still lands on the seat
//   pin     a seat picked by pointing, tapping or the moods tour; it holds until the page scrolls on or it leaves
//   mood    what the place says to do (look, sniff, read, nap…); act: a short overlay (blink, purr, hop)
// A seated cat is drawn in page coordinates (position: absolute), so it scrolls with the page on the compositor; at the
// edge and in flight it is drawn in window coordinates (position: fixed).
(function () {
  document.addEventListener("click", function (e) {
    var link = e.target.closest("[data-lang]");
    if (link) try { localStorage.setItem("lang", link.dataset.lang); } catch (_) {}
  });

  var still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  var rtl = document.documentElement.dir === "rtl";
  var $ = function (selector, root) { return (root || document).querySelector(selector); };
  var $$ = function (selector, root) { return [].slice.call((root || document).querySelectorAll(selector)); };
  var clamp = function (value, low, high) { return Math.max(low, Math.min(high, value)); };
  var later = function (ms, fn) { return setTimeout(fn, ms); };
  var now = function () { return performance.now(); };

  // 问问's answers become tabs on phones.
  var tabs = $$("[role=tab]"), answers = $(".answers");
  tabs.forEach(function (tab, i) {
    tab.addEventListener("click", function () {
      answers.dataset.on = i;
      tabs.forEach(function (other, j) { other.setAttribute("aria-selected", i === j); });
      decide();
    });
  });

  var template = $("#cat");
  if (!template) return;

  // ---------------------------------------------------------------------------------------------------------------
  // Seats. Each kind gives, from its element's box (window coordinates): x and y (the edge the paws hold), s (the
  // cat's width there), the edge's colour (the paws' outline) and what the cat does there. Seats of one kind side by
  // side form a line; the cat takes the line's first unless pointed at another.

  var S = 120; // the cat's drawn width; each place scales it
  var side = function (r, f) { return rtl ? r.right - r.width * f : r.left + r.width * f; };
  // A headline's highlighted word: the cat sits on the headline's top line (a lower line has text over it), on the
  // tall character there nearest the word, its paws on the character's ink rather than a comma, a gap or the empty
  // top of the line box. Where that ink is, relative to the line, is measured once per layout.
  var tall = /[\p{Lu}\p{Lo}\p{N}bdfhklt]/u, spots = new Map(), pen = document.createElement("canvas").getContext("2d");
  function spot(line, box, want) {
    var key = Math.round(want - box.left), cached = spots.get(line);
    if (cached && cached.key === key) return cached;
    var range = document.createRange(), walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT), node, found = null, glyph = "", far = Infinity, firstTop = null;
    while ((node = walker.nextNode())) for (var i = 0; i < node.data.length; i++) {
      if (!tall.test(node.data[i])) continue;
      range.setStart(node, i); range.setEnd(node, i + 1);
      var b = range.getBoundingClientRect();
      if (!b.width) continue;
      if (firstTop === null) firstTop = b.top;
      if (b.top > firstTop + b.height * 0.5) break; // past the first line the span wraps onto
      var d = Math.abs(b.left + b.width / 2 - want);
      if (d < far) { far = d; found = b; glyph = node.data[i]; }
    }
    if (found === null) return { key: key, dx: box.width / 2, dy: 0 };
    // the text box's top is the font's ascent above the baseline; the ink starts this far below it
    var style = getComputedStyle(line);
    pen.font = style.fontWeight + " " + style.fontSize + " " + style.fontFamily;
    var m = pen.measureText(glyph);
    cached = { key: key, dx: found.left + found.width / 2 - box.left, dy: found.top - box.top + Math.max(0, m.fontBoundingBoxAscent - m.actualBoundingBoxAscent) };
    spots.set(line, cached);
    return cached;
  }
  function markSeat(el, r) {
    var size = parseFloat(getComputedStyle(el).fontSize);
    var first = el.closest(".display").querySelector("span"), box = first.getBoundingClientRect(), s = clamp(size * 0.85, 56, 104);
    var at = spot(first, box, r.left + r.width / 2), onMark = el.closest("span") === first;
    return { x: clamp(box.left + at.dx, box.left + s * 0.4, box.right - s * 0.4), y: box.top + at.dy - s * 0.04, s: s,
      outline: onMark ? (el.closest(".yellow") ? "var(--card)" : "var(--yellow)") : el.closest(".ink") ? "var(--yellow)" : "var(--ink)", mood: "jump", then: "look" };
  }
  var kinds = [
    [".stage .phone", "hero", function (el, r) { return { x: side(r, 0.68), y: r.top, s: r.width * 0.42, outline: "var(--bezel)", mood: "look" }; }],
    [".data .display mark", "mark", markSeat],
    [".group", "card", function (el, r) { return { x: side(r, 0.8), y: r.top, s: clamp(r.width * 0.26, 60, 84), outline: "var(--ink)", mood: "sniff", then: "look" }; }],
    [".group-shot .phone", "shot", function (el, r) { return { x: side(r, 0.7), y: r.top, s: clamp(r.width * 0.34, 60, 88), outline: "var(--bezel)", mood: "look" }; }],
    [".ask .display mark", "mark", markSeat],
    [".bubble", "bubble", function (el, r) { return { x: side(r, 0.8), y: r.top + 4, s: 66, outline: "var(--yellow)", mood: "read" }; }],
    [".answer .phone", "answer", function (el, r) { return { x: side(r, 0.3), y: r.top, s: clamp(r.width * 0.3, 56, 80), outline: "var(--bezel)", mood: "look" }; }],
    [".skills li", "skill", function (el, r) { return { x: side(r, 0.75), y: r.top, s: clamp(r.width * 0.36, 56, 72), outline: "var(--yellow)", mood: "look" }; }],
    [".cat .display mark", "mark", markSeat],
    [".demo .phone", "demo", function (el) {
      var push = $(".push", el), pr = push.getBoundingClientRect(), w = push.offsetWidth || pr.width;
      return {
        x: pr.left + pr.width / 2,
        y: pr.top + (pr.height - w) / 2,
        s: w,
        outline: "var(--paper)",
        mood: demoMoodForState(),
        behind: true,
        round: true,
      };
    }],
    [".mood", "mood", function (el, r) { return { x: r.left + r.width / 2, y: r.top, s: clamp(r.width * 0.6, 60, 96), outline: "var(--ink)", mood: el.dataset.mood }; }],
    [".fact", "fact", function (el, r) {
      // in the gap between the big word and the note (one column on narrow screens: past the word)
      return { x: side(r, r.width < 700 ? 0.8 : 0.45), y: r.top, s: clamp(innerWidth * 0.09, 70, 110), outline: "var(--paper)", mood: el === el.parentNode.firstElementChild ? "nap" : "look" };
    }],
    [".privacy .display, .faq .display", "title", markSeat],
    [".qa details", "faq", function (el, r) { return { x: rtl ? r.left + 70 : r.right - 70, y: r.top, s: 64, outline: "var(--ink)", mood: "read" }; }],
    [".final .display mark", "final", markSeat],
    [".foot", "foot", function (el, r) {
      var s = clamp(innerWidth * 0.21, 150, 300), x = Math.min(r.width * 0.77, r.width - s / 2 - 8);
      return { x: rtl ? r.right - x : r.left + x, y: r.top, s: s, outline: "var(--yellow)", mood: "look" };
    }],
  ];
  var seats = [];
  kinds.forEach(function (kind) { $$(kind[0]).forEach(function (el) { seats.push({ el: el, kind: kind[1], place: kind[2], dark: !!el.closest(".ink") }); }); });
  seats.sort(function (a, b) { return a.el.compareDocumentPosition(b.el) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1; });
  var seatOf = function (el) { return seats.find(function (seat) { return seat.el === el; }); };
  var footSeat = seatOf($(".foot")), finalSeat = seats.find(function (seat) { return seat.kind === "final"; });

  // The window's bottom edge, at the side; dark over the ink sections.
  function edge() {
    var s = innerWidth < 640 ? 58 : 74, x = innerWidth - Math.max(16, Math.min(64, innerWidth * 0.05)) - s / 2;
    var under = document.elementFromPoint(rtl ? innerWidth - x : x, innerHeight - 24);
    var darkHere = !!(under && under.closest(".ink, .trust, .foot"));
    return { x: rtl ? innerWidth - x : x, y: innerHeight - s * 0.06, s: s, outline: darkHere ? "var(--yellow)" : "var(--ink)", dark: darkHere, mood: "look", fixed: true };
  }

  // Where a place is now, in window coordinates; null when it is not laid out (an inactive tab).
  function where(place) {
    if (place.edge) return edge();
    if (place.point) return { x: place.point.x - scrollX, y: place.point.y - scrollY, s: place.point.s, outline: "var(--ink)", mood: "happy" };
    var r = place.seat.el.getBoundingClientRect();
    if (!r.width && !r.height) return null;
    var p = place.seat.place(place.seat.el, r);
    p.dark = place.seat.dark;
    return p;
  }
  // Whether the whole cat would be on screen there, `margin` (a share of the window's height) clear of its top and
  // bottom: a seat to move to needs a wide margin, the seat it is on a narrow one, so it leaves before it is cut off.
  function shows(p, margin) {
    var m = innerHeight * (margin || 0);
    return !!p && p.y - p.s * 0.62 >= 4 + m && p.y <= innerHeight - 4 - m && p.x - p.s * 0.42 >= 0 && p.x + p.s * 0.42 <= innerWidth;
  }
  var NEAR = 0.1, KEEP = 0.04;
  var same = function (a, b) { return !!a && !!b && (a.seat ? a.seat === b.seat : a.edge ? !!b.edge : a === b); };

  // ---------------------------------------------------------------------------------------------------------------
  // Drawing: two layers (head, paws) moved together.

  var parts = template.content.cloneNode(true).children;
  var head = parts[0], front = parts[1], layers = [head, front], face = $(".cat-head", head);
  var place = null, flight = null, pin = null;
  var mood = "look", act = null, actTimer;

  function draw(p, fixed, sy) {
    var k = p.s / S, x = p.x - S / 2, y = p.y;
    if (!fixed) { x += scrollX; y += scrollY; }
    var transform = "translate(" + x.toFixed(1) + "px," + y.toFixed(1) + "px) scale(" + k.toFixed(3) + "," + (k * (sy || 1)).toFixed(3) + ")";
    layers.forEach(function (layer) { layer.style.position = fixed ? "fixed" : "absolute"; layer.style.transform = transform; });
    head.style.opacity = front.style.opacity = "";
    drawn = { x: p.x, y: p.y, s: p.s };
  }
  var drawn = null; // where the cat was last drawn, in window coordinates at that moment
  function dress(p) {
    head.classList.toggle("dark", !!p.dark);
    head.classList.toggle("behind", !!p.behind);
    head.classList.toggle("edge", !!p.fixed);
    front.classList.toggle("edge", !!p.fixed);
    front.classList.toggle("round", !!p.round);
    front.style.setProperty("--outline", p.outline || "var(--ink)");
  }
  function setMood(next) { mood = next; head.dataset.mood = front.dataset.mood = next; }
  function play(name, ms) {
    clearTimeout(actTimer);
    act = name; head.dataset.act = name;
    actTimer = later(ms, function () { act = null; delete head.dataset.act; });
  }
  // Where the cat is on screen right now (window coordinates), or null if it is off screen.
  function seen() {
    if (!drawn) return null;
    var p = flight ? drawn : place && where(place);
    return p && p.y > -p.s * 0.2 && p.y - p.s * 0.6 < innerHeight && p.x > -p.s && p.x < innerWidth + p.s ? { x: p.x, y: p.y, s: p.s } : null;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Hops. From where the cat is on screen: crouch, an arc (never above the top of the window), a squash on landing,
  // re-aimed at the place every frame. A cat that is off screen comes up at the new place instead.

  function go(next, then) {
    if (same(place, next) && !flight) { refresh(); return then && then(); }
    var to = where(next);
    if (!to) return;
    var from = seen();
    if (from) from.y = clamp(from.y, from.s * 0.62 + 4, innerHeight - 4); // take off from inside the window
    place = next;
    dress(to);
    if (from) setMood("look");
    flight = { from: from, start: now(), then: then };
    if (still) return land();
    var dx = to.x - (from ? from.x : to.x), dy = to.y - (from ? from.y : to.y), distance = Math.hypot(dx, dy);
    flight.duration = from ? clamp(420 + distance * 0.3, 460, 820) : 420;
    flight.lift = from ? clamp(distance * 0.3, 40, 200) : 0;
    if (from) look(dx, dy);
    head.classList.add("flying"); front.classList.add("flying");
    requestAnimationFrame(frame);
  }
  function frame() {
    if (!flight) return;
    var to = where(place);
    if (!to) { flight = null; return decide(); }
    dress(to);
    var t = clamp((now() - flight.start) / flight.duration, 0, 1), from = flight.from;
    if (!from) { // come up from behind the edge
      var e = 1 - Math.pow(1 - t, 3);
      draw({ x: to.x, y: to.y + to.s * 0.5 * (1 - e), s: to.s }, true, 1);
      head.style.opacity = front.style.opacity = Math.min(1, t * 2.5).toFixed(2);
    } else {
      // 0–0.15 crouch, 0.15–0.9 the arc, 0.9–1 the landing squash
      var u = clamp((t - 0.15) / 0.75, 0, 1), eased = u < 0.5 ? 2 * u * u : 1 - Math.pow(-2 * u + 2, 2) / 2;
      var top = Math.min(from.y, to.y), lift = Math.max(0, Math.min(flight.lift, top - to.s * 0.62 - 8));
      var p = { x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased - lift * 4 * eased * (1 - eased), s: from.s + (to.s - from.s) * eased };
      var squash = t < 0.15 ? 1 - 0.2 * Math.sin(t / 0.15 * Math.PI) : t > 0.9 ? 1 - 0.16 * Math.sin((t - 0.9) / 0.1 * Math.PI) : 1 + 0.08 * Math.sin(u * Math.PI);
      draw(p, true, squash);
    }
    if (t < 1) requestAnimationFrame(frame); else land();
  }
  function land() {
    var then = flight && flight.then;
    flight = null;
    head.classList.remove("flying"); front.classList.remove("flying");
    refresh();
    var p = where(place);
    if (!p) return decide();
    if (place.seat && place.seat.kind === "demo") demoLanded();
    else if (!place.point) {
      setMood(p.mood);
      if (p.then && !still) later(1200, function () { if (!flight && mood === p.mood && place.seat && where(place) && where(place).then === p.then) setMood(p.then); });
    }
    if (place.seat && place.seat.kind === "mood") later(1300, tour);
    if (place.seat === finalSeat) toss();
    if (then) then();
    later(80, function () { decide(); });
  }
  // Redraw where it sits (after layout changes); seats are drawn in page coordinates, the edge in window coordinates.
  function refresh() {
    if (flight || !place) return;
    var p = where(place);
    if (!p) return;
    dress(p);
    draw(p, !!p.fixed);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Choosing the place. The cat sits on the page and rides it while it scrolls. It moves at most once per stop:
  //  - scrolling: it stays on its seat; if the seat is about to leave and the page moves slowly, it hops straight to
  //    the seat that will be nearest the reading line (45% down the window) when it lands; moving fast, it rides off
  //    and waits for the stop
  //  - stopped: it stays while its seat sits clear of the window's top and bottom tenths; otherwise it hops to the
  //    seat nearest the reading line, coming up there if it had ridden off screen
  // With no seat clear of the edges, it climbs onto the footer once that shows (as where the hero's link lands, on the
  // join steps just short of the bottom); only where no seat shows at all does it peek up from the window's bottom
  // edge. A pinned seat wins while it shows and the page has not scrolled half a window. At the bottom of the page:
  // the closing headline (to toss the badges), then the footer.

  var lastScroll = 0, velocity = 0, lastY = scrollY, settleTimer, SETTLE = 200, SLOW = 1200;
  var scrolling = function () { return now() - lastScroll < SETTLE; };
  function best(margin) {
    // a page scrolling down carries seats up: aim for one that will be on the line half a second from now
    var line = innerHeight * clamp(0.45 + (scrolling() ? velocity * 0.5 / innerHeight : 0), 0.2, 0.8), top = null, score = Infinity, prev = null;
    seats.forEach(function (seat) {
      if (seat.kind === "foot") return;
      var p = where({ seat: seat });
      if (!p) return;
      var rest = prev && prev.kind === seat.kind && Math.abs(prev.y - p.y) < 40; // the rest of a line
      prev = { kind: seat.kind, y: p.y };
      if (rest || !shows(p, margin)) return;
      var d = Math.abs(p.y - line);
      if (d < score) { score = d; top = seat; }
    });
    return top && { seat: top };
  }
  function decide() {
    if (!drawn || chasing || touring) return;
    var cur = place && place.seat && where(place);
    var curShows = place && (place.seat ? shows(cur, KEEP) : true);
    if (flight && (curShows || place.edge)) return;
    if (pin) {
      if (shows(where({ seat: pin.seat }), KEEP) && Math.abs(scrollY - pin.y) < innerHeight * 0.5) return same(place, pin) || go(pin);
      pin = null;
    }
    var bottom = innerHeight + scrollY >= document.documentElement.scrollHeight - 4;
    if (bottom) {
      var target = !tossed && finalSeat && shows(where({ seat: finalSeat })) ? finalSeat : footSeat;
      if (!same(place, { seat: target })) go({ seat: target });
      return;
    }
    if (place && place.point) return;
    if (scrolling()) {
      if ((place && place.edge) || curShows || Math.abs(velocity) > SLOW) return;
      var next = best(NEAR) || best(0);
      return next && next.seat !== place.seat && go({ seat: next.seat });
    }
    // Stopped: a seat clear of the window's edges is fine; one squeezed against them gives way to a seat clear of
    // them, or, with none, to any seat the whole cat shows on.
    if (place && place.seat && curShows) return;
    var top = best(NEAR) || (place && place.seat && shows(cur, 0) ? null : best(0));
    if (top) return go({ seat: top.seat });
    if (footSeat && shows(where({ seat: footSeat }))) return same(place, { seat: footSeat }) || go({ seat: footSeat });
    if (!place || !(place.edge || (place.seat && shows(cur, 0)))) go({ edge: true });
  }
  var queued = false;
  function soon() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(function () { queued = false; decide(); if (place && place.edge && !flight) refresh(); });
  }
  addEventListener("scroll", function () {
    var t = now(), dt = Math.max(1, t - lastScroll);
    velocity = dt > 200 ? 0 : velocity * 0.6 + (scrollY - lastY) / dt * 1000 * 0.4;
    lastY = scrollY; lastScroll = t;
    if (touring) { touring = false; pin = null; } // scrolling ends the moods tour at once
    soon();
    clearTimeout(settleTimer);
    settleTimer = later(SETTLE, function () { velocity = 0; decide(); });
  }, { passive: true });
  addEventListener("resize", function () { spots.clear(); refresh(); decide(); });
  new ResizeObserver(function () { spots.clear(); refresh(); soon(); }).observe(document.body);
  if (document.fonts) document.fonts.ready.then(function () { spots.clear(); refresh(); });

  function choose(seat, then) {
    pin = { seat: seat, y: scrollY };
    touring = false;
    go({ seat: seat }, then);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Life: eyes follow the pointer (or look where it hops); blinks, glances and sniffs while it sits; a nap after 16 s
  // without input; a pat makes it purr.

  var pointer = null, moved = 0, lookFrame, chasing = false;
  function look(dx, dy) {
    var d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 160);
    face.style.setProperty("--lx", (dx / d * 4 * k).toFixed(2) + "px");
    face.style.setProperty("--ly", (dy / d * 3.5 * k).toFixed(2) + "px");
  }
  function follow() {
    lookFrame = 0;
    if (!pointer || flight) return;
    var r = face.getBoundingClientRect();
    look(pointer.x - r.left - r.width / 2, pointer.y - r.top - r.height * 0.62);
  }

  var napTimer, wakeTimer;
  function wake() {
    clearTimeout(napTimer);
    var napping = place && place.seat && (place.seat.kind === "fact" || place.seat.kind === "mood") && where(place).mood === "nap";
    if (mood === "nap" && !napping) setMood(place && where(place) ? where(place).mood : "look");
    if (napping && mood === "nap" && pointer) {
      var r = face.getBoundingClientRect();
      if (Math.hypot(pointer.x - r.left - r.width / 2, pointer.y - r.top - r.height / 2) < 150) {
        setMood("look");
        clearTimeout(wakeTimer);
        wakeTimer = later(2600, function () { if (place && place.seat && where(place) && where(place).mood === "nap" && mood === "look") setMood("nap"); });
      }
    }
    napTimer = later(16000, function () {
      if (!flight && !chasing && place && !(place.seat && place.seat.kind === "demo") && mood !== "purr") setMood("nap");
    });
  }
  ["scroll", "keydown", "pointerdown"].forEach(function (type) { addEventListener(type, wake, { passive: true }); });

  if (!still) (function idle() {
    later(3200 + Math.random() * 3200, function () {
      if (!flight && !act && mood !== "nap" && mood !== "duck" && mood !== "rest" && mood !== "sniff") {
        var roll = Math.random();
        if (roll < 0.55) play("blink", 180);
        else if (roll < 0.85 && now() - moved > 2500) { look(Math.random() * 2 - 1, Math.random() * 1.4 - 0.4); play("glance", 1300); }
        else if (mood === "look") play("sniff", 1200);
      }
      idle();
    });
  })();

  face.addEventListener("click", function () {
    if (mood === "duck" || mood === "rest") return;
    if (mood === "nap") setMood("look");
    play("purr", 1700);
  });

  // Pointing (a mouse that really moves, not the page scrolling under it) at a data card, an answer, a skill or a mood
  // brings the cat over after a moment.
  var hoverTimer, hovered = null;
  var areas = [[".group", function (el) { return el; }], [".answer", function (el) { return $(".bubble", el); }], [".skills li", function (el) { return el; }], [".demo", function (el) { return $(".phone", el); }], [".mood", function (el) { return el; }]];
  addEventListener("pointermove", function (e) {
    pointer = { x: e.clientX, y: e.clientY };
    moved = now();
    wake();
    if (!still && !lookFrame) lookFrame = requestAnimationFrame(follow);
    if (e.pointerType !== "mouse" || (!e.movementX && !e.movementY) || now() - lastScroll < 400) return;
    var seat = null;
    areas.some(function (area) { var el = e.target.closest && e.target.closest(area[0]); return el && (seat = seatOf(area[1](el))); });
    if (seat === hovered) return;
    hovered = seat;
    clearTimeout(hoverTimer);
    if (seat && !(place && place.seat === seat)) hoverTimer = later(180, function () { if (hovered === seat && shows(where({ seat: seat }))) choose(seat); });
  }, { passive: true });

  $$(".mood").forEach(function (button) {
    button.addEventListener("click", function () {
      var seat = seatOf(button);
      choose(seat, function () { setMood(button.dataset.mood); play(button.dataset.mood === "jump" ? "hop" : "blink", 300); });
    });
  });
  $$(".qa details").forEach(function (details) {
    details.addEventListener("toggle", function () { if (details.open) later(30, function () { choose(seatOf(details)); }); });
  });

  // The moods, the first time the cat sits on them: it hops along the line playing each, while the page stays still.
  var touring = false, toured = false;
  function tour() {
    if (toured || still || !place || !place.seat || place.seat.kind !== "mood") return;
    toured = touring = true;
    var cards = $$(".mood"), i = cards.indexOf(place.seat.el);
    (function next() {
      i++;
      var seat = cards[i] && seatOf(cards[i]);
      if (!touring || !seat || now() - lastScroll < 800 || !shows(where({ seat: seat }))) { touring = false; return decide(); }
      pin = { seat: seat, y: scrollY };
      go({ seat: seat }, function () { later(1400, next); });
    })();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The refresh demo: mirrors the real iOS refresh sequence (AppModel + RefreshButton + RefreshLift + Odometer +
  // Highlighter + DeltaChip + ToDoCard). Holding the button puts a laser dot under the finger for the cat to pounce.

  var demo = $(".demo"), demoApp = demo && $(".demo-app", demo), demoSeat = demo && seatOf($(".phone", demo));
  var demoTimers = [], demoRunId = 0, ran = false, demoPhase = "rest";
  var atDemo = function () { return !flight && place && place.seat === demoSeat; };
  function demoMoodForState() {
    if (demoPhase === "rest") return "rest";
    if (demoPhase === "sniff") return "sniff";
    if (demoPhase === "found") return "happy";
    if (demoPhase === "settled") return "look";
    if (demoPhase === "play") return "look";
    return "happy";
  }
  function demoMood() {
    if (!atDemo()) return;
    setMood(demoMoodForState());
  }
  function demoAfter(ms, fn) {
    var id = demoRunId;
    var t = later(ms, function () { if (demoRunId === id) fn(); });
    demoTimers.push(t);
    return t;
  }
  function clearDemoTimers() {
    demoRunId++;
    demoTimers.forEach(clearTimeout);
    demoTimers = [];
  }

  // Odometer: mirrors Odometer.swift — only changed digits roll forward (wrapping past 9), rightmost fastest.
  var fmtNum = function (n) { return Math.round(n).toLocaleString("en-US"); };
  var fmtMoney = function (n) { return "$" + fmtNum(n); };
  function setOdoInstant(el, text) {
    if (!el) return;
    el.dataset.val = text;
    el.textContent = text;
  }
  function rollOdo(el, nextText) {
    if (!el) return;
    var prevText = el.dataset.val || el.textContent;
    el.dataset.val = nextText;
    if (still || prevText === nextText) { el.textContent = nextText; return; }
    var chars = Array.from(nextText);
    var oldDigits = Array.from(prevText).filter(function (c) { return c >= "0" && c <= "9"; }).map(Number);
    var digitCount = chars.filter(function (c) { return c >= "0" && c <= "9"; }).length;
    var frag = document.createDocumentFragment(), colIdx = 0, maxMs = 0, anims = [];
    chars.forEach(function (ch) {
      if (ch >= "0" && ch <= "9") {
        var newD = Number(ch);
        var fromRight = digitCount - 1 - colIdx;
        colIdx++;
        var oldIdx = oldDigits.length - 1 - fromRight;
        var oldD = oldIdx >= 0 ? oldDigits[oldIdx] : 0;
        var col = document.createElement("span");
        col.className = "odo-col";
        if (oldD === newD) {
          var s = document.createElement("span");
          s.textContent = ch;
          col.append(s);
        } else {
          var target = newD < oldD ? newD + 10 : newD;
          var strip = document.createElement("span");
          strip.className = "odo-strip";
          for (var r = oldD; r <= target; r++) {
            var row = document.createElement("span");
            row.textContent = String(r % 10);
            strip.append(row);
          }
          col.append(strip);
          var ms = (0.6 + fromRight * 0.09) * 1000;
          if (ms > maxMs) maxMs = ms;
          anims.push({ strip: strip, steps: target - oldD, ms: ms });
        }
        frag.append(col);
      } else {
        var sep = document.createElement("span");
        sep.className = "odo-sep";
        sep.textContent = ch;
        frag.append(sep);
      }
    });
    el.textContent = "";
    el.append(frag);
    if (!anims.length) { el.textContent = nextText; return; }
    // Force initial frame then roll each column on Odometer.swift's timing curve.
    void el.offsetHeight;
    anims.forEach(function (a) {
      a.strip.style.transition = "transform " + a.ms + "ms cubic-bezier(0.2, 0.9, 0.25, 1)";
      a.strip.style.transform = "translateY(" + (-a.steps) + "em)";
    });
    var token = (Number(el.dataset.roll) || 0) + 1;
    el.dataset.roll = String(token);
    later(maxMs + 140, function () {
      if (el.dataset.roll === String(token) && el.dataset.val === nextText) el.textContent = nextText;
    });
  }
  function nudgeOdo(el) {
    if (!el || still) return;
    var text = el.dataset.val || el.textContent;
    var chars = Array.from(text), lastDigit = -1;
    for (var i = chars.length - 1; i >= 0; i--) { if (chars[i] >= "0" && chars[i] <= "9") { lastDigit = i; break; } }
    if (lastDigit < 0) return;
    var d = Number(chars[lastDigit]);
    var frag = document.createDocumentFragment();
    if (lastDigit > 0) {
      var pre = document.createElement("span");
      pre.className = "odo-sep";
      pre.textContent = chars.slice(0, lastDigit).join("");
      frag.append(pre);
    }
    var col = document.createElement("span");
    col.className = "odo-col";
    var strip = document.createElement("span");
    strip.className = "odo-strip";
    var r0 = document.createElement("span"); r0.textContent = String(d);
    var r1 = document.createElement("span"); r1.textContent = String((d + 1) % 10);
    strip.append(r0, r1);
    col.append(strip);
    frag.append(col);
    if (lastDigit < chars.length - 1) {
      var post = document.createElement("span");
      post.className = "odo-sep";
      post.textContent = chars.slice(lastDigit + 1).join("");
      frag.append(post);
    }
    el.textContent = "";
    el.append(frag);
    var token = (Number(el.dataset.roll) || 0) + 1;
    el.dataset.roll = String(token);
    if (strip.animate) {
      strip.animate([
        { transform: "translateY(0)" },
        { transform: "translateY(-0.32em)", offset: 0.28, easing: "cubic-bezier(0.3, 0, 0.2, 1)" },
        { transform: "translateY(0.04em)", offset: 0.62, easing: "ease-out" },
        { transform: "translateY(-0.015em)", offset: 0.82, easing: "ease-in-out" },
        { transform: "translateY(0)" },
      ], { duration: 560 });
    }
    later(600, function () {
      if (el.dataset.roll === String(token) && el.dataset.val === text) el.textContent = text;
    });
  }

  // Live metric state and realistic delta rounds (Round 1 matches after.webp; subsequent taps keep counting up!).
  var metrics = {
    count: 1, lumenTotal: 1076888, lumenToday: 5688, lumenOnline: 56,
    web: 17804, ext: 3561, ios: 8546, android: 5697, visitors: 63825,
    activeToday: 33592, active7d: 127337, revenue: 3392, sales: 19,
    pocketTotal: 2365, pocketToday: 25, pocketOnline: 1,
  };
  var rounds = [
    { lumenTotal: 52, web: 93, ext: 18, ios: 44, android: 30, visitors: 332, activeToday: 175, active7d: 70, revenue: 192, sales: 1, lumenOnline: 57, pocketTotal: 0, pocketOnline: 1 },
    { lumenTotal: 38, web: 61, ext: 14, ios: 31, android: 22, visitors: 218, activeToday: 118, active7d: 54, revenue: 59, sales: 1, lumenOnline: 61, pocketTotal: 4, pocketOnline: 2 },
    { lumenTotal: 34, web: 55, ext: 11, ios: 27, android: 19, visitors: 194, activeToday: 96, active7d: 42, revenue: 119, sales: 1, lumenOnline: 59, pocketTotal: 0, pocketOnline: 1 },
  ];
  var roundIdx = 0;

  function odoEl(key) { return demoApp && $('[data-k="' + key + '"]', demoApp); }
  function tpl(name, val) { return (demoApp.dataset["tpl" + name] || "{n}").replace("{n}", val); }
  function setArc(val) {
    var arc = $(".push-arc", demo);
    if (arc) arc.style.setProperty("--arc", String(val));
  }
  function clearMarks(retract) {
    if (!demoApp) return;
    $$(".d-hl", demoApp).forEach(function (hl) {
      if (retract && hl.classList.contains("on")) {
        hl.classList.remove("on");
        hl.classList.add("fading");
      } else {
        hl.classList.remove("on", "fading");
      }
    });
    $$(".d-chip", demoApp).forEach(function (chip) { chip.classList.remove("on"); });
    $$(".d-bars.hot", demoApp).forEach(function (b) { b.classList.remove("hot"); });
  }
  function showHighlight(key, flat) {
    var hl = $('[data-hl="' + key + '"]', demoApp);
    if (!hl) return;
    hl.classList.remove("fading", "on");
    hl.classList.toggle("flat", !!flat);
    void hl.offsetWidth;
    hl.classList.add("on");
  }
  function showChip(key, text, flat, delayMs) {
    var chip = $('[data-chip="' + key + '"]', demoApp);
    if (!chip) return;
    chip.textContent = text;
    chip.classList.remove("on");
    chip.classList.toggle("flat", !!flat);
    chip.style.setProperty("--cd", (delayMs || 0) + "ms");
    void chip.offsetWidth;
    chip.classList.add("on");
  }

  function run() {
    if (!demo || !demoApp) return;
    clearDemoTimers();
    var delta = rounds[roundIdx % rounds.length];
    roundIdx++;
    var nextCount = metrics.count + 1;
    var todoCard = $(".d-todo", demoApp);
    var lumenCard = $('[data-card="lumen"]', demoApp);
    var pocketCard = $('[data-card="pocket"]', demoApp);

    // Clear previous marks smoothly (highlighters retract right-to-left, chips fade out).
    clearMarks(ran);
    lumenCard.classList.remove("loading");
    pocketCard.classList.remove("loading");
    todoCard.classList.remove("reading");

    demoPhase = "sniff";
    demo.dataset.state = "sniff";
    demo.dataset.done = "0";
    demo.dataset.spin = still ? "0" : "1";
    demoApp.dataset.refreshing = "1";
    demoApp.dataset.dot = "0";
    setOdoInstant(odoEl("count"), String(metrics.count));
    setArc(still ? 0 : -87.3);
    demoMood();

    if (still) {
      // Reduced motion: apply all updates cleanly without waiting.
      metrics.count = nextCount;
      metrics.lumenTotal += delta.lumenTotal; metrics.lumenToday += delta.lumenTotal; metrics.lumenOnline = delta.lumenOnline;
      metrics.web += delta.web; metrics.ext += delta.ext; metrics.ios += delta.ios; metrics.android += delta.android; metrics.visitors += delta.visitors;
      metrics.activeToday += delta.activeToday; metrics.active7d += delta.active7d; metrics.revenue += delta.revenue; metrics.sales += delta.sales;
      metrics.pocketTotal += delta.pocketTotal; metrics.pocketToday += delta.pocketTotal; metrics.pocketOnline = delta.pocketOnline;
      setOdoInstant(odoEl("count"), String(metrics.count));
      setOdoInstant(odoEl("lumenTotal"), fmtNum(metrics.lumenTotal));
      setOdoInstant(odoEl("web"), fmtNum(metrics.web));
      setOdoInstant(odoEl("ext"), fmtNum(metrics.ext));
      setOdoInstant(odoEl("ios"), fmtNum(metrics.ios));
      setOdoInstant(odoEl("android"), fmtNum(metrics.android));
      setOdoInstant(odoEl("visitors"), fmtNum(metrics.visitors));
      setOdoInstant(odoEl("activeToday"), fmtNum(metrics.activeToday));
      setOdoInstant(odoEl("active7d"), fmtNum(metrics.active7d));
      setOdoInstant(odoEl("revenue"), fmtMoney(metrics.revenue));
      setOdoInstant(odoEl("pocketTotal"), fmtNum(metrics.pocketTotal));
      $('[data-online="lumen"]', demoApp).textContent = tpl("Online", fmtNum(metrics.lumenOnline));
      $('[data-today="lumen"]', demoApp).textContent = tpl("Today", fmtNum(metrics.lumenToday));
      $('[data-sales="lumen"]', demoApp).textContent = tpl("Sales", fmtNum(metrics.sales));
      $('[data-online="pocket"]', demoApp).textContent = tpl("Online", fmtNum(metrics.pocketOnline));
      $('[data-today="pocket"]', demoApp).textContent = tpl("Today", fmtNum(metrics.pocketToday));
      $("[data-sub-rest]", demoApp).textContent = tpl("Status", String(metrics.count));
      showHighlight("lumenTotal", false); showChip("lumenTotal", "+" + fmtNum(delta.lumenTotal), false, 0);
      showHighlight("activeToday", false); showChip("activeToday", "+" + fmtNum(delta.activeToday), false, 0);
      showHighlight("active7d", false); showChip("active7d", "+" + fmtNum(delta.active7d), false, 0);
      showHighlight("revenue", false); showChip("revenue", "+" + fmtMoney(delta.revenue), false, 0);
      $('[data-bars="lumen"]', demoApp).classList.add("hot");
      showHighlight("pocketTotal", delta.pocketTotal === 0);
      showChip("pocketTotal", "+" + fmtNum(delta.pocketTotal), delta.pocketTotal === 0, 0);
      if (delta.pocketTotal > 0) $('[data-bars="pocket"]', demoApp).classList.add("hot");
      demoApp.dataset.refreshing = "0";
      demoPhase = "found";
      demo.dataset.state = "found";
      demoMood();
      ran = true;
      return;
    }

    // 0 ms: ToDo shimmer begins, Card 1 (Lumen Notes) lifts with OutlineTrace.
    todoCard.classList.add("reading");
    lumenCard.classList.add("loading");

    // 450 ms: Refresh count in header rolls on its odometer (HomeView.swift RisingCount).
    demoAfter(450, function () {
      metrics.count = nextCount;
      rollOdo(odoEl("count"), String(metrics.count));
      $("[data-sub-rest]", demoApp).textContent = tpl("Status", String(metrics.count));
    });

    // 700 ms: Card 1 (Lumen Notes) lands — odometers roll, highlighters sweep, yellow chips spring in, cat glee hops.
    demoAfter(700, function () {
      lumenCard.classList.remove("loading");
      todoCard.classList.remove("reading");
      ["todo0", "todo1", "todo2"].forEach(function (k) { nudgeOdo(odoEl(k)); });

      metrics.lumenTotal += delta.lumenTotal;
      metrics.lumenToday += delta.lumenTotal;
      metrics.lumenOnline = delta.lumenOnline;
      metrics.web += delta.web;
      metrics.ext += delta.ext;
      metrics.ios += delta.ios;
      metrics.android += delta.android;
      metrics.visitors += delta.visitors;
      metrics.activeToday += delta.activeToday;
      metrics.active7d += delta.active7d;
      metrics.revenue += delta.revenue;
      metrics.sales += delta.sales;

      $('[data-online="lumen"]', demoApp).textContent = tpl("Online", fmtNum(metrics.lumenOnline));
      $('[data-today="lumen"]', demoApp).textContent = tpl("Today", fmtNum(metrics.lumenToday));
      $('[data-sales="lumen"]', demoApp).textContent = tpl("Sales", fmtNum(metrics.sales));

      rollOdo(odoEl("lumenTotal"), fmtNum(metrics.lumenTotal));
      rollOdo(odoEl("web"), fmtNum(metrics.web));
      rollOdo(odoEl("ext"), fmtNum(metrics.ext));
      rollOdo(odoEl("ios"), fmtNum(metrics.ios));
      rollOdo(odoEl("android"), fmtNum(metrics.android));
      rollOdo(odoEl("visitors"), fmtNum(metrics.visitors));
      rollOdo(odoEl("activeToday"), fmtNum(metrics.activeToday));
      rollOdo(odoEl("active7d"), fmtNum(metrics.active7d));
      rollOdo(odoEl("revenue"), fmtMoney(metrics.revenue));

      showHighlight("lumenTotal", false);
      showHighlight("activeToday", false);
      showHighlight("active7d", false);
      showHighlight("revenue", false);

      showChip("lumenTotal", "+" + fmtNum(delta.lumenTotal), false, 40);
      showChip("activeToday", "+" + fmtNum(delta.activeToday), false, 95);
      showChip("active7d", "+" + fmtNum(delta.active7d), false, 145);
      showChip("revenue", "+" + fmtMoney(delta.revenue), false, 195);

      $('[data-bars="lumen"]', demoApp).classList.add("hot");
      setArc(-44);
      if (atDemo()) play("hop", 520);
    });

    // 1150 ms: Card 2 (Pocket Ferry) lifts with OutlineTrace.
    demoAfter(1150, function () {
      pocketCard.classList.add("loading");
    });

    // 1800 ms: Card 2 (Pocket Ferry) lands — either rolls with yellow gain or nudges with grey highlighter & black +0.
    demoAfter(1800, function () {
      pocketCard.classList.remove("loading");
      metrics.pocketTotal += delta.pocketTotal;
      metrics.pocketToday += delta.pocketTotal;
      metrics.pocketOnline = delta.pocketOnline;
      $('[data-online="pocket"]', demoApp).textContent = tpl("Online", fmtNum(metrics.pocketOnline));
      $('[data-today="pocket"]', demoApp).textContent = tpl("Today", fmtNum(metrics.pocketToday));

      var flat = delta.pocketTotal === 0;
      if (flat) {
        nudgeOdo(odoEl("pocketTotal"));
      } else {
        rollOdo(odoEl("pocketTotal"), fmtNum(metrics.pocketTotal));
        $('[data-bars="pocket"]', demoApp).classList.add("hot");
      }
      showHighlight("pocketTotal", flat);
      showChip("pocketTotal", "+" + fmtNum(delta.pocketTotal), flat, 30);
      setArc(0);
    });

    // 2100 ms: Finale — arrow morphs into RefreshTick, cat plays double-hop sale cheer.
    demoAfter(2100, function () {
      demoPhase = "found";
      demo.dataset.state = "found";
      demo.dataset.spin = "0";
      demo.dataset.done = "1";
      demoMood();
      if (atDemo()) play("cheer", 980);
    });

    // 3900 ms: Tick morphs back to arrow, header fades back to 总览/Overview; cat stays happily perched above button.
    demoAfter(3900, function () {
      demo.dataset.done = "0";
      demoApp.dataset.refreshing = "0";
      demoAfter(1100, function () {
        if (demoPhase === "found") {
          demoPhase = "settled";
          demoMood();
        }
      });
    });

    ran = true;
  }

  function demoLanded() { if (!ran) demoAfter(320, run); else demoMood(); }
  if (demo) {
    var button = $(".push", demo), holdTimer, restTimer, played = false, pressing = false, laser = document.createElement("span");
    laser.className = "laser";
    var dot = function (e) { laser.style.translate = e.clientX + "px " + e.clientY + "px"; };
    var stop = function () {
      clearTimeout(holdTimer); clearTimeout(restTimer);
      button.classList.remove("pressing");
      if (pressing) {
        pressing = false;
        if (!laser.isConnected && atDemo() && demoPhase !== "sniff") demoMood();
      }
      if (!laser.isConnected) return;
      laser.remove();
      chasing = false;
      played = true;
      demoPhase = ran ? "found" : "settled";
      demo.dataset.state = "found";
      pin = { seat: demoSeat, y: scrollY };
      if (atDemo()) demoMood(); else go({ seat: demoSeat });
    };
    button.addEventListener("click", function () {
      if (played) { played = false; return; }
      if (place && place.seat === demoSeat) run(); else choose(demoSeat, function () { run(); });
    });
    button.addEventListener("pointerdown", function (e) {
      clearTimeout(holdTimer);
      pressing = true;
      button.classList.add("pressing");
      if (atDemo() && demoPhase !== "sniff") setMood("duck");
      holdTimer = later(450, function () {
        clearDemoTimers();
        if (demoApp) {
          demoApp.dataset.refreshing = "0";
          $$(".d-proj.loading", demoApp).forEach(function (c) { c.classList.remove("loading"); });
          var td = $(".d-todo", demoApp); if (td) td.classList.remove("reading");
        }
        demo.dataset.spin = "0";
        demo.dataset.done = "0";
        button.classList.remove("pressing");
        pressing = false;
        ran = true;
        chasing = true;
        demoPhase = "play";
        demo.dataset.state = "play";
        if (!(place && place.seat === demoSeat)) { pin = { seat: demoSeat, y: scrollY }; go({ seat: demoSeat }, demoMood); } else demoMood();
        document.body.append(laser); dot(e);
      });
    });
    addEventListener("pointermove", function (e) {
      if (!laser.isConnected) return;
      dot(e);
      clearTimeout(restTimer);
      restTimer = later(600, function () {
        if (!laser.isConnected || still || !drawn) return;
        var s = Math.min(drawn.s, 90), x = clamp(e.clientX, s * 0.45, innerWidth - s * 0.45), y = clamp(e.clientY + 6, s * 0.65, innerHeight - 4);
        if (Math.hypot(x - drawn.x, y - drawn.y) < 50) return;
        go({ point: { x: x + scrollX, y: y + scrollY, s: s } }, function () { setMood("happy"); play("hop", 700); });
      });
    }, { passive: true });
    addEventListener("pointerup", stop);
    addEventListener("pointercancel", stop);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The end: the cat tosses the download badges down from the headline it sits on. They show on their own if it has
  // not done so soon after they come up.

  var get = $(".final .get"), tossed = false;
  function toss() {
    if (tossed || !get) return;
    tossed = true;
    later(300, function () {
      play("hop", 700);
      var r = get.getBoundingClientRect(), p = where(place) || drawn;
      var dx = p.x - (r.left + r.width / 2), dy = p.y - p.s * 0.3 - (r.top + r.height / 2);
      get.classList.remove("held");
      if (!still) get.animate([
        { transform: "translate(" + dx + "px," + dy + "px) scale(0.12) rotate(-30deg)", opacity: 0 },
        { transform: "translate(" + dx * 0.55 + "px," + (dy * 0.55 - 90) + "px) scale(0.7) rotate(10deg)", opacity: 1, offset: 0.45 },
        { transform: "translate(0,0) scale(1.06) rotate(-3deg)", offset: 0.8 },
        { transform: "none" },
      ], { duration: 820, easing: "cubic-bezier(0.3, 0.7, 0.4, 1)" });
      later(1400, function () { decide(); });
    });
  }
  if (get && !still && get.getBoundingClientRect().top > innerHeight) {
    get.classList.add("held");
    new IntersectionObserver(function (entries, observer) {
      if (!entries[0].isIntersecting) return;
      observer.disconnect();
      later(1800, function () { if (!tossed) { tossed = true; get.classList.remove("held"); } });
    }, { threshold: 0.6 }).observe(get);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Start where the drawn hero cat is (or wherever the page was opened), once its peek-up has played.

  var drawnCat = $(".hero-cat");
  later(Math.max(0, 1500 - now()), function () {
    if (drawnCat) drawnCat.remove();
    document.body.append(head, front);
    var top = best(NEAR) || best(0), first = top ? { seat: top.seat } : { edge: true }, p = where(first);
    place = first;
    dress(p);
    draw(p, !!p.fixed);
    setMood(p.mood);
    if (first.seat && first.seat.kind !== "hero" && !still) layers.forEach(function (layer) { layer.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 300 }); });
    if (first.seat && first.seat.kind === "demo") demoLanded();
    wake();
  });

  // For checks in a browser console: the cat's place and whether it is mid-hop.
  window.snuffleCat = function () { return { place: place && (place.edge ? "edge" : place.point ? "point" : place.seat.kind), flying: !!flight, mood: mood }; };
})();
