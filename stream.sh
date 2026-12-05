
#!/usr/bin/env bash
set -Eeuo pipefail

log() { echo "[$(date -u '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

: "${RESTREAM_KEY:?Set RESTREAM_KEY in GitHub Secrets}"

WIDTH=1920
HEIGHT=1080
FPS=30
DURATION=10800
RTMP_URL="${RESTREAM_RTMP_URL:-rtmp://live.restream.io/live}"
AUDIO_URL="${AUDIO_URL:-https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3}"

RTMP_TARGET="${RTMP_URL%/}/${RESTREAM_KEY}"
WORK="$(mktemp -d)"
HTML="$WORK/index.html"
AUDIO="$WORK/audio.mp3"

cleanup() {
  set +e
  [[ -n "${FFPID:-}" ]] && kill -INT "$FFPID" 2>/dev/null
  [[ -n "${BROWSER_PID:-}" ]] && kill "$BROWSER_PID" 2>/dev/null
  [[ -n "${HTTP_PID:-}" ]] && kill "$HTTP_PID" 2>/dev/null
  [[ -n "${XVFB_PID:-}" ]] && kill "$XVFB_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

cat > "$HTML" <<'HTML'
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="UTF-8">
<style>
*{box-sizing:border-box}
html,body{margin:0;width:1920px;height:1080px;overflow:hidden}
body{font-family:"Noto Sans Arabic",Tahoma,sans-serif;color:#fff;
background:radial-gradient(ellipse at 50% 45%,#24143e,#090811 70%)}
canvas{position:absolute;inset:0;width:1920px;height:1080px}
.glow{position:absolute;width:900px;height:900px;border:1px solid #8b5cf622;
border-radius:50%;left:510px;top:90px;box-shadow:0 0 100px #8b5cf622}
.card{position:absolute;left:170px;right:170px;top:290px;height:500px;
display:flex;flex-direction:column;align-items:center;justify-content:center;
border:1px solid #a78bfa55;border-radius:38px;
background:linear-gradient(135deg,#211833dd,#0c0b15ee);
box-shadow:0 30px 100px #0008,inset 0 1px #ffffff22}
h1{font-size:62px;line-height:1.65;text-align:center;margin:0 65px;
font-weight:900;text-shadow:0 0 30px #8b5cf644}
p{font-size:35px;color:#d2c6e8;margin:35px 60px 0;text-align:center}
.purple{color:#c4b5fd}
.counter{position:absolute;top:55px;right:65px;padding:22px 28px;
border:1px solid #a78bfa66;border-radius:20px;background:#171222dd;
font:800 40px monospace;direction:ltr;text-shadow:0 0 25px #8b5cf6}
.brand{position:absolute;top:65px;left:70px;font:900 28px Arial;
letter-spacing:4px;color:#c4b5fd}
.footer{position:absolute;bottom:55px;left:75px;right:75px;
text-align:center;color:#8e81a8;font-size:20px}
</style>
</head>
<body>
<canvas id="fx" width="1920" height="1080"></canvas>
<div class="glow"></div>
<div class="brand">DRB7H • LIVE</div>
<div id="clock" class="counter">00:00:00</div>
<div class="card">
<h1>بث دربحه في قناتي اليوتيوب<br>
<span class="purple">الرابط في البايو</span></h1>
<p>الي يبي بث دربحه في قناتي اليوتيوب الرابط في البايو</p>
</div>
<div class="footer">بث مباشر مستمر • DRB7H</div>
<script>
const clock=document.getElementById("clock");
let start=performance.now();
function tick(){
 let s=Math.floor((performance.now()-start)/1000);
 let h=Math.floor(s/3600),m=Math.floor(s%3600/60),v=s%60;
 clock.textContent=[h,m,v].map(x=>String(x).padStart(2,"0")).join(":");
 requestAnimationFrame(tick);
}
tick();
const c=document.getElementById("fx"),ctx=c.getContext("2d");
const pts=Array.from({length:85},()=>({
 x:Math.random()*1920,y:Math.random()*1080,
 r:Math.random()*2+.5,v:Math.random()*.45+.1
}));
function draw(){
 ctx.clearRect(0,0,1920,1080);
 for(const p of pts){
  p.y-=p.v;if(p.y<0)p.y=1080;
  ctx.beginPath();ctx.arc(p.x,p.y,p.r,0,Math.PI*2);
  ctx.fillStyle="#c4b5fd88";ctx.fill();
 }
 requestAnimationFrame(draw);
}
draw();
</script>
</body>
</html>
HTML

log "Installing Arabic font cache"
fc-cache -f >/dev/null 2>&1 || true

log "Downloading audio"
AUDIO_OK=0
if curl -L --fail --silent --show-error \
  --retry 3 --connect-timeout 15 \
  "$AUDIO_URL" -o "$AUDIO"; then
  if ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_type \
    -of csv=p=0 "$AUDIO" | grep -q audio; then
    AUDIO_OK=1
  fi
fi

if [[ "$AUDIO_OK" == "1" ]]; then
  AUDIO_ARGS=(-stream_loop -1 -re -i "$AUDIO")
else
  log "Audio unavailable; using silent stereo fallback"
  AUDIO_ARGS=(-f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000")
fi

Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp &
XVFB_PID=$!
export DISPLAY=:99
sleep 3

python3 -m http.server 8765 --directory "$WORK" --bind 127.0.0.1 &
HTTP_PID=$!

for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8765/index.html >/dev/null; then
    break
  fi
  sleep 1
done

curl -fsS http://127.0.0.1:8765/index.html >/dev/null ||
  die "Local scene server failed"

NODE_MODULES="${PLAYWRIGHT_NODE_MODULES:-$RUNNER_TEMP/stream-runtime/node_modules}"
export NODE_PATH="$NODE_MODULES"

cat > "$WORK/browser.cjs" <<'JS'
const {chromium}=require("playwright");
(async()=>{
 const b=await chromium.launch({headless:false,args:[
  "--no-sandbox","--disable-dev-shm-usage","--kiosk",
  "--window-size=1920,1080","--force-device-scale-factor=1",
  "--autoplay-policy=no-user-gesture-required"
 ]});
 const p=await b.newPage({viewport:{width:1920,height:1080}});
 await p.goto("http://127.0.0.1:8765/index.html",{waitUntil:"load"});
 await p.evaluate(()=>document.fonts.ready);
 console.log("SCENE_READY");
 await new Promise(()=>{});
})().catch(e=>{console.error(e);process.exit(1)});
JS

node "$WORK/browser.cjs" >"$WORK/browser.log" 2>&1 &
BROWSER_PID=$!
sleep 8

log "Starting 180-minute RTMP broadcast"
remaining=$DURATION
failures=0

while (( remaining > 0 )); do
  began=$SECONDS
  set +e

  ffmpeg -hide_banner -loglevel warning -nostdin \
    -thread_queue_size 1024 \
    -f x11grab -draw_mouse 0 -framerate "$FPS" \
    -video_size "${WIDTH}x${HEIGHT}" -i :99.0 \
    "${AUDIO_ARGS[@]}" \
    -map 0:v:0 -map 1:a:0 \
    -t "$remaining" \
    -c:v libx264 -preset veryfast -tune zerolatency \
    -pix_fmt yuv420p -r "$FPS" \
    -b:v 4500k -maxrate 4500k -bufsize 9000k \
    -g 60 -keyint_min 60 -sc_threshold 0 \
    -c:a aac -b:a 128k -ar 48000 -ac 2 \
    -af "volume=0.30,aresample=48000" \
    -f flv "$RTMP_TARGET" &
  FFPID=$!
  wait "$FFPID"
  result=$?
  set -e

  elapsed=$((SECONDS-began))
  (( elapsed > remaining )) && elapsed=$remaining
  remaining=$((remaining-elapsed))

  if (( remaining <= 0 )); then
    break
  fi

  if (( elapsed < 10 )); then
    failures=$((failures+1))
  else
    failures=0
  fi

  (( failures >= 20 )) &&
    die "Repeated RTMP failures. Check Restream key and URL."

  log "Connection interrupted; retrying in 5 seconds"
  sleep 5
done

log "Broadcast finished"
