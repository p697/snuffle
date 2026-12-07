// Mirrors the app's paper, ink, strip and lemon palette from ios/Snuffle/Design/Theme.swift.
export const styles = `
:root {
  color-scheme: light dark;
  --paper: #f4f4f1; --card: #fff; --ink: #121210; --secondary: #55554f;
  --line: #e4e4de; --track: #ebebe5; --accent: #ffdd33; --on-accent: #121210;
  --good: #0b7a43; --good-soft: #e3f3ea; --bad: #8c2413; --bad-soft: #fbe3dd;
  --strip: #121210; --strip-text: #fff; --strip-muted: #b9b9b0; --bar: #797972;
}
@media (prefers-color-scheme: dark) {
  :root {
    --paper: #0e0e0c; --card: #1a1a17; --ink: #f4f4f1; --secondary: #b9b9b0;
    --line: #2e2e29; --track: #262622; --good: #6fd69b; --good-soft: #16301f;
    --bad: #ffc2b5; --bad-soft: #3a1a14; --strip: #f4f4f1; --strip-text: #121210;
    --strip-muted: #55554f; --bar: #888880;
  }
}
* { box-sizing: border-box }
body { margin: 0; background: var(--paper); color: var(--ink); font: 14px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif }
a { color: inherit; text-underline-offset: 3px }
a:hover { text-decoration-thickness: 2px }
:focus-visible { outline: 2px solid currentColor; outline-offset: 3px }
.skip { position: fixed; left: 1rem; top: -8rem; z-index: 3; padding: 10px; background: var(--card) }
.skip:focus { top: 1rem }
.shell { display: grid; grid-template-columns: 210px minmax(0,1fr); min-height: 100vh }
aside { position: sticky; top: 0; height: 100dvh; overflow-y: auto; display: flex; flex-direction: column; padding: 30px 16px 18px; background: var(--card); border-right: 1px solid var(--line) }
.brand { display: inline-flex; align-items: center; gap: 11px; text-decoration: none }
aside .brand { margin: 0 8px 30px }
.mark { display: grid; place-items: center; width: 44px; height: 44px; border-radius: 14px; background: var(--accent); flex: none }
.wordmark { font-size: 23px; line-height: 1; letter-spacing: -.055em; font-weight: 850 }
.wordmark small { display: block; margin-top: 6px; font-size: 11px; letter-spacing: .08em; color: var(--secondary) }
.nav-label { display: block; color: var(--secondary); font-size: 11px; font-weight: 700; margin: 18px 12px 6px }
.navigation a { display: flex; align-items: center; gap: 12px; padding: 10px 12px; border-radius: 10px; text-decoration: none; font-weight: 600; color: var(--secondary) }
.navigation a:hover, .section-links a:hover { background: var(--track) }
.section-links a[aria-current], .navigation a[aria-current], .navigation a[aria-current]:hover { color: var(--on-accent); background: var(--accent) }
aside > form { margin-top: auto; padding-top: 24px }
main { width: 100%; max-width: 1490px; margin-inline: auto; padding: clamp(24px,3.4vw,54px); min-width: 0; overflow-wrap: anywhere }
.page-heading { display: flex; align-items: center; justify-content: space-between; gap: 16px; margin-bottom: 22px }
h1, h2 { line-height: 1.2; font-weight: 850 }
h1 { margin: 0; font-size: clamp(30px,3vw,44px); letter-spacing: -.045em }
h2 { margin: 30px 0 12px; font-size: 20px; scroll-margin-top: 16px }
.back { display: inline-block; margin-bottom: 7px; color: var(--secondary); font-weight: 600; text-decoration: none }
.lookup { display: flex; align-items: center; gap: 6px; border: 1px solid var(--line); background: var(--card); padding: 3px 5px 3px 12px; border-radius: 30px; color: var(--secondary) }
.lookup input { min-width: 0; width: 10em; border: 0; padding: 5px; background: transparent }
.lookup button { background: var(--track); color: var(--ink); min-height: 32px; padding: 4px 10px }
.muted, .empty { color: var(--secondary) }
.bad { color: var(--bad) } .good { color: var(--good) }
.overview-filters, .today-line { display: flex; align-items: center; flex-wrap: wrap; gap: 8px 18px }
.overview-filters { justify-content: space-between }
.overview-filters .section-links { margin: 0 }
.overview-panels { display: grid; grid-template-columns: minmax(0,2fr) minmax(200px,1fr); gap: 12px; margin: 12px 0 }
.activity, .budget { display: grid; gap: 18px; padding: clamp(18px,2vw,30px); border-radius: 18px }
.activity { background: var(--card); border: 1px solid var(--line); align-content: center; gap: 22px; --gold: #9d7414 }
@media (prefers-color-scheme: dark) { .activity { --gold: #dbbc51 } }
.budget { background: var(--card); border: 1px solid var(--line); gap: 10px }
.budget h2 { margin: 0; font-size: 16px }
.budget .card { border: 0; border-radius: 0; padding: 0 }
.budget a { font-size: 12px; justify-self: start }
.trend { margin: 0; min-width: 0 }
.trend figcaption { display: flex; align-items: baseline; justify-content: space-between; margin-bottom: 13px; font-weight: 700 }
.trend small, .scale, .axis, .readout time { color: var(--secondary); font: 11px/1.3 ui-monospace,monospace }
.trend-grid { display: grid; grid-template-columns: 6ch minmax(0,1fr); gap: 5px 10px }
.scale { display: flex; flex-direction: column; align-items: flex-end; justify-content: space-between }
.plot { position: relative; display: flex; height: 130px; isolation: isolate; border-bottom: 1px solid var(--line);
  background: repeating-linear-gradient(to top,transparent 0 calc(50% - 1px),var(--line) calc(50% - 1px) 50%) }
.plot a { flex: 1; min-width: 0; display: flex; align-items: end; justify-content: center; text-decoration: none }
.trend-cost i { width: 65%; max-width: 28px; height: var(--value); background: var(--gold); border-radius: 3px 3px 0 0 }
.trend-runs .plot { height: 52px }
.run-line { position: absolute; inset: 0; width: 100%; height: 100%; overflow: visible; pointer-events: none }
.run-line polyline { fill: none; stroke: var(--secondary); stroke-width: 2; stroke-linejoin: round; vector-effect: non-scaling-stroke }
.trend-runs i { position: relative; bottom: var(--value); width: 7px; height: 7px; border-radius: 50%; transform: translateY(50%); opacity: 0; background: var(--ink) }
.plot a:is(:hover,:focus-visible) { background: color-mix(in srgb,var(--gold) 16%,transparent) }
.plot a:is(:hover,:focus-visible) i { background: var(--ink); opacity: 1 }
.readout { position: absolute; z-index: 1; pointer-events: none; display: none; width: 152px;
  left: clamp(0px,calc(var(--x) - 76px),calc(100% - 152px)); bottom: calc(100% + 4px);
  background: var(--ink); color: var(--card); border-radius: 10px; padding: 9px 12px; box-shadow: 0 3px 12px #0003; font-size: 12px }
.readout time { color: inherit; opacity: .75; margin-bottom: 3px }
.readout > span { display: flex; justify-content: space-between; font-variant-numeric: tabular-nums }
.plot a:hover .readout, .plot:not(:has(a:hover)) a:focus-visible .readout { display: grid }
.axis { position: relative; grid-column: 2; height: 15px }
.axis span { position: absolute; left: var(--x); transform: translateX(-50%); white-space: nowrap }
.axis span:first-child { transform: none; left: 0 }
.axis span:last-child { transform: translateX(-100%); left: 100% }
.cards, .pair { display: grid; gap: 12px }
.cards { grid-template-columns: repeat(auto-fit,minmax(min(170px,100%),1fr)) }
.metrics { grid-template-columns: repeat(4,minmax(0,1fr)); margin-top: 12px }
.card, .empty, .scroll, .facts, .controls, details, pre { border: 1px solid var(--line); background: var(--card); border-radius: 16px }
.card { display: flex; flex-direction: column; padding: 17px; font-weight: 650; gap: 4px }
.card b { display: block; font-size: clamp(23px,2.4vw,38px); line-height: 1.2; font-weight: 800; letter-spacing: -.045em; font-variant-numeric: tabular-nums }
.card small { font-size: 12px; font-weight: 500; margin-top: auto }
.meter { display: block; background: var(--track); border-radius: 4px; overflow: hidden; height: 4px; margin: 3px 0 }
.meter i { display: block; height: 100%; background: var(--ink) }
.policy-strip { display: flex; align-items: center; gap: 14px; font-size: 13px; margin: 14px 2px }
.policy-strip a { text-decoration: none; border-bottom: 1px solid var(--line) }
.pair { grid-template-columns: repeat(2,minmax(0,1fr)) }
.scroll { overflow-x: auto; max-width: 100% }
table { border-collapse: collapse; width: 100%; font-variant-numeric: tabular-nums }
th, td { text-align: left; padding: 10px 14px; white-space: nowrap; border-bottom: 1px solid var(--line); vertical-align: middle }
th { font-size: 12px; color: var(--secondary); background: color-mix(in srgb,var(--paper) 65%,var(--card)) }
tr:last-child td { border-bottom: 0 } tbody tr:hover { background: var(--paper) }
td a { font-weight: 600 }
.wrap { white-space: normal; min-width: 130px; max-width: 470px }
.empty { padding: 22px 16px; margin: 0 }
.facts { margin: 0; padding: 4px 18px }
.facts div { display: grid; grid-template-columns: minmax(108px,24%) 1fr; gap: 12px; padding: 10px 0; border-bottom: 1px solid var(--line) }
.facts div:last-child { border: 0 } dt { color: var(--secondary) } dd { margin: 0 }
.status { display: inline-block; padding: 3px 9px; border-radius: 20px; background: var(--track); font-weight: 650; font-size: 12px }
.status.good { background: var(--good-soft) } .status.bad { background: var(--bad-soft) }
details { margin: 12px 0; padding: 13px 16px }
summary { cursor: pointer; font-weight: 700 }
details[open] > summary { margin-bottom: 12px }
.daily { margin-top: 24px }
.section-links { display: flex; flex-wrap: wrap; gap: 5px; margin: 4px 0 20px }
.section-links a { padding: 6px 12px; border: 1px solid var(--line); border-radius: 24px; background: var(--card); text-decoration: none; font-weight: 650 }
.filters, .inline { display: flex; flex-wrap: wrap; align-items: end; gap: 8px }
.filters { margin: 12px 0 } .inline { flex-wrap: nowrap; align-items: center }
.controls { padding: 14px }
label { display: grid; gap: 4px; font-size: 12px; color: var(--secondary); font-weight: 600 }
input, select, textarea { font: inherit; font-size: 14px; padding: 7px 10px; border: 1px solid var(--line); border-radius: 8px; background: var(--card); color: var(--ink); max-width: 100% }
input[type=number] { width: 110px } input, select { min-height: 36px }
button { border: 0; border-radius: 99px; min-height: 36px; padding: 7px 16px; cursor: pointer; font: inherit; font-weight: 650; background: var(--ink); color: var(--paper) }
button:hover { filter: contrast(.84) }
button.link { background: transparent; color: var(--secondary) }
button.danger { background: var(--bad-soft); color: var(--bad) }
textarea, pre { width: 100%; font: 13px/1.6 ui-monospace,Menlo,monospace; padding: 16px }
textarea { min-height: 390px; resize: vertical } pre { overflow-x: auto; white-space: pre-wrap; overflow-wrap: anywhere }
.note, .notice { border-radius: 12px; padding: 12px 16px; margin-bottom: 14px }
.note { color: var(--bad); background: var(--bad-soft) } .notice { color: var(--good); background: var(--good-soft) }
ul { margin: 6px 0; padding-left: 20px }.step { padding-left: 16px; border-left: 3px solid var(--line); margin: 12px 0 }
.feedback-note { margin: 0; padding: 12px 16px; border-left: 4px solid var(--accent); background: var(--card) }
.standalone { display: grid; place-items: center; min-height: 100svh }
.auth-card { padding: clamp(24px,5vw,44px); width: min(100%,430px); background: var(--card); border: 1px solid var(--line); border-radius: 24px }
.auth-card .brand { margin-bottom: 32px }
.auth-card h1 { margin-bottom: 16px }
.auth-card button { background: var(--accent); color: var(--on-accent); width: 100%; margin-top: 12px }
.settings-entry, .editor, .route-card { background: var(--card); border: 1px solid var(--line); border-radius: 16px; padding: 18px 20px }
.settings-entry, .section-heading, .route-card header, .route-arm, .editor-actions, .cost-strip { display: flex; align-items: center; justify-content: space-between; gap: 14px; flex-wrap: wrap }
.settings-entry { text-decoration: none; margin-bottom: 16px }
.settings-entry:hover, .action:hover { background: var(--track) }
.settings-entry b, .route-card h3 { font-size: 17px; margin: 0 }
.settings-entry small, .route-arm small { display: block; color: var(--secondary) }
.section-heading { margin: 28px 0 14px } .section-heading.first { margin-top: 0 }
.section-heading h2, .editor h2 { margin: 0 }
.route-price, .valve small { display: block; color: var(--secondary); margin-top: 4px }
.valve { display: flex; flex-wrap: wrap; align-items: center; gap: 10px 18px; padding: 14px 0; border-top: 1px solid var(--line) }
.valve > div { flex: 1 1 240px } .valve .inline { max-width: 100% } .valve input { min-width: 0 }
.route-grid { display: grid; grid-template-columns: repeat(auto-fit,minmax(min(290px,100%),1fr)); gap: 12px }
.route-card small, .cost-strip small { font-size: 12px }
.route-card header small { color: var(--secondary) }
.route-arm { margin-top: 12px; border-top: 1px solid var(--line); padding-top: 12px }
.model-name { font-size: 19px; letter-spacing: -.025em }
.action { display: inline-flex; align-items: center; min-height: 40px; padding: 6px 13px; background: var(--paper); border: 1px solid var(--line); border-radius: 24px; font-weight: 650; text-decoration: none }
.cost-strip { border-radius: 16px; background: var(--strip); color: var(--strip-text); padding: 18px 22px; margin-bottom: 12px }
.cost-strip strong { display: block; font-size: 34px; font-variant-numeric: tabular-nums; line-height: 1.25 }
.cost-strip p { margin: 0; color: var(--strip-muted) }
.editor { max-width: 620px } .editor h2 { margin-bottom: 6px; font-size: 15px }
.editor form { margin-top: 20px; padding-top: 18px; border-top: 1px solid var(--line) }
.editor select { width: 100%; min-height: 42px } .editor-actions { justify-content: start }
.editor-actions button { background: var(--accent); color: var(--on-accent); min-height: 42px }
@media (max-width: 1080px) {
  .shell { grid-template-columns: 164px minmax(0,1fr) }
  aside { padding-inline: 10px } .metrics { grid-template-columns: repeat(2,minmax(0,1fr)) }
}
@media (max-width: 720px) {
  .shell { display: block }
  aside { position: static; height: auto; display: grid; grid-template-columns: 1fr auto; gap: 12px; padding: 14px 16px 8px; border: 0; border-bottom: 1px solid var(--line) }
  aside .brand { margin: 0 } aside > form { grid-column: 2; grid-row: 1; margin: auto 0; padding: 0 }
  .mark { width: 36px; height: 36px; border-radius: 11px } .mark svg { width: 27px }
  .wordmark { font-size: 20px } .wordmark small { margin-top: 3px }
  .navigation { grid-column: 1 / -1; display: grid; grid-template-columns: repeat(7,minmax(0,1fr)); gap: 2px }
  .nav-group { display: contents } .nav-label { display: none }
  .navigation a { flex-direction: column; gap: 3px; padding: 6px 0; font-size: 12px }
  main { padding: 20px 14px 48px } .page-heading { margin-bottom: 16px }
  .lookup { gap: 2px } .lookup input { width: 8em; font-size: 12px }
  .overview-panels { grid-template-columns: minmax(0,1fr) }
  .plot { height: 110px } .pair { grid-template-columns: minmax(0,1fr) }
  .card { padding: 14px } .cards { gap: 8px } th, td { padding: 9px 11px }
}
`;
