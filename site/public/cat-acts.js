// Choreography adapted from AskCatAct.swift. The origin is the ledge between
// the paws. One clock drives the whole SVG, including the mark touching a paw.
function createCatShow(cat, logos) {
  const find = selector => cat.querySelector(selector);
  const list = selector => [...cat.querySelectorAll(selector)];
  const actor = find(".actor"), props = find(".props"), hands = list(".hand");
  const marks = list(".mark"), pictures = list(".mark image"), sparks = list(".spark");
  const trails = list(".trail"), grooves = list(".groove"), notes = list(".note");
  const rod = find(".rod"), line = find(".line"), tip = find(".eyelet"), bobber = find(".float");
  const drops = list(".drop"), ripple = find(".ripple"), fader = find(".fader"), levels = list(".level");
  const { sin, cos, PI } = Math;
  const arc = p => 4 * p * (1 - p);
  function ease(t) {
    const p = Math.max(0, Math.min(t, 1));
    return p * p * (3 - 2 * p);
  }
  const pulse = (t, peak, width) => ease(1 - Math.abs(t - peak) / width);
  function pose(node, x, y, angle = 0, scale = 1) {
    node.setAttribute("transform", `translate(${x} ${y}) rotate(${angle}) scale(${scale})`);
  }
  let blend, scale;
  function head(x, y, angle, size, dx, dy, happy = false) {
    pose(actor, x * blend, y * blend, angle * blend, 1 + (size * scale - 1) * blend);
    cat.style.setProperty("--look-x", dx * blend * 3 + "px");
    cat.style.setProperty("--look-y", dy * blend * 3 + "px");
    cat.classList.toggle("grinning", happy);
  }
  function paw(i, x, y, angle) {
    pose(hands[i], (i ? 40 : -40) * (1 - blend) + x * scale * blend, y * scale * blend,
      angle * blend, 1 + (scale - 1) * blend);
  }

  function fish(t) {
    const r = t % 2.4;
    const bite = pulse(r, .36, .11) + pulse(r, .59, .11);
    const pull = ease((r - .75) / .46) - ease((r - 1.74) / .52);
    const tug = pulse(r, .8, .21), jerk = pulse(r, 1.16, .21);
    const x = -49 + 6 * tug - 7 * pull, y = -6 + 5 * tug - 5 * jerk;
    const hx = x + 34, hy = y - 6 - 12 * pull;
    const tx = 56 + 4 * tug - 29 * pull, ty = -77 + 12 * tug + 4 * bite - 45 * pull;
    const fx = tx + 7 * sin(PI * r / 1.2) + 27 * pull + 8 * jerk;
    const fy = -13 + 3 * sin(PI * r / .4) + 6 * bite - 63 * pull - 9 * jerk;
    head(x * scale, y * scale, 8 + 6 * tug - 18 * pull, .97, 1, .75 - 1.6 * pull, pull > .88 && r > 1.32);
    paw(0, x - 24, -2, -15);
    paw(1, hx, hy, 27 - 35 * pull);
    rod.setAttribute("d", `M${hx - 6} ${hy + 6} Q${tx - 28} ${ty - 37} ${tx} ${ty}`);
    line.setAttribute("d", `M${tx} ${ty} Q${tx} ${fy - 26} ${fx} ${fy - 19}`);
    pose(tip, tx, ty);
    pose(bobber, fx, fy - 23, -9 * pull);
    const wave = r % .8 / .8;
    ripple.setAttribute("transform", `translate(57 -3) scale(${.35 + .8 * wave}) translate(-57 3)`);
    ripple.style.opacity = 1 - wave;
    const splash = Math.min(1, Math.max(0, (r - .9) / .63));
    drops.forEach((drop, i) => {
      pose(drop, 56 + (i % 2 ? 1 : -1) * (14 + 6 * i) * splash,
        -4 - (23 + i * 6) * arc(splash), (i % 2 ? 1 : -1) * 24, splash >= 1 ? 0 : sin(PI * splash));
    });
    // The first catch sinks before the second one surfaces.
    const reveal = ease(r / .24) * ease((2.4 - r) / .24);
    marks.forEach((node, i) => pose(node, fx, fy, -13 * pull + 24 * jerk,
      i === Math.floor(t / 2.4) % 2 ? reveal * (1 + .14 * pull) : 0));
    pose(sparks[0], fx + 34, fy - 20, 0, pull);
    pose(sparks[1], fx - 27, fy + 9, 0, jerk * .74);
  }

  // A three-object cascade. Catch outside and scoop inwards before the next throw.
  function toss(t) {
    const side = t % 2.4 < 1.2 ? 1 : -1;
    const beat = t % 1.2;
    const p = Math.min(1, beat), scoop = ease((beat - 1) / .2);
    return { x: side * (-51 + 146 * p - 44 * scoop), y: -22 - 111 * arc(p) + 5 * sin(PI * scoop),
      angle: side * (p - .5) * 47 };
  }
  function juggle(t) {
    const beat = PI * t / .4;
    const sway = sin(beat - 1.2);
    head(3 * sway * scale, (-6 + 2 * cos(2 * beat)) * scale, 6 * sway, .84, sway, -1);
    const tiles = marks.map((node, i) => {
      const time = t + 2.4 + i * .8;
      const a = toss(time - .14), b = toss(time - .07), tile = toss(time);
      trails[i].setAttribute("d", `M${a.x} ${a.y} Q${b.x} ${b.y} ${tile.x} ${tile.y}`);
      pose(node, tile.x, tile.y, tile.angle, .9);
      return tile;
    });
    for (let i = 0; i < 2; i++) {
      const side = i ? 1 : -1;
      let target;
      for (const tile of tiles) {
        if (tile.x * side > 0 && (!target || tile.y > target.y)) target = tile;
      }
      const reach = target ? ease((target.y + 62) / 34) : 0;
      paw(i, side * 42 * (1 - reach) + (target?.x ?? 0) * reach,
        -8 + ((target?.y ?? 0) + 30) * reach, side * (26 - 39 * reach));
      pose(sparks[i], side * 65, -117, 0, pulse((t + i * .4) % .8, .4, .22));
    }
  }

  function balance(t) {
    const r = t % 3.6;
    const sniff = pulse(r, 1.59, .14) + pulse(r, 1.89, .14);
    const inhale = pulse(r, 2.19, .24), sneeze = pulse(r, 2.45, .14);
    const jump = arc(Math.min(1, Math.max(0, (r - 2.38) / .81)));
    const sway = .16 * sin(PI * r / .9) + .14 * sin(PI * r / 1.8) + .12 * sniff - .18 * inhale;
    const x = 7 * sin(PI * r / 1.8);
    const y = -6 - 4 * sniff - 6 * inhale + 7 * sneeze + 4 * pulse(r, 3.2, .11);
    const stack = cat.classList.contains("with-crown") || cat.classList.contains("with-sprout") ? 91 : 72;
    head(x * scale, y * scale, sway * 50, .81, -sway * 2, -1, sneeze > .38 || r > 3.23);
    for (let i = 0; i < 2; i++) {
      const s = i ? 1 : -1, height = stack + i * 34;
      pose(marks[i], x + height * sin(sway) + s * jump * 56,
        y - height * cos(sway) - jump * (i ? 15 : 35), sway * 57 + s * jump * 32, .84);
      paw(i, s * (34 + 22 * jump), -1 - jump * (i ? 28 : 18) - 7 * sin(sway * 3) * s, s * (16 - jump * 44));
      pose(sparks[i], s * 79, -62 - i * 23, 0, jump);
    }
  }

  function mix(t) {
    const phase = t * PI / .45;
    const bob = Math.pow((1 + cos(2 * phase)) / 2, 2);
    const scratch = pulse(t % 3.6, 1.33, .44) * sin(phase * 4);
    const sway = sin(phase);
    head(5 * sway * scale, (-45 + 6 * bob) * scale, 7 * sway + 5 * cos(phase * 2), .93, sway, .8, sin(phase / 2) > .75);
    pose(fader, 0, -22 + 9 * sway);
    for (let i = 0; i < 2; i++) {
      const side = i ? 1 : -1;
      const spin = phase * 24 + side * scratch * 58;
      pose(marks[i], side * 45, -25, spin, .81);
      pose(grooves[i], 0, 0, spin);
      const press = (1 + side * sway) / 2;
      paw(i, side * 60 + 9 * scratch, -56 + 17 * press + 3 * bob, side * (22 - 44 * press));
      const p = (t / 1.8 + i * .5) % 1;
      pose(notes[i], side * (66 + p * 30), -83 - p * 48, side * 18, sin(PI * p));
      pose(sparks[i], side * 95, -48, 0, .7 * Math.abs(scratch));
    }
    levels.forEach((level, i) => {
      const height = 7 + 24 * (.5 + .5 * sin(phase * 2 + i * 1.2));
      const x = 58 + (i % 5) * 9;
      level.setAttribute("d", `M${x} -60v-${height}`);
    });
  }

  const routines = { fish, juggle, balance, mix };
  const durations = { fish: 4.8, juggle: 4.8, mix: 3.6, balance: 3.6 };
  let active, start, last, frame, ending, completed;

  function stop() {
    cancelAnimationFrame(frame);
    active = null;
    cat.removeAttribute("data-act");
    cat.classList.remove("grinning");
    actor.removeAttribute("transform");
    hands.forEach((hand, i) => pose(hand, i ? 40 : -40, 0));
    props.style.opacity = 0;
    completed();
  }

  function render(now) {
    const t = (now - start) / 1000;
    if (t >= ending) return stop();
    frame = requestAnimationFrame(render);
    if (now - last < 1000 / 30 - 1) return;
    last = now;
    blend = ease(t / .32) * ease((ending - t) / .32);
    props.style.opacity = blend;
    pose(props, 0, 0, 0, scale * (.8 + .2 * blend));
    routines[active](t);
  }

  return {
    play(name, keys, factor, done) {
      active = name;
      scale = factor;
      completed = done;
      start = performance.now();
      last = -Infinity;
      ending = durations[name];
      cat.dataset.act = name;
      marks.forEach((node, i) => {
        node.style.display = i < keys.length ? "" : "none";
        if (i < keys.length) pictures[i].setAttribute("href", logos.get(keys[i]).src);
      });
      render(start);
    },
    resize(factor) { scale = factor; },
    end(immediate = false) {
      if (!active) return;
      if (immediate) stop();
      else ending = Math.min(ending, (performance.now() - start) / 1000 + .32);
    },
  };
}
