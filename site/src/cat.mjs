// A subset of the wardrobe, using CatGeometry.swift's paths and CatFace.swift's daylight palette.
// Keep the ears, eyes and paws separate so they move independently, even with accessories on.
const paths = {
  face: "M50 30L70 30C92.09 30 110 42.54 110 58L110 64C110 85.78 93 97 60 97C27 97 10 85.78 10 64L10 58C10 42.54 27.91 30 50 30Z",
  leftEar: "M17 54C15.5 40 17.5 25 22 15C24.2 10 29.2 9.2 32.6 12.4C40.5 19.8 48 27.5 54 35Z",
  chubbyFace: "M50 31L70 31C94 31 113 43 114 59L114 66C114 88 95 98 60 98C25 98 6 88 6 66L6 59C7 43 26 31 50 31Z",
  chubbyLeftEar: "M17 52C16 40 18 28 23 19C26 14.5 32 14 36 17C43 22.5 49 28.5 54 35Z",
  fluffyFace: "M50 30L70 30C92 30 109 42 110 56C115 61 116 66 111 69C115 74 113 80 106 82C97 93 81 97 60 97C39 97 23 93 14 82C7 80 5 74 9 69C4 66 5 61 10 56C11 42 28 30 50 30Z",
  bicolorBlaze: "M60 44C52 54 34 65 2 72L2 102L118 102L118 72C86 65 68 54 60 44Z",
  calicoOrange: "M0 24L58 24C56 42 46 54 34 60C20 66 10 66 0 64ZM33 84C33 87.87 28.08 91 22 91C15.92 91 11 87.87 11 84C11 80.13 15.92 77 22 77C28.08 77 33 80.13 33 84Z",
  calicoBlack: "M68 24L120 24L120 74C106 72 95 66 86 58C76 48 70 36 68 24Z",
  tabbyStripes: "M49 30L52 43M60 29L60 44M71 30L68 43M42 33Q46 39 50 43M78 33Q74 39 70 43M8 64L22 66M9 73L23 73M112 64L98 66M111 73L97 73",
  ragdollMask: "M0 26L60 26L60 45C54 53 48 64 42 74C30 76 16 72 0 62ZM120 26L60 26L60 45C66 53 72 64 78 74C90 76 104 72 120 62Z",
  ragdollBlaze: "M60 39L47 68C43 75 30 82 14 86L14 102L106 102L106 86C90 82 77 75 73 68Z",
  leftEarTuft: "M27 36Q34 31 39 36M30 30Q37 26 42 32",
  nose: "M55.5 75L64.5 75L60 80.5Z",
  crown: "M43 32L40 12L52 21L60 8L68 21L80 12L77 32Z",
  sproutStem: "M60 31Q60 19 60 14",
  sproutLeaves: "M60 18C52 18 43 13 44 6C52 5 59 10 60 18ZM60 16C68 16 77 10 75 3C67 2 61 8 60 16Z",
  roundGlasses: "M54.5 61C54.5 69.01 48.01 75.5 40 75.5C31.99 75.5 25.5 69.01 25.5 61C25.5 52.99 31.99 46.5 40 46.5C48.01 46.5 54.5 52.99 54.5 61ZM94.5 61C94.5 69.01 88.01 75.5 80 75.5C71.99 75.5 65.5 69.01 65.5 61C65.5 52.99 71.99 46.5 80 46.5C88.01 46.5 94.5 52.99 94.5 61ZM54.5 60Q60 57 65.5 60M12 58L25.5 59M94.5 59L108 58",
};

export const coats = ["black", "orange", "blue", "calico", "ragdoll"];
export const accessories = ["glasses", "sprout", "crown"];

const shapes = {
  black: [paths.face, paths.leftEar],
  orange: [paths.chubbyFace, paths.chubbyLeftEar, `<ellipse cx="60" cy="83" rx="25" ry="15" fill="#fce8d0"/>
    <path d="${paths.tabbyStripes}" fill="none" stroke="#b35312" stroke-width="3.4"/>`],
  blue: [paths.chubbyFace, paths.chubbyLeftEar, `<path d="${paths.bicolorBlaze}" fill="#f7f6f2"/>`],
  calico: [paths.face, paths.leftEar, `<path d="${paths.calicoOrange}" fill="#ec8c37"/><path d="${paths.calicoBlack}" fill="#23221f"/>`],
  ragdoll: [paths.fluffyFace, paths.leftEar, `<path d="${paths.ragdollMask}" fill="#6d5242"/><path d="${paths.ragdollBlaze}"/>`],
};

function fur(coat) {
  const [face, ear, markings = ""] = shapes[coat];
  const tuft = coat === "ragdoll" ? `<path d="${paths.leftEarTuft}" stroke="#faf8f4" fill="none" stroke-width="2.5"/>` : "";
  const ears = ["left", "right"].map((side) => `<g transform="${side === "right" ? "translate(120 0) scale(-1 1)" : ""}">
    <g class="ear ${side}"><path d="${ear}" fill="var(--${side}, var(--fur))" stroke="#121210" stroke-width="5"/>${tuft}</g></g>`).join("");
  return `<g class="coat-${coat}" fill="var(--fur)">
    ${ears}<path d="${face}"/>
    ${markings && `<clipPath id="mask-${coat}"><path d="${face}"/></clipPath><g clip-path="url(#mask-${coat})">${markings}</g>`}
    <path d="${face}" stroke="#121210" stroke-width="4" fill="none"/>
  </g>`;
}

const eye = (x) => `<g transform="translate(${x} 61)" fill="var(--${x === 40 ? "iris" : "other"},var(--iris))">
  <g class="open"><rect x="-7.5" y="-10.5" width="15" height="21" rx="7.5" stroke="var(--liner)" stroke-width="2"/>
    <g class="gaze"><ellipse rx="2.6" ry="6.6" fill="#121210"/><circle cx="-1.4" cy="-3" r="1.25" fill="white"/></g>
  </g>
  <path class="happy" d="M-7 3 Q0 -8 7 3" stroke="var(--lid)" stroke-width="4.5" fill="none"/>
  <path class="sleep" d="M-7 1 Q0 7 7 1" stroke="var(--lid)" stroke-width="4.5" fill="none"/>
</g>`;
const paw = (x) => `<g class="hand" transform="translate(${x - 60} 0)">
  <g class="paw ${x === 20 ? "left" : "right"}-paw"><rect x="-11" y="-8" width="22" height="16" rx="7.8" stroke="#121210" stroke-width="2.8" fill="var(--${x === 20 ? "paw" : "second"},var(--paw))"/>
    <path d="M-3 6v-4M3 6v-4" stroke="var(--toe)" stroke-width="1.6"/></g>
</g>`;

// The same three marks move between the paws, fishing line and turntables.
// All coordinates here are relative to the middle of the ledge.
export const acts = ["fish", "juggle", "mix", "balance"];

const repeat = (n, draw) => Array.from({ length: n }, (_, i) => draw(i)).join("");
const star = '<path class="spark" d="M0 -10 Q1 -1 8 0 Q1 1 0 10 Q-1 1 -8 0 Q-1 -1 0 -10" fill="#ffde39" stroke="#121210" stroke-width="1.6"/>';
const headphones = `<g class="phones" stroke="#121210" stroke-width="3">
    <path d="M5 63C2 -7 118 -7 115 63" stroke-width="10" fill="none"/>
    <path d="M5 63C2 -7 118 -7 115 63" stroke-width="4" stroke="#ff793e" fill="none"/>
    ${[0, 1].map(i => `<g transform="translate(${i ? 112 : 8} 63) rotate(${i ? -9 : 9})">
      <rect x="-10" y="-18" width="20" height="36" rx="9" fill="#ff793e"/>
      <rect x="-5" y="-11" width="10" height="22" rx="5" fill="#ffde39"/></g>`).join("")}
  </g>`;

function props() {
  const deck = x => `<g transform="translate(${x} -25)">
    <circle r="30" fill="#141410" stroke="#121210" stroke-width="2"/>
    <circle r="25" fill="none" stroke="#77766e" stroke-width="1.2"/>
    <circle r="22" fill="none" stroke="#55554b"/>
    <path class="groove" d="M-26 -6A27 27 0 0 1 -11 -25M26 6A27 27 0 0 1 11 25" fill="none" stroke="#fff" stroke-width="3"/>
  </g>`;
  return `<g class="props">
    <g class="fishing" stroke="#121210" fill="none">
      <ellipse cx="57" cy="-2" rx="49" ry="5" fill="#60c9f7" stroke="none"/>
      <ellipse class="ripple" cx="57" cy="-3" rx="38" ry="5" stroke="#1579ae" stroke-width="2"/>
      <path class="rod" stroke-width="5"/><path class="line" stroke-width="2"/>
      <circle class="eyelet" r="4" fill="#ffdc33" stroke-width="2"/>
      <g class="float"><rect x="-4" y="-7" width="8" height="14" rx="4" fill="white" stroke-width="2"/>
        <path d="M-4 0V-3a4 4 0 0 1 8 0V0Z" fill="#ff633e" stroke="none"/></g>
      ${repeat(6, () => '<ellipse class="drop" rx="2.6" ry="4.6" fill="#27b5fa" stroke="none"/>')}
    </g>
    <g class="decks">
      <rect x="-85" y="-48" width="170" height="53" rx="12" fill="#383833" stroke="#121210" stroke-width="4"/>
      ${deck(-45)}${deck(45)}
      <rect x="-9" y="-38" width="18" height="31" rx="4" fill="#111"/>
      <path d="M0 -33V-12" stroke="#888" stroke-width="2"/>
      <rect class="fader" x="-8" y="-3" width="16" height="6" rx="2" fill="#ffdc33"/>
      ${repeat(2, i => `<g transform="translate(${i ? 1 : -1} 0) scale(${i ? 1 : -1} 1)">
        ${repeat(5, j => `<path class="level" d="M${58 + j * 9} 0v-1" stroke="${["#ff7858","#ff9950","#ffc032","#75dfa6","#5ec4fc"][j]}" stroke-width="6"/>`)}
      </g>`)}
      ${repeat(2, i => `<path class="note" d="M-2 2V-12L9 -15V-9L2 -7V6C2 14 -13 14 -12 7Q-11 1 -2 2Z" fill="${i ? "#ffdc33" : "#ff8051"}" stroke="#121210" stroke-width="2.5"/>`)}
    </g>
    ${repeat(3, () => '<path class="trail" fill="none" stroke="#f59d35" stroke-width="3.5"/>')}
    <g class="marks">${repeat(3, () => `<g class="mark">
      <rect x="-19" y="-17" width="38" height="38" rx="11" fill="#121210"/>
      <rect x="-19" y="-19" width="38" height="38" rx="11" fill="white" stroke="#121210" stroke-width="2.6"/>
      <image x="-14" y="-14" width="28" height="28"/>
    </g>`)}</g>
    ${star}${star}
  </g>`;
}

export function cat(label, live = false) {
  return `<button type="button" class="kitty" data-coat="black" aria-label="${label}">
    <svg viewBox="0 0 120 108" aria-hidden="true" stroke-linejoin="round" stroke-linecap="round">
      <g transform="translate(60 96)">
      <g class="actor"><g transform="translate(-60 -96)"><g class="bob"><g class="face">
        ${coats.map(fur).join("")}
        ${eye(40)}${eye(80)}
        <path class="nose" d="${paths.nose}" stroke="var(--liner, var(--nose))" fill="var(--nose)" stroke-width="1.6"/>
        <g class="glasses" fill="none" stroke="var(--rim)" stroke-width="2.7"><path d="${paths.roundGlasses}"/></g>
        <g class="sprout" stroke="#121210" stroke-width="2.5"><path d="${paths.sproutStem}"/><path d="${paths.sproutLeaves}" fill="#7cf0a8"/></g>
        <g class="crown" fill="#ffdc33" stroke="#121210" stroke-width="2.5">
          <path d="${paths.crown}"/><circle cx="40" cy="11" r="2.6"/><circle cx="60" cy="7" r="2.8"/><circle cx="80" cy="11" r="2.6"/>
        </g>
        ${live ? headphones : ""}
      </g></g></g></g>
      ${live ? props() : ""}
      ${paw(20)}${paw(100)}
      </g>
      <path class="love" fill="#ff6363" stroke="#121210" stroke-width="2" d="M101 16C85 7 93 -3 101 4C109 -3 117 7 101 16Z"/>
      <path class="zzz" fill="none" stroke="#121210" stroke-width="3" d="M95 12h7l-7 9h7m4-21h11l-11 13h11"/>
    </svg></button>`;
}
