// Keep one cat in viewport coordinates. Sections supply perches, never their own copies.
(() => {
  const $ = (selector, root = document) => root.querySelector(selector);
  const all = (selector, root = document) => [...root.querySelectorAll(selector)];
  const clamp = (x, low, high) => Math.max(low, Math.min(high, x));
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const cat = $(".kitty");
  const stage = $(".stage");
  const dresser = $(".dresser");
  const showcase = $(".showcase");
  document.addEventListener("click", event => {
    const link = event.target.closest("[data-lang]");
    if (link) try { localStorage.setItem("lang", link.dataset.lang); } catch {}
  });

  // Cache document coordinates. A scroll reads only the viewport, never each section's layout.
  const seats = [
    [$(".stage .phone"), .5, .46, "look"],
    [$("#charts .phone"), .54, .3, "sniff"],
    [$("#ask .phone"), .5, .3, "read"],
    [$(".skills"), .8, .055, "read"],
    [dresser, .5, .4, "look"],
    [showcase, .5, .43, "look"],
    [$(".facts"), .72, .16, "nap"],
    [$(".qa"), .81, .08, "read"],
    [$(".join"), .84, .07, "look"],
    [$(".foot"), .5, .19, "purr"],
  ].filter(([el]) => el);
  // A gallery pins its frame for `span` pixels of scrolling from `top`; see the galleries below.
  const galleries = all(".gallery").map(gallery => ({
    gallery,
    scrolly: $(".scrolly", gallery),
    frame: $(".frame", gallery),
    phone: $(".phone", gallery),
    items: all(".steps li", gallery),
    bars: all(".track i", gallery),
    images: all(".screen img", gallery),
    index: -1, fills: [], top: 0, span: 0,
  }));
  let perches, current, goal, frame, lastTime;
  let resting, actionTimer, napTimer, holding, dragging;
  const viewport = window.visualViewport;
  function measure() {
    for (const g of galleries) {
      g.top = g.scrolly.getBoundingClientRect().top + scrollY;
      g.span = Math.max(0, g.scrolly.offsetHeight - g.frame.offsetHeight);
    }
    perches = seats.map(([el, fraction, relative, mood]) => {
      const r = el.getBoundingClientRect();
      // A phone in a pinned frame keeps its offset in the frame, which follows scrollY between the pin's ends.
      const g = galleries.find(g => g.phone === el && g.span);
      const cover = el.closest(".stage");
      const footer = el.matches(".foot");
      const max = el === dresser ? 180 : cover ? 160 : footer || el === showcase ? 130 : 90;
      return { el, mood, priority: !!cover || footer || el === dresser || el === showcase, x: r.left + r.width * fraction,
        top: g ? r.top - g.frame.getBoundingClientRect().top : r.top + scrollY, pin: g && [g.top, g.top + g.span], size: clamp(r.width * relative, 56, max) };
    });
    progress();
    if (current) schedule();
  }

  function destination(width, height) {
    if (dragging) return { ...dragging, size: 75, mood: "look" };
    // Leave a margin on the way in and a smaller one on the way out to prevent oscillation.
    const edge = { x: width - 42, y: height - 25, size: width < 760 ? 54 : 68, mood: "look" };
    if (reduced.matches || viewport?.scale > 1) return edge;
    const top = scrollY;
    let best, score = Infinity;
    for (const seat of perches) {
      const y = seat.top + (seat.pin ? clamp(top, ...seat.pin) : 0) - top;
      // Skip partially visible seats, including during pinch zoom.
      if (seat.x - seat.size / 2 < 0 || seat.x + seat.size / 2 > width) continue;
      const same = goal?.el === seat.el;
      const extra = same ? 0 : 15;
      if (y < seat.size * .8 + 12 + extra || y > height - 18 - extra) continue;
      const rank = Math.abs(y - height * .42) - (same ? 105 : 0)
        - (seat.priority ? height : 0);
      if (rank < score) {
        best = { ...seat, y };
        score = rank;
      }
    }
    return best ?? edge;
  }

  // A critically damped spring can change destination mid-hop without resetting velocity.
  // Units are pixels and seconds. Limit elapsed time after suspended frames and cap travel speed.
  function advance(key, target, dt) {
    const v = key + "Speed";
    const offset = current[key] - target;
    const rate = 16;
    const decay = Math.exp(-rate * dt);
    const slope = current[v] + rate * offset;
    current[key] = target + (offset + slope * dt) * decay;
    current[v] = (current[v] - rate * slope * dt) * decay;
    if (Math.abs(current[key] - target) < .12 && Math.abs(current[v]) < 2) {
      current[key] = target;
      current[v] = 0;
    }
  }
  function schedule() {
    if (!frame) frame = requestAnimationFrame(draw);
  }
  function draw(now) {
    frame = 0;
    const w = viewport?.width ?? innerWidth;
    const h = viewport?.height ?? innerHeight;
    const dt = Math.min(.032, (now - lastTime) / 1000 || .016);
    lastTime = now;
    const next = destination(w, h);
    if (!goal || next.el !== goal.el) {
      resting = next.mood;
      if (!actionTimer && !holding) cat.dataset.mood = resting;
    }
    goal = next;
    if (!current || reduced.matches) {
      current = { x: goal.x, y: goal.y, size: goal.size, xSpeed: 0, ySpeed: 0, sizeSpeed: 0 };
    } else {
      const dx = goal.x - current.x, dy = goal.y - current.y;
      const reach = Math.min(1, 172 / (Math.hypot(dx, dy) || 1));
      advance("x", current.x + dx * reach, dt);
      advance("y", current.y + dy * reach, dt);
      advance("size", goal.size, dt);
    }

    const { x, y, size, xSpeed } = current;
    const lift = Math.min(38, Math.abs(xSpeed) * .023);
    const left = clamp(x - size / 2, 4, w - size - 4);
    const upper = clamp(y - size * .8 - lift, 5, h - size * .9 - 6);
    // Ignore hits in flight so a crossing cat cannot steal a tap.
    cat.classList.toggle("flying", !holding && Math.hypot(goal.x - x, goal.y - y) > 24);
    cat.style.transform = `translate3d(${left + (viewport?.offsetLeft || 0)}px,${upper + (viewport?.offsetTop || 0)}px,0) scale(${size / 120})`;
    cat.style.setProperty("--tilt", `${clamp(xSpeed / 210, -8, 8)}deg`);
    direct(w, upper + size * .8);
    if (x !== goal.x || y !== goal.y || size !== goal.size) schedule();
  }

  // Allow a short settling time after a scroll. Shows run only on ledges with
  // reserved space, once per visit with a pause between the acts.
  const logos = new Map(all(".platforms img").map(img => [img.dataset.logo, img]));
  const show = createCatShow(cat, logos);
  const programs = new Map([
    [$(".stage .phone"), [145, ["fish", "juggle", "mix"]]],
    [$("#charts .phone"), [136, ["balance", "fish", "juggle"]]],
    [$("#ask .phone"), [136, ["juggle", "fish", "mix"]]],
    [showcase, [200, ["mix", "juggle", "balance", "fish"]]],
    [dresser, [206, ["juggle", "mix", "fish", "balance"]]],
    [$(".foot"), [120, ["mix", "fish"]]],
  ]);
  const casts = {
    fish: [["posthog", "github"], ["stripe", "revenuecat"], ["linear", "appstore"]],
    juggle: [["github", "linear", "posthog"], ["appstore", "googleplay", "revenuecat"]],
    mix: [["appstore", "googleplay"], ["github", "linear"], ["stripe", "posthog"]],
    balance: [["revenuecat", "stripe"], ["googleplay", "posthog"]],
  };
  const turns = { fish: 0, juggle: 0, mix: 0, balance: 0 };
  const buttons = all("[data-show]", dresser);
  let seat, cue, playing, requested, requestExpiry, nextAct = 0;

  // Fit the 240 × 164 performance area above the moving paws. Use the
  // spring position so a new scroll target cannot instantly resize a prop.
  function fit(width, baseline) {
    const [room] = programs.get(seat);
    const unit = Math.min(room / 164, (baseline - 9) / 164, (width - 20) / 240);
    return unit * 120 / current.size;
  }

  function queue(delay) {
    clearTimeout(cue);
    cue = setTimeout(() => {
      if (!seat || playing || reduced.matches || document.hidden || holding || actionTimer) return;
      const [, program] = programs.get(seat);
      const name = requested || program[nextAct++];
      if (!name) return;
      requested = null;
      playing = true;
      cat.dataset.mood = "look";
      const cast = casts[name];
      const keys = cast[turns[name]++ % cast.length];
      if (seat === dresser) {
        for (const button of buttons) button.classList.toggle("performing", button.dataset.show === name);
      }
      const featured = seat === showcase ? keys.map(key => logos.get(key).closest("li")) : [];
      for (const item of featured) item.classList.add("on-stage");
      show.play(name, keys, fit(viewport?.width ?? innerWidth, current.y), () => {
        playing = false;
        for (const item of featured) item.classList.remove("on-stage");
        for (const button of buttons) button.classList.remove("performing");
        if (!actionTimer && !holding) cat.dataset.mood = resting;
        if (!seat) schedule();
        else if (nextAct < programs.get(seat)[1].length) queue(1750);
      });
    }, delay);
  }

  function direct(width, baseline) {
    const settled = Math.hypot(goal.x - current.x, goal.y - current.y) < 6 && Math.abs(goal.size - current.size) < 2;
    const eligible = programs.has(goal.el) && goal.y > 112 && !reduced.matches && !document.hidden;
    if (seat && (!eligible || seat !== goal.el || (!playing && !settled))) {
      clearTimeout(cue);
      seat = null;
      show.end(reduced.matches || document.hidden);
    }
    if (seat && playing) show.resize(fit(width, baseline));
    if (!eligible || !settled || seat || playing || actionTimer || holding) return;
    seat = goal.el;
    nextAct = 0;
    if (!requested || seat === dresser) queue(requested ? 60 : 420);
  }

  function cancelShow() {
    clearTimeout(cue);
    clearTimeout(requestExpiry);
    requested = seat = null;
    show.end(true);
  }

  function requestShow(name) {
    cancelShow();
    clearTimeout(actionTimer);
    actionTimer = null;
    requested = name;
    requestExpiry = setTimeout(() => {
      if (!requested) return;
      requested = seat = null;
      schedule();
    }, 3000);
    schedule();
  }

  document.addEventListener("visibilitychange", () => {
    if (document.hidden) cancelShow();
    else schedule();
  });
  reduced.addEventListener("change", cancelShow);

  function act(mood, duration = 1500) {
    cancelShow();
    clearTimeout(actionTimer);
    cat.dataset.mood = mood;
    actionTimer = setTimeout(() => {
      actionTimer = null;
      cat.dataset.mood = resting;
      schedule();
    }, duration);
  }
  function wake() {
    clearTimeout(napTimer);
    if (!actionTimer && cat.dataset.mood === "nap" && resting !== "nap") cat.dataset.mood = "look";
    napTimer = setTimeout(() => {
      if (!holding && !playing && !actionTimer) cat.dataset.mood = "nap";
    }, 20000);
  }
  addEventListener("pointermove", event => {
    if (reduced.matches || !current || event.pointerType !== "mouse") return;
    const dx = event.clientX - current.x, dy = event.clientY - current.y + current.size * .3;
    const scale = 3 / Math.max(80, Math.hypot(dx, dy));
    cat.style.setProperty("--x", `${dx * scale}px`);
    cat.style.setProperty("--y", `${dy * scale}px`);
  }, { passive: true });
  const scroll = () => { wake(); schedule(); };
  addEventListener("scroll", scroll, { passive: true });
  addEventListener("resize", measure);
  viewport?.addEventListener("resize", schedule);
  viewport?.addEventListener("scroll", schedule);
  reduced.addEventListener("change", schedule);
  addEventListener("keydown", wake);
  addEventListener("pointerdown", wake);
  const observer = new ResizeObserver(measure);
  all("header, main > section, .frame, .dresser, .qa").forEach(el => observer.observe(el));
  document.fonts.ready.then(measure);

  // Each example gets an equal share of the pinned scroll; its bar fills as it passes. Scrolling reads only
  // scrollY against the cached geometry. Without room to pin (span 0), the list and track choose directly.
  function choose(g, index) {
    if (index === g.index) return;
    g.index = index;
    g.items.forEach((item, i) => {
      item.classList.toggle("active", i === index);
      $("button", item).setAttribute("aria-current", i === index ? "step" : "false");
    });
    g.images.forEach((image, i) => {
      image.classList.toggle("active", i === index);
      image.classList.toggle("past", i < index);
      image.setAttribute("aria-hidden", i !== index);
    });
  }
  function fill(g, at) {
    g.items.forEach((item, i) => {
      const value = Math.round(clamp(at - i, 0, 1) * 1000) / 1000;
      if (value === g.fills[i]) return;
      g.fills[i] = value;
      item.style.setProperty("--fill", value);
      g.bars[i].style.setProperty("--fill", value);
    });
  }
  let ticking;
  function progress() {
    ticking = 0;
    for (const g of galleries) {
      if (!g.span) continue;
      const count = g.items.length;
      const at = clamp((scrollY - g.top) / g.span, 0, 1) * count;
      choose(g, Math.min(count - 1, Math.floor(at)));
      fill(g, at);
    }
  }
  function go(g, index) {
    index = clamp(index, 0, g.items.length - 1);
    if (!g.span) {
      choose(g, index);
      fill(g, index + 1);
      return;
    }
    // Land just inside the step so its bar shows it started; html's scroll-behavior animates the trip.
    scrollTo({ top: g.top + (index + .04) * g.span / g.items.length });
  }
  addEventListener("scroll", () => { if (!ticking) ticking = requestAnimationFrame(progress); }, { passive: true });

  for (const g of galleries) {
    choose(g, 0);
    fill(g, 1);
    g.gallery.addEventListener("click", event => {
      const bar = event.target.closest(".track i");
      const item = event.target.closest(".steps button")?.closest("li");
      if (bar || item) go(g, bar ? g.bars.indexOf(bar) : g.items.indexOf(item));
    });

    // A sideways swipe on the phone moves one step. Vertical gestures go straight to the page.
    let start;
    g.phone.onpointerdown = event => {
      if (!event.isPrimary || event.button !== 0) return;
      start = event;
      g.phone.setPointerCapture(event.pointerId);
    };
    g.phone.onpointercancel = () => { start = null; };
    g.phone.onpointerup = event => {
      if (event.pointerId !== start?.pointerId) return;
      const dx = event.clientX - start.clientX;
      const dy = event.clientY - start.clientY;
      start = null;
      if (Math.abs(dx) > Math.max(36, Math.abs(dy) * 1.3)) go(g, g.index + (dx < 0 ? 1 : -1));
    };
  }

  function pressed(button, state) { button.setAttribute("aria-pressed", state); }
  dresser.addEventListener("click", event => {
    const button = event.target.closest("button");
    if (!button) return;
    const { fur, wear, move, show: routine } = button.dataset;
    if (fur) {
      cat.dataset.coat = fur;
      all("[data-fur]").forEach(option => pressed(option, option === button));
    }
    if (wear) {
      if (wear !== "glasses") {
        const other = wear === "sprout" ? "crown" : "sprout";
        cat.classList.remove("with-" + other);
        pressed($(`[data-wear=${other}]`), false);
      }
      pressed(button, cat.classList.toggle("with-" + wear));
    }
    // Bring the chosen look into view if a short screen has scrolled past the perch.
    const top = dresser.getBoundingClientRect().top;
    if (!reduced.matches && (top < 213 || top > innerHeight - 120)) dresser.scrollIntoView({ block: "start" });
    if (routine) return requestShow(routine);
    if (playing && !move) return;
    act(move || "purr", move === "nap" ? 4200 : 1400);
  });

  const refresh = $(".refresh");
  let replay;
  function highlight(active) {
    stage.classList.toggle("updated", active);
    $(".after", stage).setAttribute("aria-hidden", !active);
    $(".screen img", stage).setAttribute("aria-hidden", active);
  }
  highlight(false);
  function refreshDemo() {
    clearTimeout(replay);
    highlight(false);
    act("sniff");
    replay = setTimeout(() => {
      highlight(true);
      act("jump");
      replay = setTimeout(() => highlight(false), 4000);
    }, reduced.matches ? 0 : 680);
  }

  // A normal tap pets the cat or refreshes. A hold becomes a game of chase.
  const dot = document.createElement("i");
  dot.className = "laser";
  dot.hidden = true;
  document.body.append(dot);
  for (const button of [cat, refresh]) {
    let timer, played;
    button.onpointerdown = e => {
      if (e.button !== 0 || !e.isPrimary) return;
      played = false;
      button.setPointerCapture(e.pointerId);
      timer = setTimeout(() => {
        played = holding = true;
        act("purr", 3000);
      }, 420);
    };
    button.onpointermove = e => {
      if (!holding || reduced.matches || !button.hasPointerCapture(e.pointerId)) return;
      dragging = { x: e.clientX, y: e.clientY - 22 };
      dot.hidden = false;
      dot.style.transform = `translate(${e.clientX}px,${e.clientY}px)`;
      schedule();
    };
    button.onpointercancel = button.onlostpointercapture = () => {
      clearTimeout(timer);
      if (!holding) return;
      holding = false;
      dragging = null;
      dot.hidden = true;
      act("purr");
      schedule();
    };
    button.oncontextmenu = e => e.preventDefault();
    button.onclick = e => {
      if (played && e.detail) return;
      if (button === cat) act("purr");
      else refreshDemo();
    };
  }
  document.documentElement.classList.add("js");
  measure();
  document.body.append(cat);
  cat.classList.add("live");
  draw(performance.now());
  wake();
})();
