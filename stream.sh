#!/usr/bin/env bash
set -euo pipefail

# إعدادات Restream والبث
RESTREAM_URL="${RESTREAM_URL:-rtmp://live.restream.io/live}"
STREAM_KEY="${RESTREAM_KEY:-re_12215822_event7443f45547114c8aaf6a9153b0da6831}"
TARGET_RTMP="${RESTREAM_URL%/}/${STREAM_KEY}"

# رابط الصوت المباشر ونسبة الصوت (30% = 0.30)
AUDIO_URL="${AUDIO_URL:-https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3}"
AUDIO_VOLUME="${AUDIO_VOLUME:-0.30}"
LOCAL_AUDIO="/tmp/stream_audio.mp3"
SCENE_FILE="/tmp/stream_scene.html"

# أبعاد وجودة الفيديو والمدة (180 دقيقة = 3 ساعات)
WIDTH="${VIDEO_WIDTH:-1280}"
HEIGHT="${VIDEO_HEIGHT:-720}"
FPS="${VIDEO_FPS:-30}"
BITRATE="${VIDEO_BITRATE:-2500k}"
MAXRATE="${VIDEO_MAXRATE:-2500k}"
BUFSIZE="${VIDEO_BUFSIZE:-5000k}"
STREAM_MINUTES="${STREAM_MINUTES:-180}"
DISPLAY_NUM="${DISPLAY_NUM:-99}"
HTTP_PORT="${HTTP_PORT:-18080}"

HTTP_PID=""
XVFB_PID=""
CHROME_PID=""

cleanup() {
  echo "[INFO] إيقاف العمليات الفرعية وتنظيف الملفات المؤقتة..."
  [[ -n "${CHROME_PID}" ]] && kill "${CHROME_PID}" 2>/dev/null || true
  [[ -n "${XVFB_PID}" ]] && kill "${XVFB_PID}" 2>/dev/null || true
  [[ -n "${HTTP_PID}" ]] && kill "${HTTP_PID}" 2>/dev/null || true
  rm -f "${LOCAL_AUDIO}" "${SCENE_FILE}" /tmp/http_server.log /tmp/xvfb.log /tmp/chrome.log
}
trap cleanup EXIT INT TERM

# التحقق من الأدوات الأساسية
command -v ffmpeg >/dev/null 2>&1 || { echo "[ERROR] ffmpeg غير مثبت"; exit 1; }
command -v Xvfb >/dev/null 2>&1 || { echo "[ERROR] Xvfb غير مثبت"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "[ERROR] python3 غير مثبت"; exit 1; }

BROWSER_BIN=""
for candidate in chromium chromium-browser google-chrome; do
  if command -v "${candidate}" >/dev/null 2>&1; then
    BROWSER_BIN="${candidate}"
    break
  fi
done
[[ -n "${BROWSER_BIN}" ]] || { echo "[ERROR] لم يتم العثور على متصفح Chromium/Chrome"; exit 1; }

# إنشاء صفحة المشهد المتحرك مباشرة داخل /tmp
cat <<'EOF' > "${SCENE_FILE}"
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>بث دربحه - ستايل أسطوري</title>
  <style>
    :root {
      --purple: #8b5cf6;
      --purple-bright: #a855f7;
      --bg-dark: #06050b;
      --glass-bg: rgba(16, 13, 29, 0.62);
      --font-ar: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", "Noto Sans Arabic", Tahoma, sans-serif;
    }

    * { box-sizing: border-box; margin: 0; padding: 0; }

    html, body {
      width: 100vw;
      height: 100vh;
      overflow: hidden;
      background: radial-gradient(circle at 50% 22%, #1b1138 0%, var(--bg-dark) 78%);
      color: #ffffff;
      font-family: var(--font-ar);
    }

    canvas#fxCanvas {
      position: fixed;
      inset: 0;
      width: 100%;
      height: 100%;
      z-index: 1;
    }

    .aurora-layer {
      position: fixed;
      inset: -25%;
      z-index: 2;
      pointer-events: none;
      background:
        radial-gradient(ellipse at 22% 28%, rgba(139, 92, 246, 0.36), transparent 55%),
        radial-gradient(ellipse at 78% 72%, rgba(168, 85, 247, 0.28), transparent 55%),
        radial-gradient(ellipse at 55% 45%, rgba(56, 189, 248, 0.14), transparent 60%);
      animation: auroraDrift 11s ease-in-out infinite alternate;
      filter: blur(28px);
    }

    @keyframes auroraDrift {
      0% { transform: translate3d(-2%, -2%, 0) scale(1) rotate(0deg); }
      50% { transform: translate3d(2.5%, 1.5%, 0) scale(1.06) rotate(2deg); }
      100% { transform: translate3d(-1.5%, 2.5%, 0) scale(1.03) rotate(-2deg); }
    }

    .grid-overlay {
      position: fixed;
      inset: 0;
      z-index: 2;
      pointer-events: none;
      background-image:
        linear-gradient(rgba(139, 92, 246, 0.09) 1px, transparent 1px),
        linear-gradient(90deg, rgba(139, 92, 246, 0.09) 1px, transparent 1px);
      background-size: 46px 46px;
      mask-image: radial-gradient(circle at center, black 45%, transparent 95%);
      animation: gridPulse 5s ease-in-out infinite;
    }

    @keyframes gridPulse {
      0%, 100% { opacity: 0.45; }
      50% { opacity: 0.85; }
    }

    .scanline {
      position: fixed;
      left: 0;
      right: 0;
      height: 15%;
      z-index: 3;
      pointer-events: none;
      background: linear-gradient(
        to bottom,
        transparent,
        rgba(139, 92, 246, 0.14),
        rgba(255, 255, 255, 0.05),
        transparent
      );
      animation: scanSweep 6.5s linear infinite;
    }

    @keyframes scanSweep {
      0% { top: -18%; }
      100% { top: 108%; }
    }

    .corner-accent {
      position: fixed;
      width: 34px;
      height: 34px;
      z-index: 4;
      pointer-events: none;
      border-color: rgba(192, 132, 252, 0.58);
      opacity: 0.8;
    }
    .corner-tl { top: 28px; left: 28px; border-top: 2px solid; border-left: 2px solid; border-top-left-radius: 10px; }
    .corner-bl { bottom: 28px; left: 28px; border-bottom: 2px solid; border-left: 2px solid; border-bottom-left-radius: 10px; }
    .corner-br { bottom: 28px; right: 28px; border-bottom: 2px solid; border-right: 2px solid; border-bottom-right-radius: 10px; }

    .infinite-counter {
      position: fixed;
      top: 32px;
      right: 36px;
      z-index: 6;
      display: flex;
      align-items: center;
      gap: 12px;
      padding: 12px 22px;
      border-radius: 18px;
      background: var(--glass-bg);
      border: 1px solid rgba(168, 85, 247, 0.55);
      box-shadow: 0 8px 28px rgba(0, 0, 0, 0.55), 0 0 22px rgba(139, 92, 246, 0.35);
      animation: counterFloat 3.6s ease-in-out infinite;
    }

    @keyframes counterFloat {
      0%, 100% { transform: translateY(0px); }
      50% { transform: translateY(-4px); }
    }

    .pulse-dot {
      width: 12px;
      height: 12px;
      border-radius: 50%;
      background: #a855f7;
      box-shadow: 0 0 12px #a855f7, 0 0 24px var(--purple);
      animation: dotBeat 1.2s ease-in-out infinite;
    }

    @keyframes dotBeat {
      0%, 100% { transform: scale(0.9); opacity: 0.7; }
      50% { transform: scale(1.35); opacity: 1; }
    }

    .counter-num {
      font-variant-numeric: tabular-nums;
      font-weight: 900;
      font-size: 32px;
      background: linear-gradient(90deg, #ffffff, #e9d5ff, #c084fc);
      -webkit-background-clip: text;
      -webkit-text-fill-color: transparent;
    }

    .counter-inf {
      font-size: 22px;
      font-weight: 800;
      color: #c084fc;
    }

    .halo-ring {
      position: fixed;
      top: 50%;
      left: 50%;
      width: 420px;
      height: 420px;
      margin-top: -210px;
      margin-left: -210px;
      border-radius: 50%;
      border: 2px dashed rgba(168, 85, 247, 0.35);
      box-shadow: 0 0 45px rgba(139, 92, 246, 0.22);
      animation: spinSlow 22s linear infinite;
      pointer-events: none;
      z-index: 4;
    }

    .halo-ring::after {
      content: "";
      position: absolute;
      inset: 14px;
      border-radius: 50%;
      border: 1.5px solid rgba(56, 189, 248, 0.24);
      animation: spinReverse 15s linear infinite;
    }

    @keyframes spinSlow { to { transform: rotate(360deg); } }
    @keyframes spinReverse { to { transform: rotate(-360deg); } }

    .stage-content {
      position: relative;
      z-index: 5;
      width: 100%;
      height: 100%;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 28px;
      padding: 40px;
      text-align: center;
    }

    .glass-banner {
      padding: 26px 46px;
      border-radius: 26px;
      background: linear-gradient(135deg, rgba(139, 92, 246, 0.26), rgba(15, 12, 28, 0.76));
      border: 1px solid rgba(192, 132, 252, 0.5);
      box-shadow: 0 18px 45px rgba(0, 0, 0, 0.6), 0 0 38px rgba(139, 92, 246, 0.34);
      animation: heroPop 3.2s ease-in-out infinite;
    }

    @keyframes heroPop {
      0%, 100% { transform: scale(1) translateY(0); }
      50% { transform: scale(1.022) translateY(-5px); }
    }

    .main-headline {
      font-weight: 900;
      font-size: 46px;
      line-height: 1.35;
      background: linear-gradient(110deg, #ffffff 0%, #f3e8ff 35%, #c084fc 55%, #ffffff 80%, #ddd6fe 100%);
      background-size: 220% auto;
      -webkit-background-clip: text;
      -webkit-text-fill-color: transparent;
      animation: textShimmer 4.5s linear infinite;
    }

    @keyframes textShimmer {
      0% { background-position: 0% center; }
      100% { background-position: 220% center; }
    }

    .sub-pill {
      position: relative;
      padding: 16px 36px;
      border-radius: 999px;
      background: rgba(12, 10, 22, 0.78);
      border: 1px solid rgba(139, 92, 246, 0.45);
      box-shadow: 0 10px 30px rgba(0, 0, 0, 0.5), 0 0 24px rgba(139, 92, 246, 0.26);
      overflow: hidden;
    }

    .sub-pill::before {
      content: "";
      position: absolute;
      top: 0;
      left: -120%;
      width: 65%;
      height: 100%;
      background: linear-gradient(90deg, transparent, rgba(255, 255, 255, 0.18), transparent);
      transform: skewX(-22deg);
      animation: glossSweep 3.8s ease-in-out infinite;
    }

    @keyframes glossSweep {
      0% { left: -120%; }
      60%, 100% { left: 160%; }
    }

    .secondary-headline {
      font-weight: 800;
      font-size: 31px;
      line-height: 1.4;
      color: #f5f3ff;
      text-shadow: 0 0 18px rgba(168, 85, 247, 0.75);
      animation: subWave 2.8s ease-in-out infinite alternate;
    }

    @keyframes subWave {
      0% { transform: translateX(0px); color: #f3e8ff; }
      100% { transform: translateX(-4px); color: #e9d5ff; }
    }

    .eq-bars {
      position: fixed;
      bottom: 32px;
      left: 50%;
      transform: translateX(-50%);
      z-index: 5;
      display: flex;
      align-items: flex-end;
      gap: 6px;
      height: 40px;
      opacity: 0.88;
    }

    .eq-bar {
      width: 6px;
      height: 30%;
      border-radius: 99px;
      background: linear-gradient(to top, var(--purple), #e879f9);
      box-shadow: 0 0 10px rgba(139, 92, 246, 0.6);
      animation: eqBounce 1.1s ease-in-out infinite;
    }

    .eq-bar:nth-child(2n) { animation-duration: 0.85s; animation-delay: 0.15s; }
    .eq-bar:nth-child(3n) { animation-duration: 1.35s; animation-delay: 0.3s; }
    .eq-bar:nth-child(4n) { animation-duration: 0.95s; animation-delay: 0.45s; }

    @keyframes eqBounce {
      0%, 100% { height: 22%; }
      50% { height: 100%; }
    }
  </style>
</head>
<body>
  <canvas id="fxCanvas"></canvas>
  <div class="aurora-layer"></div>
  <div class="grid-overlay"></div>
  <div class="scanline"></div>
  <div class="halo-ring"></div>
  <div class="corner-accent corner-tl"></div>
  <div class="corner-accent corner-bl"></div>
  <div class="corner-accent corner-br"></div>

  <div class="infinite-counter">
    <span class="pulse-dot"></span>
    <span class="counter-num" id="counterValue">0</span>
    <span class="counter-inf">∞</span>
  </div>

  <div class="stage-content">
    <div class="glass-banner">
      <div class="main-headline">بث دربحه في قناتي اليوتيوب الرابط في البايو</div>
    </div>
    <div class="sub-pill">
      <div class="secondary-headline">الي يبي بث دربحه في قناتي اليوتيوب الرابط في البايو</div>
    </div>
  </div>

  <div class="eq-bars" id="eqBars"></div>

  <script>
    const eqContainer = document.getElementById("eqBars");
    for (let i = 0; i < 24; i++) {
      const bar = document.createElement("span");
      bar.className = "eq-bar";
      eqContainer.appendChild(bar);
    }

    const counterEl = document.getElementById("counterValue");
    let count = 0;
    setInterval(() => {
      count += 1;
      counterEl.textContent = count.toLocaleString("en-US");
    }, 1000);

    const canvas = document.getElementById("fxCanvas");
    const ctx = canvas.getContext("2d");
    const width = (canvas.width = window.innerWidth);
    const height = (canvas.height = window.innerHeight);

    const particles = Array.from({ length: 75 }, () => ({
      x: Math.random() * width,
      y: Math.random() * height,
      r: 1.2 + Math.random() * 3.2,
      vx: (Math.random() - 0.5) * 0.9,
      vy: -0.35 - Math.random() * 1.15,
      alpha: 0.25 + Math.random() * 0.7,
      hue: Math.random() > 0.22 ? 262 : 198
    }));

    const orbs = Array.from({ length: 6 }, (_, idx) => ({
      angle: (idx / 6) * Math.PI * 2,
      radiusX: width * (0.24 + (idx % 2) * 0.08),
      radiusY: height * (0.18 + (idx % 3) * 0.05),
      speed: (idx % 2 === 0 ? 1 : -1) * (0.006 + idx * 0.0012),
      size: 3.5 + (idx % 3) * 1.5
    }));

    let tick = 0;
    function draw() {
      tick += 0.025;
      ctx.clearRect(0, 0, width, height);

      for (let w = 0; w < 2; w++) {
        ctx.beginPath();
        const baseY = height * (w === 0 ? 0.28 : 0.76);
        for (let x = 0; x <= width; x += 16) {
          const y = baseY + Math.sin(x * 0.008 + tick + w * 2) * (height * 0.035);
          if (x === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        }
        ctx.strokeStyle = w === 0 ? "rgba(168, 85, 247, 0.24)" : "rgba(139, 92, 246, 0.18)";
        ctx.lineWidth = 2.2;
        ctx.stroke();
      }

      const cx = width * 0.5;
      const cy = height * 0.5;
      for (const orb of orbs) {
        orb.angle += orb.speed;
        const ox = cx + Math.cos(orb.angle) * orb.radiusX;
        const oy = cy + Math.sin(orb.angle) * orb.radiusY;
        ctx.beginPath();
        ctx.arc(ox, oy, orb.size, 0, Math.PI * 2);
        ctx.fillStyle = "rgba(192, 132, 252, 0.65)";
        ctx.fill();
      }

      for (let i = 0; i < particles.length; i++) {
        const p = particles[i];
        p.x += p.vx + Math.sin(tick + i) * 0.25;
        p.y += p.vy;
        if (p.y < -12) { p.y = height + 12; p.x = Math.random() * width; }
        if (p.x < -12) p.x = width + 12;
        if (p.x > width + 12) p.x = -12;

        ctx.beginPath();
        ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
        ctx.fillStyle = `hsla(${p.hue}, 92%, 72%, ${p.alpha})`;
        ctx.fill();
      }

      requestAnimationFrame(draw);
    }
    draw();
  </script>
</body>
</html>
EOF

# تحميل ملف الصوت من الرابط المباشر مع إعادة المحاولة
AUDIO_READY=0
if command -v curl >/dev/null 2>&1; then
  if curl -fsSL --retry 4 --retry-delay 2 --max-time 45 "${AUDIO_URL}" -o "${LOCAL_AUDIO}" && [[ -s "${LOCAL_AUDIO}" ]]; then
    AUDIO_READY=1
    echo "[INFO] تم تحميل ملف الصوت بنجاح (مستوى الصوت: ${AUDIO_VOLUME})."
  else
    echo "[WARN] تعذر تحميل ملف الصوت من الرابط؛ سيتم المتابعة بصوت صامت."
  fi
fi

# تشغيل خادم محلي لخدمة ملف المشهد المولّد من /tmp
python3 -m http.server "${HTTP_PORT}" --directory /tmp >/tmp/http_server.log 2>&1 &
HTTP_PID=$!

# تشغيل شاشة افتراضية Xvfb
export DISPLAY=":${DISPLAY_NUM}"
Xvfb "${DISPLAY}" -screen 0 "${WIDTH}x${HEIGHT}x24" -ac +extension GLX +render -noreset >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!
sleep 2

# فتح صفحة المشهد المتحرك بوضع ملء الشاشة
"${BROWSER_BIN}" \
  --no-sandbox \
  --disable-setuid-sandbox \
  --disable-dev-shm-usage \
  --disable-gpu-sandbox \
  --autoplay-policy=no-user-gesture-required \
  --kiosk \
  --window-position=0,0 \
  --window-size="${WIDTH},${HEIGHT}" \
  "http://127.0.0.1:${HTTP_PORT}/stream_scene.html" >/tmp/chrome.log 2>&1 &
CHROME_PID=$!
sleep 3

# حساب وقت الانتهاء بالثواني (3 ساعات = 10800 ثانية افتراضياً)
TOTAL_SECONDS=$((STREAM_MINUTES * 60))
END_TIME=$(( $(date +%s) + TOTAL_SECONDS ))

echo "[INFO] بدء البث لمدة ${STREAM_MINUTES} دقيقة (3 ساعات) إلى Restream..."

while true; do
  NOW=$(date +%s)
  REMAINING=$((END_TIME - NOW))
  if [[ "${REMAINING}" -le 0 ]]; then
    echo "[INFO] اكتملت مدة البث المحددة (3 ساعات) بنجاح."
    break
  fi

  if [[ "${AUDIO_READY}" -eq 1 ]]; then
    ffmpeg \
      -f x11grab -video_size "${WIDTH}x${HEIGHT}" -framerate "${FPS}" -i "${DISPLAY}" \
      -stream_loop -1 -i "${LOCAL_AUDIO}" \
      -filter_complex "[1:a]volume=${AUDIO_VOLUME},aformat=sample_fmts=fltp:sample_rates=44100:channel_layouts=stereo[aout]" \
      -map 0:v -map "[aout]" \
      -t "${REMAINING}" \
      -c:v libx264 -preset veryfast -tune zerolatency \
      -b:v "${BITRATE}" -maxrate "${MAXRATE}" -bufsize "${BUFSIZE}" \
      -pix_fmt yuv420p -g "$((FPS * 2))" -keyint_min "${FPS}" \
      -c:a aac -b:a 128k -ar 44100 \
      -f flv "${TARGET_RTMP}" || true
  else
    ffmpeg \
      -f x11grab -video_size "${WIDTH}x${HEIGHT}" -framerate "${FPS}" -i "${DISPLAY}" \
      -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 \
      -map 0:v -map 1:a \
      -t "${REMAINING}" \
      -c:v libx264 -preset veryfast -tune zerolatency \
      -b:v "${BITRATE}" -maxrate "${MAXRATE}" -bufsize "${BUFSIZE}" \
      -pix_fmt yuv420p -g "$((FPS * 2))" -keyint_min "${FPS}" \
      -c:a aac -b:a 128k -ar 44100 \
      -f flv "${TARGET_RTMP}" || true
  fi

  NOW_AFTER=$(date +%s)
  if [[ "${NOW_AFTER}" -ge "${END_TIME}" ]]; then
    echo "[INFO] اكتملت مدة 3 ساعات بنجاح."
    break
  fi

  echo "[WARN] انقطع الاتصال، إعادة المحاولة خلال 4 ثوانٍ..."
  sleep 4
done
