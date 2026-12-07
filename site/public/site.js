// snuffle.ai's home page. One cat lives on it, as in the app: it sits on an edge near what you are reading (a screen, a
// highlighted word, a card), hops to the next one as you scroll or point, plays its moods, naps when left alone, comes
// out for the refresh demo, chases the laser dot, and at the end tosses you the download badges. There is never more
// than one cat. Without script the hero keeps its drawn cat; with reduced motion the cat moves without hopping.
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

  // 问问's answers become tabs on phones.
  var tabs = $$("[role=tab]"), answers = $(".answers");
  tabs.forEach(function (tab, i) {
    tab.addEventListener("click", function () {
      answers.dataset.on = i;
      tabs.forEach(function (other, j) { other.setAttribute("aria-selected", i === j); });
      settle();
    });
  });

  var template = $("#cat");
  if (!template) return;

  // ---------------------------------------------------------------------------------------------------------------
  // Seats: the edges the cat sits on. Each kind says where on its element the cat's paws go (x, and y as the edge),
  // how big the cat is there, the colour of the edge (the paws' outline), whether the section is dark (the head gets a
  // yellow line), and what the cat does there. Seats of one kind side by side form a line; scrolling picks its first.

  var S = 120; // the cat's drawn width; each seat scales it
  var side = function (r, f) { return rtl ? r.right - r.width * f : r.left + r.width * f; };
  // A headline's highlighted word: the cat sits on the headline's top line above it (a lower line has text over it).
  var markSeat = function (el, r) {
    var size = parseFloat(getComputedStyle(el).fontSize), native = document.documentElement.dataset.script === "native";
    var top = el.closest(".display").querySelector("span").getBoundingClientRect(), s = clamp(size * 0.85, 56, 104);
    var onTop = el.closest("span") === el.closest(".display").querySelector("span");
    return { x: clamp(r.left + r.width / 2, top.left + s * 0.4, top.right - s * 0.4), y: top.top + size * (native ? 0.23 : 0.16), s: s,
      outline: onTop ? (el.closest(".yellow") ? "var(--card)" : "var(--yellow)") : el.closest(".ink") ? "var(--paper)" : "var(--ink)", mood: "jump", then: "look" };
  };
  var kinds = [
    [".stage .phone", "hero", function (el, r) { return { x: side(r, 0.68), y: r.top, s: r.width * 0.42, outline: "var(--bezel)", mood: "look" }; }],
    [".data .display mark", "mark", markSeat],
    [".group-card", "card", function (el, r) { return { x: side(r, 0.8), y: r.top, s: clamp(r.width * 0.26, 60, 84), outline: "var(--ink)", mood: "sniff", then: "look" }; }],
    [".ask .display mark", "mark", markSeat],
    [".bubble", "bubble", function (el, r) { return { x: side(r, 0.8), y: r.top + 4, s: 66, outline: "var(--yellow)", mood: "read" }; }],
    [".demo .phone", "demo", function (el, r) {
      var push = $(".push", el).getBoundingClientRect();
      return { x: push.left + push.width / 2, y: push.top + r.width * 0.1, s: r.width * 0.413, outline: "var(--ink)", mood: "duck", behind: true };
    }],
    [".mood", "mood", function (el, r) { return { x: r.left + r.width / 2, y: r.top, s: clamp(r.width * 0.6, 60, 96), outline: "var(--ink)", mood: el.dataset.mood }; }],
    [".facts", "fact", function (el, r) { return { x: side(r, 0.88), y: r.top, s: clamp(innerWidth * 0.09, 78, 118), outline: "var(--paper)", mood: "nap" }; }],
    [".qa details", "faq", function (el, r) { return { x: rtl ? r.left + 70 : r.right - 70, y: r.top, s: 64, outline: "var(--ink)", mood: "read" }; }],
    [".final .display mark", "final", markSeat],
    [".foot", "foot", function (el, r) {
      var s = clamp(innerWidth * 0.21, 150, 300), x = Math.min(r.width * 0.77, r.width - s / 2 - 8);
      return { x: rtl ? r.right - x : r.left + x, y: r.top, s: s, outline: "var(--yellow)", mood: "look" };
    }],
  ];
  var seats = [];
  kinds.forEach(function (kind) {
    $$(kind[0]).forEach(function (el) { seats.push({ el: el, kind: kind[1], place: kind[2] }); });
  });
  seats.sort(function (a, b) { return a.el.compareDocumentPosition(b.el) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1; });
  var seatOf = function (el) { return seats.find(function (seat) { return seat.el === el; }); };
  var dark = function (seat) { return !!seat.el.closest(".ink, .foot") && seat.kind !== "foot"; };

  // Where the seat is now, in page coordinates; null when it is not laid out (an inactive tab).
  function spot(seat) {
    var r = seat.el.getBoundingClientRect();
    if (!r.width) return null;
    var p = seat.place(seat.el, r);
    p.x += scrollX; p.y += scrollY;
    return p;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The cat: two layers (head, paws) moved together.

  var parts = template.content.cloneNode(true).children;
  var head = parts[0], front = parts[1];
  var layers = [head, front];
  var face = $(".cat-head", head);
  var here = null;     // the seat it is on (or a point it pounced to)
  var at = null;       // its {x, y, s} in page coordinates
  var flight = null;   // the running hop
  var pin = null;      // a seat picked by pointing or tapping, kept until the page scrolls on: {seat, y}
  var mood = "look", act = null, actTimer;

  var stand = function (p, sy) {
    var k = p.s / S;
    return "translate(" + (p.x - S / 2).toFixed(1) + "px," + p.y.toFixed(1) + "px) scale(" + k.toFixed(3) + "," + (k * (sy || 1)).toFixed(3) + ")";
  };
  function put(p) {
    at = p;
    layers.forEach(function (layer) { layer.style.transform = stand(p); });
  }
  function dress(seat, p) {
    head.classList.toggle("dark", !!seat && dark(seat));
    head.classList.toggle("behind", !!p.behind);
    front.style.setProperty("--outline", p.outline || "var(--ink)");
  }
  function setMood(next) {
    mood = next;
    head.dataset.mood = front.dataset.mood = next;
  }
  // A short act over the mood (a pet, a sniff, a blink).
  function play(name, ms) {
    clearTimeout(actTimer);
    act = name;
    head.dataset.act = name;
    actTimer = later(ms, function () { act = null; delete head.dataset.act; });
  }

  // Hop from where it is to `p`: crouch, an arc whose height grows with the distance, land with a squash. Far hops
  // (more than a screen and a half) and reduced motion duck out and come up at the new place instead.
  function hop(p, done) {
    if (flight) { // take off from wherever the running hop has got to
      var m = new DOMMatrix(getComputedStyle(head).transform);
      flight.cancel();
      at = { x: m.e + S / 2, y: m.f, s: m.a * S };
    }
    var from = at, dx = p.x - from.x, dy = p.y - from.y, distance = Math.hypot(dx, dy);
    var finish = function () { flight = null; put(p); head.classList.remove("flying"); front.classList.remove("flying"); done && done(); };
    if (distance < 2) return finish();
    if (still) { put(p); return finish(); }
    head.classList.add("flying"); front.classList.add("flying");
    var frames, duration;
    if (Math.abs(dy) > innerHeight * 1.5) {
      var down = function (q) { return "translate(" + (q.x - S / 2).toFixed(1) + "px," + (q.y + q.s * 0.5).toFixed(1) + "px) scale(" + (q.s / S).toFixed(3) + ")"; };
      frames = [{ transform: stand(from), opacity: 1 }, { transform: down(from), opacity: 0, offset: 0.35 }, { transform: down(p), opacity: 0, offset: 0.4 },
        { transform: stand(p, 1.06), opacity: 1, offset: 0.85 }, { transform: stand(p), opacity: 1 }];
      duration = 700;
    } else {
      var lift = clamp(distance * 0.35, 50, 240), steps = 12;
      frames = [{ transform: stand(from), offset: 0 }, { transform: stand({ x: from.x, y: from.y + from.s * 0.04, s: from.s * 1.06 }, 0.8), offset: 0.14 }];
      for (var i = 1; i < steps; i++) {
        var t = i / steps, q = { x: from.x + dx * t, y: from.y + dy * t - lift * 4 * t * (1 - t), s: from.s + (p.s - from.s) * t };
        frames.push({ transform: stand(q, 1 + 0.08 * Math.sin(Math.PI * t)), offset: 0.14 + 0.72 * t });
      }
      frames.push({ transform: stand({ x: p.x, y: p.y + p.s * 0.03, s: p.s * 1.08 }, 0.84), offset: 0.92 }, { transform: stand(p), offset: 1 });
      duration = clamp(480 + distance * 0.32, 520, 900);
      look(dx, dy);
    }
    flight = { anims: layers.map(function (layer) { return layer.animate(frames, { duration: duration, easing: "linear" }); }), cancel: function () { this.anims.forEach(function (a) { a.cancel(); }); } };
    flight.anims[0].onfinish = finish;
  }

  // Sit on `seat`: hop there, then do what the seat says.
  function go(seat, then) {
    var p = spot(seat);
    if (!p) return;
    var arriving = here !== seat;
    here = seat;
    dress(seat, p);
    if (!arriving && !flight) { put(p); return then && then(); }
    if (arriving) setMood("look");
    hop(p, function () {
      if (here !== seat) return;
      land(seat, p);
      then && then();
    });
  }
  function land(seat, p) {
    if (seat.kind === "demo") return demoLanded();
    setMood(p.mood);
    if (seat.kind === "mood" && !pin) later(900, tour);
    if (p.then && !still) later(1200, function () { if (here === seat && mood === p.mood) setMood(p.then); });
    if (seat.kind === "final") toss();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Which seat: the lowest one above 60% of the screen that is on screen, else the highest one below that; the
  // footer at the bottom of the page. A seat picked by pointing or tapping wins until the page scrolls a third of a
  // screen on.

  function pick() {
    if (pin) {
      if (Math.abs(scrollY - pin.y) < innerHeight * 0.33 && spot(pin.seat)) return pin.seat;
      pin = null;
    }
    if (innerHeight + scrollY >= document.documentElement.scrollHeight - 4) return seatOf($(".foot"));
    var line = innerHeight * 0.6, above = null, below = null, last = null;
    seats.forEach(function (seat) {
      if (seat.kind === "foot") return;
      var r = seat.el.getBoundingClientRect();
      if (!r.width) return;
      var y = seat.place(seat.el, r).y;
      if (last && last.kind === seat.kind && Math.abs(last.y - y) < 40) return; // the rest of a line
      last = { kind: seat.kind, y: y };
      if (y < innerHeight * 0.06 || y > innerHeight * 0.94) return;
      if (y <= line) above = seat;
      else if (!below) below = seat;
    });
    return above || below;
  }

  var settleTimer, lastSettle = 0;
  function settle() {
    clearTimeout(settleTimer);
    var wait = Math.max(0, 140 - (Date.now() - lastSettle));
    settleTimer = later(wait, function () {
      lastSettle = Date.now();
      if (!at || flight || touring || chasing) return;
      var seat = pick();
      if (seat && seat !== here) go(seat);
    });
  }
  function choose(seat, then) {
    pin = { seat: seat, y: scrollY };
    touring = false;
    go(seat, then);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Eyes follow the pointer (or look where it is hopping); blinks, glances and sniffs while it sits; a nap when nobody
  // has moved for a while; a pet makes it purr.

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
  addEventListener("pointermove", function (e) {
    pointer = { x: e.clientX, y: e.clientY };
    moved = Date.now();
    wake();
    if (!still && !lookFrame) lookFrame = requestAnimationFrame(follow);
  }, { passive: true });

  var napTimer;
  function wake() {
    clearTimeout(napTimer);
    if (mood === "nap" && here && here.kind !== "fact" && here.kind !== "mood") setMood("look");
    if (here && here.kind === "fact" && mood === "nap" && pointer) {
      var r = face.getBoundingClientRect();
      if (Math.hypot(pointer.x - r.left - r.width / 2, pointer.y - r.top - r.height / 2) < 150) {
        setMood("look");
        later(2600, function () { if (here && here.kind === "fact" && mood === "look") setMood("nap"); });
      }
    }
    napTimer = later(16000, function () { if (!flight && !chasing && here && here.el && here.kind !== "demo" && mood !== "purr") setMood("nap"); });
  }
  ["scroll", "keydown", "pointerdown"].forEach(function (type) { addEventListener(type, wake, { passive: true }); });

  if (!still) (function idle() {
    later(3200 + Math.random() * 3200, function () {
      if (!flight && !act && mood !== "nap" && mood !== "duck") {
        var roll = Math.random();
        if (roll < 0.55) play("blink", 180);
        else if (roll < 0.85 && Date.now() - moved > 2500) { look(Math.random() * 2 - 1, Math.random() * 1.4 - 0.4); play("glance", 1300); }
        else if (mood === "look") play("sniff", 1200);
      }
      idle();
    });
  })();

  face.addEventListener("click", function () {
    if (mood === "duck") return;
    if (mood === "nap") setMood("look");
    play("purr", 1700);
  });

  // ---------------------------------------------------------------------------------------------------------------
  // Pointing at a data card, an answer or a mood, or opening a question, brings the cat over.

  var hoverTimer;
  [[".group", ".group-card"], [".answer", ".bubble"]].forEach(function (pair) {
    $$(pair[0]).forEach(function (area) {
      area.addEventListener("pointerenter", function (e) {
        if (e.pointerType !== "mouse") return;
        clearTimeout(hoverTimer);
        hoverTimer = later(160, function () { var seat = seatOf($(pair[1], area)); if (seat !== here) choose(seat); });
      });
      area.addEventListener("pointerleave", function () { clearTimeout(hoverTimer); });
    });
  });
  $$(".mood").forEach(function (button) {
    button.addEventListener("click", function () {
      var seat = seatOf(button);
      choose(seat, function () { setMood(button.dataset.mood); });
    });
  });
  $$(".qa details").forEach(function (details) {
    details.addEventListener("toggle", function () { if (details.open) later(30, function () { choose(seatOf(details)); }); });
  });

  // The moods, the first time they come up: the cat hops along them and plays each.
  var touring = false, toured = false;
  function tour() {
    if (toured || still) return;
    toured = touring = true;
    var cards = $$(".mood"), i = 0;
    (function next() {
      if (!touring || i >= cards.length) { touring = false; return settle(); }
      var seat = seatOf(cards[i++]);
      if (!spot(seat) || seat.el.getBoundingClientRect().top < 0 || seat.el.getBoundingClientRect().bottom > innerHeight) { touring = false; return settle(); }
      go(seat, function () { later(1500, next); });
    })();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The refresh demo: the cat waits behind the button, comes up sniffing when it is pressed, and is happy when the
  // new numbers wipe in. Holding the button puts a laser dot under the finger; let it rest and the cat pounces.

  var demo = $(".demo"), demoSeat = demo && seatOf($(".phone", demo)), demoTimer, ran = false;
  function demoMood() {
    var state = demo.dataset.state;
    if (here !== demoSeat) return;
    setMood(state === "rest" ? "duck" : state === "sniff" ? "sniff" : state === "play" ? "look" : "happy");
    if (state === "found" && !still) { play("hop", 900); }
  }
  function run() {
    clearTimeout(demoTimer);
    demo.dataset.state = "rest";
    void demo.offsetWidth;
    demoMood();
    demoTimer = later(ran ? 200 : 0, function () {
      demo.dataset.state = "sniff"; demoMood();
      demoTimer = later(still ? 0 : 1100, function () {
        demo.dataset.state = "found"; demoMood();
      });
    });
    ran = true;
  }
  function demoLanded() {
    if (!ran) later(300, run); else demoMood();
  }
  if (demo) {
    var button = $(".push", demo), holdTimer, restTimer, played = false, laser = document.createElement("span");
    laser.className = "laser";
    var dot = function (e) { laser.style.translate = e.clientX + "px " + e.clientY + "px"; };
    var stop = function () {
      clearTimeout(holdTimer); clearTimeout(restTimer);
      if (!laser.isConnected) return;
      laser.remove();
      chasing = false;
      played = true;
      demo.dataset.state = "found";
      if (here === demoSeat) demoMood();
      else { here = null; go(demoSeat); }
    };
    button.addEventListener("click", function () {
      if (played) { played = false; return; }
      if (here !== demoSeat) choose(demoSeat, run); else run();
    });
    button.addEventListener("pointerdown", function (e) {
      clearTimeout(holdTimer);
      holdTimer = later(450, function () {
        clearTimeout(demoTimer);
        if (here !== demoSeat) { pin = { seat: demoSeat, y: scrollY }; go(demoSeat); }
        demo.dataset.state = "play"; demoMood();
        chasing = true;
        document.body.append(laser); dot(e);
      });
    });
    addEventListener("pointermove", function (e) {
      if (!laser.isConnected) return;
      dot(e);
      clearTimeout(restTimer);
      restTimer = later(600, function () {
        if (!laser.isConnected || still) return;
        var p = { x: e.clientX + scrollX, y: e.clientY + scrollY + 6, s: Math.min(at.s, 90), outline: "var(--ink)" };
        if (Math.hypot(p.x - at.x, p.y - at.y) < 50) return;
        here = { kind: "laser" };
        dress(null, p); setMood("look");
        hop(p, function () { setMood("happy"); play("hop", 700); });
      });
    }, { passive: true });
    addEventListener("pointerup", stop);
    addEventListener("pointercancel", stop);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // The end: the cat tosses the download badges down from the headline it sits on.

  var get = $(".final .get"), tossed = false;
  function toss() {
    if (tossed || !get) return;
    tossed = true;
    later(350, function () {
      play("hop", 700);
      var r = get.getBoundingClientRect(), fromX = at.x - scrollX, fromY = at.y - scrollY - at.s * 0.3;
      var dx = fromX - (r.left + r.width / 2), dy = fromY - (r.top + r.height / 2);
      get.classList.remove("held");
      if (still) return;
      get.animate([
        { transform: "translate(" + dx + "px," + dy + "px) scale(0.12) rotate(-30deg)", opacity: 0 },
        { transform: "translate(" + dx * 0.55 + "px," + (dy * 0.55 - 90) + "px) scale(0.7) rotate(10deg)", opacity: 1, offset: 0.45 },
        { transform: "translate(0,0) scale(1.06) rotate(-3deg)", offset: 0.8 },
        { transform: "none" },
      ], { duration: 820, easing: "cubic-bezier(0.3, 0.7, 0.4, 1)" });
    });
  }
  if (get && !still && get.getBoundingClientRect().top > innerHeight) {
    get.classList.add("held");
    // Never leave the badges hidden: they show on their own if the cat has not tossed them soon after they come up.
    new IntersectionObserver(function (entries, observer) {
      if (!entries[0].isIntersecting) return;
      observer.disconnect();
      later(1800, function () { if (!tossed) { tossed = true; get.classList.remove("held"); } });
    }, { threshold: 0.6 }).observe(get);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Start where the drawn hero cat is (or wherever the page was opened), then follow the page.

  var drawn = $(".hero-cat");
  addEventListener("scroll", settle, { passive: true });
  addEventListener("resize", function () { if (here && here.el) { var p = spot(here); if (p && !flight) put(p); } settle(); });
  new ResizeObserver(function () { if (here && here.el && !flight) { var p = spot(here); if (p) put(p); } }).observe(document.body);

  later(Math.max(0, 1500 - performance.now()), function () {
    var seat = pick() || seats[0], p = spot(seat);
    if (!p) return;
    if (drawn) drawn.remove();
    document.body.append(head, front);
    here = seat;
    dress(seat, p);
    put(p);
    land(seat, p);
    if (seat.kind !== "hero" && !still) layers.forEach(function (layer) { layer.animate([{ opacity: 0, translate: "0 20px" }, { opacity: 1, translate: "0 0" }], { duration: 400, easing: "ease-out" }); });
    wake();
  });
})();
