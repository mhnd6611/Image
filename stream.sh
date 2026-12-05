#!/usr/bin/env bash
set -euo pipefail

# إعدادات Restream والبث
RESTREAM_URL="${RESTREAM_URL:-rtmp://live.restream.io/live}"
STREAM_KEY="${RESTREAM_KEY:-re_12215822_event7443f45547114c8aaf6a9153b0da6831}"
TARGET_RTMP="${RESTREAM_URL%/}/${STREAM_KEY}"

# الصوت ونسبته (30% = 0.30)
AUDIO_URL="${AUDIO_URL:-https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3}"
AUDIO_VOLUME="${AUDIO_VOLUME:-0.30}"
LOCAL_AUDIO="/tmp/stream_audio.mp3"
SCENE_FILE="/tmp/stream_scene.html"

# جودة الفيديو ومدة 3 ساعات (180 دقيقة)
WIDTH="${VIDEO_WIDTH:-1280}"
HEIGHT="${VIDEO_HEIGHT:-720}"
FPS="${VIDEO_FPS:-60}"
BITRATE="${VIDEO_BITRATE:-3500k}"
MAXRATE="${VIDEO_MAXRATE:-3500k}"
BUFSIZE="${VIDEO_BUFSIZE:-7000k}"
STREAM_MINUTES="${STREAM_MINUTES:-180}"
DISPLAY_NUM="${DISPLAY_NUM:-99}"
HTTP_PORT="${HTTP_PORT:-18080}"

HTTP_PID=""
XVFB_PID=""
CHROME_PID=""

cleanup() {
  echo "[INFO] إيقاف العمليات وتنظيف الملفات المؤقتة..."
  [[ -n "${CHROME_PID}" ]] && kill -9 "${CHROME_PID}" 2>/dev/null || true
  [[ -n "${XVFB_PID}" ]] && kill -9 "${XVFB_PID}" 2>/dev/null || true
  [[ -n "${HTTP_PID}" ]] && kill -9 "${HTTP_PID}" 2>/dev/null || true
  rm -f "${LOCAL_AUDIO}" "${SCENE_FILE}" /tmp/http_server.log /tmp/xvfb.log /tmp/chrome.log
}
trap cleanup EXIT INT TERM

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

# إنشاء صفحة المشهد عالية الوضوح والخفيفة على المعالج
cat <<'EOF' > "${SCENE_FILE}"
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=1280, height=720, initial-scale=1.0" />
  <title>بث دربحه - ستايل أسطوري</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }

    html, body {
      width: 1280px;
      height: 720px;
      overflow: hidden;
      background: #070510;
      color: #ffffff;
      font-family: "Noto Sans Arabic", "DejaVu Sans", Tahoma, sans-serif;
    }

    canvas#stage {
      position: absolute;
      inset: 0;
      width: 1280px;
      height: 720px;
      z-index: 1;
    }

    /* عداد لا نهائي واضح جداً أعلى اليمين */
    .counter-box {
      position: absolute;
      top: 28px;
      right: 32px;
      z-index: 10;
      display: flex;
      align-items: center;
      gap: 12px;
      padding: 12px 24px;
      border-radius: 18px;
      background: rgba(18, 12, 36, 0.92);
      border: 2px solid #8b5cf6;
      box-shadow: 0 0 28px rgba(139, 92, 246, 0.55);
    }

    .dot {
      width: 13px;
      height: 13px;
      border-radius: 50%;
      background: #a855f7;
      box-shadow: 0 0 14px #c084fc;
      animation: pulse 1s ease-in-out infinite;
    }

    @keyframes pulse {
      0%, 100% { transform: scale(0.85); opacity: 0.75; }
      50% { transform: scale(1.3); opacity: 1; }
    }

    .counter-val {
      font-variant-numeric: tabular-nums;
      font-weight: 900;
      font-size: 36px;
      color: #ffffff;
      text-shadow: 0 0 16px rgba(168, 85, 247, 0.85);
    }

    .counter-inf {
      font-weight: 900;
      font-size: 24px;
      color: #c084fc;
    }

    /* النصوص الأساسية بحواف حادة وواضحة */
    .texts-wrap {
      position: relative;
      z-index: 8;
      width: 1280px;
      height: 720px;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 28px;
      padding: 0 48px;
      text-align: center;
    }

    .main-card {
      padding: 24px 44px;
      border-radius: 24px;
      background: rgba(20, 13, 42, 0.88);
      border: 2px solid rgba(168, 85, 247, 0.75);
      box-shadow: 0 12px 40px rgba(0, 0, 0, 0.7), 0 0 32px rgba(139, 92, 246, 0.4);
      animation: floatMain 3s ease-in-out infinite;
    }

    @keyframes floatMain {
      0%, 100% { transform: translateY(0px) scale(1); }
      50% { transform: translateY(-7px) scale(1.018); }
    }

    .main-text {
      font-weight: 900;
      font-size: 46px;
      line-height: 1.35;
      color: #ffffff;
      text-shadow: 0 4px 20px rgba(139, 92, 246, 0.9);
    }

    .sub-card {
      padding: 16px 36px;
      border-radius: 999px;
      background: rgba(13, 10, 26, 0.9);
      border: 1.5px solid rgba(139, 92, 246, 0.65);
      box-shadow: 0 10px 28px rgba(0, 0, 0, 0.65), 0 0 22px rgba(139, 92, 246, 0.35);
      animation: driftSub 3.8s ease-in-out infinite alternate;
    }

    @keyframes driftSub {
      0% { transform: translateX(0px); }
      100% { transform: translateX(-8px); }
    }

    .sub-text {
      font-weight: 800;
      font-size: 32px;
      line-height: 1.4;
      color: #f3e8ff;
      text-shadow: 0 0 14px rgba(168, 85, 247, 0.75);
    }
  </style>
</head>
<body>
  <canvas id="stage" width="1280" height="720"></canvas>

  <div class="counter-box">
    <span class="dot"></span>
    <span class="counter-val" id="counter">0</span>
    <span class="counter-inf">∞</span>
  </div>

  <div class="texts-wrap">
    <div class="main-card">
      <div class="main-text">بث دربحه في قناتي اليوتيوب الرابط في البايو</div>
    </div>
    <div class="sub-card">
      <div class="sub-text">الي يبي بث دربحه في قناتي اليوتيوب الرابط في البايو</div>
    </div>
  </div>

  <script>
    const counterEl = document.getElementById("counter");
    let count = 0;
    setInterval(() => {
      count += 1;
      counterEl.textContent = count.toLocaleString("en-US");
    }, 1000);

    const canvas = document.getElementById("stage");
    const ctx = canvas.getContext("2d");
    const W = 1280;
    const H = 720;

    const stars = Array.from({ length: 80 }, () => ({
      x: Math.random() * W,
      y: Math.random() * H,
      r: 1.5 + Math.random() * 2.8,
      vy: 0.4 + Math.random() * 1.1,
      a: 0.3 + Math.random() * 0.7
    }));

    let t = 0;
    function render() {
      t += 0.02;

      const grad = ctx.createRadialGradient(W * 0.5, H * 0.45, 40, W * 0.5, H * 0.5, 780);
      grad.addColorStop(0, "#241347");
      grad.addColorStop(0.55, "#100a24");
      grad.addColorStop(1, "#06040d");
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, W, H);

      for (let i = 0; i < 3; i++) {
        ctx.save();
        ctx.translate(W * 0.5, H * 0.5);
        ctx.rotate(t * (i % 2 === 0 ? 0.35 : -0.25) + i);
        ctx.beginPath();
        ctx.arc(0, 0, 170 + i * 55, 0, Math.PI * 1.35);
        ctx.strokeStyle = `rgba(139, 92, 246, ${0.28 - i * 0.06})`;
        ctx.lineWidth = 2.5;
        ctx.stroke();
        ctx.restore();
      }

      for (let w = 0; w < 2; w++) {
        ctx.beginPath();
        const baseY = w === 0 ? H * 0.24 : H * 0.78;
        for (let x = 0; x <= W; x += 20) {
          const y = baseY + Math.sin(x * 0.007 + t * 2.2 + w * 2) * 26;
          if (x === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        }
        ctx.strokeStyle = w === 0 ? "rgba(168, 85, 247, 0.35)" : "rgba(139, 92, 246, 0.25)";
        ctx.lineWidth = 2.5;
        ctx.stroke();
      }

      for (const s of stars) {
        s.y -= s.vy;
        if (s.y < -10) {
          s.y = H + 10;
          s.x = Math.random() * W;
        }
        ctx.beginPath();
        ctx.arc(s.x, s.y, s.r, 0, Math.PI * 2);
        ctx.fillStyle = `rgba(196, 181, 253, ${s.a})`;
        ctx.fill();
      }

      requestAnimationFrame(render);
    }
    render();
  </script>
</body>
</html>
EOF

# تحميل ملف الصوت المباشر والتحقق من سلامته
AUDIO_READY=0
if command -v curl >/dev/null 2>&1; then
  if curl -fsSL --retry 5 --retry-delay 2 --max-time 60 "${AUDIO_URL}" -o "${LOCAL_AUDIO}" && [[ -s "${LOCAL_AUDIO}" ]]; then
    if ffmpeg -v error -i "${LOCAL_AUDIO}" -f null - 2>/dev/null; then
      AUDIO_READY=1
      echo "[INFO] تم التحقق من ملف الصوت بنجاح (النسبة: ${AUDIO_VOLUME})."
    else
      echo "[WARN] ملف الصوت المحمّل غير صالح؛ سيتم استخدام قناة صوت صامتة."
    fi
  else
    echo "[WARN] تعذر تحميل الصوت من الرابط؛ سيتم استخدام قناة صوت صامتة."
  fi
fi

python3 -m http.server "${HTTP_PORT}" --directory /tmp >/tmp/http_server.log 2>&1 &
HTTP_PID=$!

export DISPLAY=":${DISPLAY_NUM}"
Xvfb "${DISPLAY}" -screen 0 "${WIDTH}x${HEIGHT}x24" -ac -noreset >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!
sleep 2

"${BROWSER_BIN}" \
  --no-sandbox \
  --disable-setuid-sandbox \
  --disable-dev-shm-usage \
  --disable-gpu \
  --headless=new \
  --window-size="${WIDTH},${HEIGHT}" \
  --virtual-time-budget=1000000000 \
  "http://127.0.0.1:${HTTP_PORT}/stream_scene.html" >/tmp/chrome.log 2>&1 &
CHROME_PID=$!
sleep 3

TOTAL_SECONDS=$((STREAM_MINUTES * 60))
END_TIME=$(( $(date +%s) + TOTAL_SECONDS ))

echo "[INFO] بدء البث السلس لمدة ${STREAM_MINUTES} دقيقة (3 ساعات)..."

while true; do
  NOW=$(date +%s)
  REMAINING=$((END_TIME - NOW))
  if [[ "${REMAINING}" -le 0 ]]; then
    echo "[INFO] اكتملت مدة 3 ساعات بنجاح."
    break
  fi

  if [[ "${AUDIO_READY}" -eq 1 ]]; then
    ffmpeg -y \
      -f x11grab -draw_mouse 0 -framerate "${FPS}" -video_size "${WIDTH}x${HEIGHT}" -i "${DISPLAY}" \
      -stream_loop -1 -i "${LOCAL_AUDIO}" \
      -filter_complex "[1:a]volume=${AUDIO_VOLUME},aformat=sample_fmts=fltp:sample_rates=44100:channel_layouts=stereo[aout]" \
      -map 0:v -map "[aout]" \
      -t "${REMAINING}" \
      -c:v libx264 -preset veryfast -tune zerolatency \
      -b:v "${BITRATE}" -maxrate "${MAXRATE}" -bufsize "${BUFSIZE}" \
      -pix_fmt yuv420p -r "${FPS}" -g "$((FPS * 2))" -keyint_min "${FPS}" \
      -c:a aac -b:a 128k -ar 44100 \
      -f flv "${TARGET_RTMP}" || true
  else
    ffmpeg -y \
      -f x11grab -draw_mouse 0 -framerate "${FPS}" -video_size "${WIDTH}x${HEIGHT}" -i "${DISPLAY}" \
      -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 \
      -map 0:v -map 1:a \
      -t "${REMAINING}" \
      -c:v libx264 -preset veryfast -tune zerolatency \
      -b:v "${BITRATE}" -maxrate "${MAXRATE}" -bufsize "${BUFSIZE}" \
      -pix_fmt yuv420p -r "${FPS}" -g "$((FPS * 2))" -keyint_min "${FPS}" \
      -c:a aac -b:a 128k -ar 44100 \
      -f flv "${TARGET_RTMP}" || true
  fi

  NOW_AFTER=$(date +%s)
  if [[ "${NOW_AFTER}" -ge "${END_TIME}" ]]; then
    echo "[INFO] اكتملت مدة 3 ساعات بنجاح."
    break
  fi

  echo "[WARN] إعادة اتصال البث خلال 3 ثوانٍ..."
  sleep 3
done
