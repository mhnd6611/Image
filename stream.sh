#!/usr/bin/env bash
set -euo pipefail

# إعدادات Restream والبث
RESTREAM_URL="${RESTREAM_URL:-rtmp://live.restream.io/live}"
STREAM_KEY="${RESTREAM_KEY:-re_12394050_event67e185b829014094a368d4e64b5c4241}"
TARGET_RTMP="${RESTREAM_URL%/}/${STREAM_KEY}"

# رابط الصوت المباشر ونسبة الصوت (30% = 0.30)
AUDIO_URL="${AUDIO_URL:-https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3}"
AUDIO_VOLUME="${AUDIO_VOLUME:-0.30}"
LOCAL_AUDIO="/tmp/stream_audio.mp3"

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
  rm -f "${LOCAL_AUDIO}" /tmp/http_server.log /tmp/xvfb.log /tmp/chrome.log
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

# تشغيل خادم محلي لخدمة index.html
python3 -m http.server "${HTTP_PORT}" --directory . >/tmp/http_server.log 2>&1 &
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
  "http://127.0.0.1:${HTTP_PORT}/index.html" >/tmp/chrome.log 2>&1 &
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
