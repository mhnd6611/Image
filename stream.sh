#!/usr/bin/env bash
set -Eeuo pipefail

# ------------------------------------------------------------
# DRB7H animated scene -> Xvfb/Chromium -> FFmpeg -> Restream
# The HTML scene is generated at runtime; no repository HTML is needed.
# ------------------------------------------------------------

log() { printf '[%s] %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')" "$*"; }
die() { log "ERROR: $*"; exit 1; }

: "${RESTREAM_KEY:?Add a freshly rotated Restream key as the RESTREAM_KEY GitHub Actions secret.}"

# Do not print or expose the stream key in logs.
if [[ "$RESTREAM_KEY" == *$'\n'* || "$RESTREAM_KEY" == *$'\r'* ]]; then
  die "RESTREAM_KEY contains an invalid line break."
fi

WIDTH="${VIDEO_WIDTH:-1920}"
HEIGHT="${VIDEO_HEIGHT:-1080}"
FPS="${VIDEO_FPS:-30}"
DURATION_SECONDS="${STREAM_DURATION_SECONDS:-10800}" # 180 minutes
RETRY_DELAY="${RETRY_DELAY_SECONDS:-5}"
MAX_FAST_FAILURES="${MAX_FAST_FAILURES:-20}"
DISPLAY_NUMBER="${XVFB_DISPLAY:-:99}"
HTTP_PORT="${SCENE_HTTP_PORT:-8765}"
AUDIO_URL="${AUDIO_URL:-https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3}"
RESTREAM_RTMP_URL="${RESTREAM_RTMP_URL:-rtmp://live.restream.io/live}"

[[ "$WIDTH" =~ ^[0-9]+$ && "$HEIGHT" =~ ^[0-9]+$ && "$FPS" =~ ^[0-9]+$ ]] || die "Invalid video dimensions or FPS."
[[ "$DURATION_SECONDS" =~ ^[0-9]+$ && "$DURATION_SECONDS" -gt 0 ]] || die "STREAM_DURATION_SECONDS must be a positive integer."
[[ "$RETRY_DELAY" =~ ^[0-9]+$ && "$RETRY_DELAY" -ge 1 ]] || die "RETRY_DELAY_SECONDS must be at least 1."

for cmd in ffmpeg ffprobe Xvfb xdpyinfo curl python3 node fc-cache; do
  command -v "$cmd" >/dev/null 2>&1 || die "Required command not found: $cmd (the workflow installs it)."
done

PLAYWRIGHT_NODE_MODULES="${PLAYWRIGHT_NODE_MODULES:-}"
[[ -n "$PLAYWRIGHT_NODE_MODULES" && -d "$PLAYWRIGHT_NODE_MODULES/playwright" ]] || \
  die "Playwright is missing. Run the workflow's setup step before stream.sh."

RTMP_TARGET="${RESTREAM_RTMP_URL%/}/${RESTREAM_KEY}"
WORK_DIR="$(mktemp -d -t respect-stream.XXXXXX)"
AUDIO_FILE="$WORK_DIR/loop-audio.mp3"
READY_FILE="$WORK_DIR/browser.ready"
START_FILE="$WORK_DIR/broadcast.start"
BROWSER_LOG="$WORK_DIR/browser.log"
HTTP_LOG="$WORK_DIR/http.log"
XVFB_LOG="$WORK_DIR/xvfb.log"

XVFB_PID=""
HTTP_PID=""
BROWSER_PID=""
FFMPEG_PID=""

cleanup() {
  set +e
  log "Stopping local scene services..."
  if [[ -n "$FFMPEG_PID" ]] && kill -0 "$FFMPEG_PID" 2>/dev/null; then
    kill -INT "$FFMPEG_PID" 2>/dev/null
    wait "$FFMPEG_PID" 2>/dev/null
  fi
  for pid in "$BROWSER_PID" "$HTTP_PID" "$XVFB_PID"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
    fi
  done
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log "Refreshing Arabic font cache..."
fc-cache -f >/dev/null 2>&1 || true

# Runtime-only HTML scene. The two requested Arabic phrases are kept verbatim.
cat > "$WORK_DIR/index.html" <<'HTML'
<!doctype html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<meta name="color-scheme" content="dark">
<title>DRB7H Live Scene</title>
<style>
  :root {
    --purple: #8B5CF6;
    --purple-soft: rgba(139,92,246,.22);
    --ink: #07070D;
    --white: #F8F7FF;
    --muted: #B7B2C8;
  }
  * { box-sizing: border-box; }
  html, body { width: 100%; height: 100%; margin: 0; overflow: hidden; background: var(--ink); }
  body {
    position: relative;
    color: var(--white);
    font-family: "Noto Sans Arabic", "Noto Naskh Arabic", Tahoma, sans-serif;
    -webkit-font-smoothing: antialiased;
    text-rendering: optimizeLegibility;
  }
  .backdrop {
    position: absolute; inset: 0;
    background:
      radial-gradient(ellipse at 50% 48%, rgba(80,48,137,.24) 0%, rgba(18,13,32,.10) 34%, transparent 66%),
      radial-gradient(ellipse at 12% 15%, rgba(139,92,246,.15), transparent 34%),
      radial-gradient(ellipse at 88% 84%, rgba(91,55,155,.17), transparent 36%),
      linear-gradient(135deg, #08080F 0%, #0B0914 48%, #07070D 100%);
  }
  .grid-lines {
    position: absolute; inset: -10%; opacity: .16;
    background-image: linear-gradient(rgba(170,145,220,.09) 1px, transparent 1px), linear-gradient(90deg, rgba(170,145,220,.09) 1px, transparent 1px);
    background-size: 78px 78px;
    mask-image: radial-gradient(ellipse at center, #000 12%, transparent 76%);
    transform: perspective(900px) rotateX(58deg) scale(1.4) translateY(18%);
    transform-origin: center bottom;
  }
  #particles { position: absolute; inset: 0; width: 100%; height: 100%; opacity: .88; }
  .ambient {
    position: absolute; width: 620px; height: 620px; border-radius: 50%;
    border: 1px solid rgba(177,145,255,.10);
    box-shadow: 0 0 90px rgba(139,92,246,.08), inset 0 0 90px rgba(139,92,246,.035);
    animation: breathe 9s ease-in-out infinite;
  }
  .ambient.one { left: -260px; top: 210px; }
  .ambient.two { right: -270px; bottom: 80px; width: 760px; height: 760px; animation-delay: -4s; }
  .ambient:before, .ambient:after {
    content: ""; position: absolute; inset: 34px; border: 1px solid rgba(177,145,255,.08); border-radius: 50%;
  }
  .ambient:after { inset: 84px; border-color: rgba(177,145,255,.06); }
  @keyframes breathe { 0%,100% { transform: scale(.96); opacity: .55; } 50% { transform: scale(1.035); opacity: .95; } }

  .topbar {
    position: absolute; top: 58px; left: 76px; right: 76px;
    display: flex; align-items: center; justify-content: space-between;
    direction: ltr; z-index: 5;
  }
  .brand { display: flex; align-items: center; gap: 15px; direction: ltr; }
  .brand-mark {
    width: 48px; height: 48px; display: grid; place-items: center;
    border: 1px solid rgba(190,162,255,.46); border-radius: 15px;
    background: linear-gradient(145deg, rgba(139,92,246,.28), rgba(255,255,255,.035));
    box-shadow: 0 8px 32px rgba(91,55,155,.20), inset 0 1px rgba(255,255,255,.13);
  }
  .brand-mark svg { width: 25px; height: 25px; }
  .brand-name { font: 800 23px/1 Arial, sans-serif; letter-spacing: 3px; color: #F7F2FF; }
  .brand-sub { margin-top: 7px; font: 600 10px/1 Arial, sans-serif; letter-spacing: 2.6px; color: #9E91B8; }
  .live-pill {
    display: flex; align-items: center; gap: 10px; padding: 12px 18px;
    border-radius: 999px; border: 1px solid rgba(165,134,235,.26);
    background: rgba(24,19,36,.62); color: #D8CFF0;
    font-size: 15px; font-weight: 700; letter-spacing: .2px;
  }
  .live-dot { width: 8px; height: 8px; border-radius: 50%; background: #A78BFA; box-shadow: 0 0 0 5px rgba(139,92,246,.13), 0 0 14px #A78BFA; animation: pulse 1.8s ease-in-out infinite; }
  @keyframes pulse { 0%,100% { opacity: 1; box-shadow: 0 0 0 4px rgba(139,92,246,.12), 0 0 12px #A78BFA; } 50% { opacity: .58; box-shadow: 0 0 0 8px rgba(139,92,246,.04), 0 0 20px #A78BFA; } }

  .counter {
    position: absolute; top: 145px; right: 76px; z-index: 6;
    min-width: 250px; padding: 19px 23px 18px;
    border: 1px solid rgba(188,160,255,.30); border-radius: 18px;
    background: linear-gradient(135deg, rgba(34,26,51,.78), rgba(15,13,24,.72));
    box-shadow: 0 18px 55px rgba(0,0,0,.22), inset 0 1px rgba(255,255,255,.08);
    text-align: right; backdrop-filter: blur(12px);
  }
  .counter-label { color: #B9A9D8; font-size: 13px; font-weight: 700; letter-spacing: .8px; }
  .counter-time { margin-top: 8px; direction: ltr; text-align: right; font: 800 34px/1.15 "DejaVu Sans Mono", monospace; letter-spacing: 1px; color: #FFF; text-shadow: 0 0 24px rgba(167,139,250,.45); font-variant-numeric: tabular-nums; }
  .counter-line { height: 2px; margin-top: 13px; border-radius: 5px; background: linear-gradient(90deg, transparent, #8B5CF6, #C4B5FD); opacity: .8; }

  .center-stage {
    position: absolute; inset: 0; z-index: 3; display: flex; align-items: center; justify-content: center;
    padding: 170px 120px 150px;
  }
  .content-card {
    position: relative; width: min(1480px, 100%); min-height: 430px;
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    padding: 68px 76px 62px; text-align: center;
    border: 1px solid rgba(187,160,255,.24); border-radius: 34px;
    background: linear-gradient(135deg, rgba(25,20,38,.80), rgba(13,12,21,.72));
    box-shadow: 0 30px 110px rgba(0,0,0,.34), 0 0 100px rgba(139,92,246,.075), inset 0 1px rgba(255,255,255,.11);
    backdrop-filter: blur(16px);
  }
  .content-card:before {
    content: ""; position: absolute; inset: 0; border-radius: inherit; padding: 1px;
    background: linear-gradient(115deg, rgba(196,181,253,.44), transparent 28%, transparent 70%, rgba(139,92,246,.30));
    -webkit-mask: linear-gradient(#000 0 0) content-box, linear-gradient(#000 0 0);
    -webkit-mask-composite: xor; mask-composite: exclude; pointer-events: none;
  }
  .eyebrow {
    display: inline-flex; align-items: center; gap: 11px; margin-bottom: 30px;
    padding: 10px 18px; border: 1px solid rgba(170,140,235,.24); border-radius: 999px;
    color: #CFC3E9; background: rgba(139,92,246,.10); font-size: 16px; font-weight: 700;
  }
  .eyebrow .tiny-dot { width: 6px; height: 6px; border-radius: 50%; background: #A78BFA; box-shadow: 0 0 12px #A78BFA; }
  h1 {
    max-width: 1320px; margin: 0; color: #FAF9FF;
    font-size: 57px; line-height: 1.55; font-weight: 900; letter-spacing: -.6px;
    text-wrap: balance; text-shadow: 0 3px 26px rgba(139,92,246,.18);
  }
  .accent { color: #C4B5FD; text-shadow: 0 0 34px rgba(139,92,246,.36); }
  .subtitle {
    max-width: 1260px; margin: 24px 0 0; color: #C8C2D6;
    font-size: 31px; line-height: 1.85; font-weight: 650;
  }
  .separator {
    width: 190px; height: 3px; margin-top: 38px; border-radius: 10px;
    background: linear-gradient(90deg, transparent, #8B5CF6, #D8C9FF, #8B5CF6, transparent);
    box-shadow: 0 0 22px rgba(139,92,246,.55); animation: shimmer 4s ease-in-out infinite;
  }
  @keyframes shimmer { 0%,100% { transform: scaleX(.78); opacity: .68; } 50% { transform: scaleX(1.1); opacity: 1; } }

  .bottom-row {
    position: absolute; z-index: 5; bottom: 54px; left: 76px; right: 76px;
    display: flex; align-items: center; justify-content: space-between; direction: rtl;
    color: #8F879F; font-size: 14px; font-weight: 650;
  }
  .bottom-note { display: flex; align-items: center; gap: 12px; }
  .equalizer { display: flex; height: 23px; align-items: center; gap: 4px; direction: ltr; }
  .equalizer i { display: block; width: 3px; border-radius: 4px; background: #9B7AE8; animation: equalize .9s ease-in-out infinite alternate; }
  .equalizer i:nth-child(1) { height: 8px; animation-delay: -.2s; }
  .equalizer i:nth-child(2) { height: 17px; animation-delay: -.65s; }
  .equalizer i:nth-child(3) { height: 12px; animation-delay: -.35s; }
  .equalizer i:nth-child(4) { height: 21px; animation-delay: -.8s; }
  .equalizer i:nth-child(5) { height: 10px; animation-delay: -.1s; }
  .equalizer i:nth-child(6) { height: 16px; animation-delay: -.5s; }
  @keyframes equalize { from { transform: scaleY(.48); opacity: .62; } to { transform: scaleY(1); opacity: 1; } }
  .footer-mark { direction: ltr; font: 800 13px/1 Arial, sans-serif; letter-spacing: 2.5px; color: #786B91; }

  @media (max-width: 1200px) {
    .topbar { left: 40px; right: 40px; top: 35px; }
    .counter { right: 40px; top: 112px; }
    .center-stage { padding: 160px 55px 140px; }
    .content-card { padding: 54px 42px; }
    h1 { font-size: 46px; }
    .subtitle { font-size: 26px; }
    .bottom-row { left: 40px; right: 40px; bottom: 32px; }
  }
</style>
</head>
<body>
  <div class="backdrop"></div>
  <div class="grid-lines"></div>
  <div class="ambient one"></div>
  <div class="ambient two"></div>
  <canvas id="particles" aria-hidden="true"></canvas>

  <header class="topbar">
    <div class="brand">
      <div class="brand-mark" aria-hidden="true">
        <svg viewBox="0 0 32 32" fill="none">
          <path d="M5 5.5h8.5L25.5 16 13.5 26.5H5L17 16 5 5.5Z" stroke="#D9CCFF" stroke-width="2.1" stroke-linejoin="round"/>
          <path d="M18 5.5h8.5" stroke="#9B7AE8" stroke-width="2.1" stroke-linecap="round"/>
        </svg>
      </div>
      <div><div class="brand-name">DRB7H</div><div class="brand-sub">LIVE BROADCAST</div></div>
    </div>
    <div class="live-pill"><span class="live-dot"></span><span>بث مباشر</span></div>
  </header>

  <aside class="counter" aria-label="عداد البث">
    <div class="counter-label">عداد مستمر</div>
    <div id="counter" class="counter-time">00:00:00</div>
    <div class="counter-line"></div>
  </aside>

  <main class="center-stage">
    <section class="content-card">
      <div class="eyebrow"><span class="tiny-dot"></span><span>أهلاً بكم في البث</span></div>
      <h1>بث دربحه في قناتي اليوتيوب <span class="accent">الرابط في البايو</span></h1>
      <p class="subtitle">الي يبي بث دربحه في قناتي اليوتيوب الرابط في البايو</p>
      <div class="separator"></div>
    </section>
  </main>

  <footer class="bottom-row">
    <div class="bottom-note"><span class="equalizer"><i></i><i></i><i></i><i></i><i></i><i></i></span><span>المشهد يعمل بحركة مستمرة</span></div>
    <div class="footer-mark">RESPECT • DRB7H</div>
  </footer>

<script>
(() => {
  const counter = document.getElementById('counter');
  let started = null;
  const pad = (n) => String(n).padStart(2, '0');
  function updateCounter() {
    const total = started === null ? 0 : Math.floor((performance.now() - started) / 1000);
    const hours = Math.floor(total / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const seconds = total % 60;
    counter.textContent = `${pad(hours)}:${pad(minutes)}:${pad(seconds)}`;
  }
  updateCounter();
  setInterval(updateCounter, 200);
  window.resetLiveClock = () => { started = performance.now(); updateCounter(); };

  const canvas = document.getElementById('particles');
  const ctx = canvas.getContext('2d', { alpha: true, desynchronized: true });
  const W = 1920, H = 1080;
  canvas.width = W; canvas.height = H;
  const rand = (min, max) => min + Math.random() * (max - min);
  const particles = Array.from({ length: 46 }, () => ({
    x: rand(0, W), y: rand(0, H), r: rand(0.7, 2.0),
    vx: rand(-0.16, 0.16), vy: rand(-0.12, 0.12), phase: rand(0, Math.PI * 2)
  }));

  function draw(now) {
    ctx.clearRect(0, 0, W, H);
    const time = now * 0.00022;

    // Fine drifting particles and short connecting filaments.
    for (let i = 0; i < particles.length; i++) {
      const p = particles[i];
      p.x += p.vx; p.y += p.vy;
      if (p.x < -8) p.x = W + 8; if (p.x > W + 8) p.x = -8;
      if (p.y < -8) p.y = H + 8; if (p.y > H + 8) p.y = -8;
      const alpha = 0.26 + (Math.sin(time * 5 + p.phase) + 1) * 0.20;
      ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
      ctx.fillStyle = `rgba(196,181,253,${alpha})`; ctx.fill();
      for (let j = i + 1; j < particles.length; j++) {
        const q = particles[j], dx = p.x - q.x, dy = p.y - q.y;
        const d2 = dx * dx + dy * dy;
        if (d2 < 115 * 115) {
          const a = (1 - Math.sqrt(d2) / 115) * 0.105;
          ctx.beginPath(); ctx.moveTo(p.x, p.y); ctx.lineTo(q.x, q.y);
          ctx.strokeStyle = `rgba(139,92,246,${a})`; ctx.lineWidth = 1; ctx.stroke();
        }
      }
    }

    // Three restrained flowing waves near the lower and upper edges.
    for (let wave = 0; wave < 3; wave++) {
      ctx.beginPath();
      const baseY = 840 + wave * 28;
      for (let x = 0; x <= W; x += 12) {
        const y = baseY + Math.sin(x * 0.006 + time * (1.1 + wave * .12) + wave) * (10 + wave * 3)
          + Math.sin(x * 0.012 - time * .7 + wave * 1.7) * 5;
        if (x === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
      }
      ctx.strokeStyle = `rgba(139,92,246,${0.075 - wave * 0.014})`;
      ctx.lineWidth = 1.3; ctx.stroke();
    }
    requestAnimationFrame(draw);
  }
  requestAnimationFrame(draw);
})();
</script>
</body>
</html>
HTML

# Browser launcher stored only in this temporary runtime directory.
cat > "$WORK_DIR/launch-browser.cjs" <<'NODE'
const fs = require('fs');
const { chromium } = require('playwright');

(async () => {
  const browser = await chromium.launch({
    headless: false,
    args: [
      '--no-sandbox',
      '--disable-dev-shm-usage',
      '--kiosk',
      '--start-fullscreen',
      '--window-size=1920,1080',
      '--window-position=0,0',
      '--force-device-scale-factor=1',
      '--autoplay-policy=no-user-gesture-required',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
      '--disable-backgrounding-occluded-windows',
      '--hide-scrollbars',
      '--no-first-run'
    ]
  });

  const context = await browser.newContext({
    viewport: { width: 1920, height: 1080 },
    screen: { width: 1920, height: 1080 },
    deviceScaleFactor: 1,
    locale: 'ar-IQ',
    colorScheme: 'dark'
  });
  const page = await context.newPage();
  page.on('pageerror', error => console.error('[scene page error]', error.message));
  page.on('console', message => {
    if (message.type() === 'error') console.error('[scene console]', message.text());
  });

  await page.goto('http://127.0.0.1:8765/index.html', {
    waitUntil: 'load',
    timeout: 45000
  });
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(1800);
  fs.writeFileSync(process.env.BROWSER_READY_FILE, 'ready');
  console.log('Scene loaded; Arabic fonts are ready. Waiting for broadcast start signal.');
  while (!fs.existsSync(process.env.BROWSER_START_FILE)) {
    await page.waitForTimeout(100);
  }
  await page.evaluate(() => window.resetLiveClock());
  console.log('Broadcast counter started from zero.');

  process.on('SIGTERM', async () => { await browser.close(); process.exit(0); });
  process.on('SIGINT', async () => { await browser.close(); process.exit(0); });
  await new Promise(() => {});
})().catch(error => {
  console.error(error && error.stack ? error.stack : error);
  process.exit(1);
});
NODE

log "Downloading the audio track..."
AUDIO_MODE="silent-fallback"
if curl --fail --location --silent --show-error \
    --retry 3 --retry-all-errors --retry-delay 2 \
    --connect-timeout 15 --max-time 120 \
    "$AUDIO_URL" -o "$AUDIO_FILE"; then
  if ffprobe -v error -select_streams a:0 -show_entries stream=codec_type \
      -of default=noprint_wrappers=1:nokey=1 "$AUDIO_FILE" 2>/dev/null | grep -qx 'audio'; then
    AUDIO_MODE="looped-mp3"
  fi
fi

if [[ "$AUDIO_MODE" == "looped-mp3" ]]; then
  log "Audio is ready; it will loop continuously at 30% volume."
  AUDIO_INPUT_ARGS=(-stream_loop -1 -re -i "$AUDIO_FILE")
else
  log "Audio could not be validated; using a safe silent stereo fallback."
  AUDIO_INPUT_ARGS=(-re -f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000")
fi

log "Starting Xvfb display ${DISPLAY_NUMBER} (${WIDTH}x${HEIGHT})."
Xvfb "$DISPLAY_NUMBER" -screen 0 "${WIDTH}x${HEIGHT}x24" -nolisten tcp -ac -noreset >"$XVFB_LOG" 2>&1 &
XVFB_PID=$!
export DISPLAY="$DISPLAY_NUMBER"

DISPLAY_READY=0
for _ in $(seq 1 60); do
  if xdpyinfo -display "$DISPLAY_NUMBER" >/dev/null 2>&1; then DISPLAY_READY=1; break; fi
  if ! kill -0 "$XVFB_PID" 2>/dev/null; then break; fi
  sleep 1
done
[[ "$DISPLAY_READY" -eq 1 ]] || { cat "$XVFB_LOG" >&2 || true; die "Xvfb did not become ready."; }

log "Starting local HTTP server for the generated scene."
python3 -m http.server "$HTTP_PORT" --directory "$WORK_DIR" --bind 127.0.0.1 >"$HTTP_LOG" 2>&1 &
HTTP_PID=$!
HTTP_READY=0
for _ in $(seq 1 45); do
  if curl --fail --silent "http://127.0.0.1:${HTTP_PORT}/index.html" >/dev/null; then HTTP_READY=1; break; fi
  if ! kill -0 "$HTTP_PID" 2>/dev/null; then break; fi
  sleep 1
done
[[ "$HTTP_READY" -eq 1 ]] || { cat "$HTTP_LOG" >&2 || true; die "The local scene server did not become ready (HTTP 404/connection failure)."; }

log "Opening the scene in Chromium."
BROWSER_READY_FILE="$READY_FILE" \
BROWSER_START_FILE="$START_FILE" \
NODE_PATH="$PLAYWRIGHT_NODE_MODULES" \
DISPLAY="$DISPLAY_NUMBER" \
node "$WORK_DIR/launch-browser.cjs" >"$BROWSER_LOG" 2>&1 &
BROWSER_PID=$!
BROWSER_READY=0
for _ in $(seq 1 75); do
  if [[ -s "$READY_FILE" ]]; then BROWSER_READY=1; break; fi
  if ! kill -0 "$BROWSER_PID" 2>/dev/null; then break; fi
  sleep 1
done
if [[ "$BROWSER_READY" -ne 1 ]]; then
  cat "$BROWSER_LOG" >&2 || true
  die "Chromium did not load the generated scene."
fi

# A warm-up check makes sure X11 capture can read the actual display before RTMP starts.
log "Checking X11 capture and FFmpeg encoders..."
ffmpeg -hide_banner -loglevel error -f x11grab -video_size "${WIDTH}x${HEIGHT}" \
  -framerate 1 -i "${DISPLAY_NUMBER}.0+0,0" -frames:v 1 -f null - >/dev/null 2>&1 || \
  die "FFmpeg could not capture the virtual display."

touch "$START_FILE"
log "The on-screen counter has started from 00:00:00."
log "Starting Restream output at ${WIDTH}x${HEIGHT}, ${FPS} fps."
log "Target duration: ${DURATION_SECONDS} seconds of active FFmpeg streaming time."

remaining_seconds="$DURATION_SECONDS"
fast_failures=0
attempt_number=0

while (( remaining_seconds > 0 )); do
  attempt_number=$((attempt_number + 1))
  attempt_started=$SECONDS
  log "Connecting to Restream (attempt ${attempt_number}); approximately ${remaining_seconds}s remain."

  set +e
  ffmpeg -hide_banner -nostdin -loglevel warning -stats \
    -thread_queue_size 1024 \
    -f x11grab -draw_mouse 0 -framerate "$FPS" -video_size "${WIDTH}x${HEIGHT}" \
    -i "${DISPLAY_NUMBER}.0+0,0" \
    "${AUDIO_INPUT_ARGS[@]}" \
    -map 0:v:0 -map 1:a:0 \
    -t "$remaining_seconds" \
    -vf "format=yuv420p" \
    -c:v libx264 -preset veryfast -tune zerolatency \
    -profile:v high -level:v 4.1 \
    -b:v 4500k -maxrate 4500k -bufsize 9000k \
    -pix_fmt yuv420p -r "$FPS" -fps_mode cfr \
    -g "$((FPS * 2))" -keyint_min "$((FPS * 2))" -sc_threshold 0 \
    -c:a aac -b:a 128k -ar 48000 -ac 2 \
    -af "volume=0.30,aresample=48000:async=1:first_pts=0" \
    -max_muxing_queue_size 1024 -flush_packets 1 \
    -rw_timeout 15000000 \
    -f flv -flvflags no_duration_filesize \
    "$RTMP_TARGET" &
  FFMPEG_PID=$!
  wait "$FFMPEG_PID"
  ffmpeg_status=$?
  FFMPEG_PID=""
  set -e

  attempt_elapsed=$((SECONDS - attempt_started))
  (( attempt_elapsed < 0 )) && attempt_elapsed=0
  (( attempt_elapsed > remaining_seconds )) && attempt_elapsed="$remaining_seconds"
  remaining_seconds=$((remaining_seconds - attempt_elapsed))
  FFMPEG_PID=""

  if (( remaining_seconds <= 0 )); then
    log "The 180-minute active streaming target has been reached."
    break
  fi

  if (( attempt_elapsed < 10 )); then
    fast_failures=$((fast_failures + 1))
  else
    fast_failures=0
  fi

  log "FFmpeg disconnected or ended early (exit ${ffmpeg_status}); ${remaining_seconds}s of active time remain."
  if (( fast_failures >= MAX_FAST_FAILURES )); then
    die "Too many rapid connection failures. Check the rotated RESTREAM_KEY and RESTREAM_RTMP_URL."
  fi

  log "Retrying the RTMP connection in ${RETRY_DELAY}s..."
  sleep "$RETRY_DELAY"
done

log "Stream session completed successfully."
