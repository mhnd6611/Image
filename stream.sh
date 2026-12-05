
#!/usr/bin/env bash
set -Eeuo pipefail

# ================ STREAM SETTINGS ================
RESTREAM_KEY="re_12215822_event7443f45547114c8aaf6a9153b0da6831"
RESTREAM_RTMP_URL="rtmp://live.restream.io/live"
RTMP_TARGET="${RESTREAM_RTMP_URL%/}/${RESTREAM_KEY}"

AUDIO_URL="https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3"

WIDTH=1920
HEIGHT=1080
FPS=30
DURATION=10800
# ================================================

log() {
  echo "[$(date -u '+%H:%M:%S')] $*"
}

die() {
  log "ERROR: $*"
  exit 1
}

WORK="$(mktemp -d)"
AUDIO="$WORK/audio.mp3"
MAIN_TEXT="$WORK/main.txt"
SECOND_TEXT="$WORK/second.txt"

cleanup() {
  set +e
  [[ -n "${FFPID:-}" ]] && kill -INT "$FFPID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# Arabic text rendered directly into the video
printf '%s\n' \
  'بث دربحه في قناتي اليوتيوب' \
  'الرابط في البايو' > "$MAIN_TEXT"

printf '%s\n' \
  'الي يبي بث دربحه في قناتي اليوتيوب الرابط في البايو' \
  > "$SECOND_TEXT"

log "Downloading background audio"

AUDIO_OK=0

if curl -L --fail --silent --show-error \
  --retry 3 --connect-timeout 20 \
  "$AUDIO_URL" -o "$AUDIO"; then

  if ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_type \
    -of csv=p=0 "$AUDIO" | grep -q audio; then
    AUDIO_OK=1
  fi
fi

if [[ "$AUDIO_OK" == "1" ]]; then
  log "Audio loaded successfully"
  AUDIO_INPUT=(-stream_loop -1 -re -i "$AUDIO")
else
  log "Audio unavailable; using silent stereo fallback"
  AUDIO_INPUT=(-f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000")
fi

FONT="/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf"

[[ -f "$FONT" ]] || FONT="/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

log "Generating animated video directly with FFmpeg"
log "No HTML, no browser, no screen capture"

# Animated purple particles and waves
VIDEO_FILTER="
drawbox=x='W/2+sin(t*0.45)*430':y='H/2+cos(t*0.35)*250':w=520:h=520:color=0x8B5CF6@0.08:t=fill,
drawbox=x='W/2+sin(t*0.30+2)*600':y='H/2+cos(t*0.25+1)*350':w=300:h=300:color=0xA78BFA@0.07:t=fill,
drawbox=x='W/2+sin(t*0.70+4)*700':y='H/2+cos(t*0.50+3)*400':w=180:h=180:color=0x8B5CF6@0.10:t=fill,
drawtext=fontfile=${FONT}:text='DRB7H  •  LIVE':fontsize=42:fontcolor=0xC4B5FD:x=90:y=75,
drawtext=fontfile=${FONT}:textfile=${MAIN_TEXT}:reload=0:fontsize=68:fontcolor=white:line_spacing=24:x=(w-text_w)/2:y=350:shadowcolor=0x8B5CF6@0.35:shadowx=0:shadowy=3,
drawtext=fontfile=${FONT}:textfile=${SECOND_TEXT}:reload=0:fontsize=38:fontcolor=0xD8D0E8:x=(w-text_w)/2:y=610:shadowcolor=black:shadowx=2:shadowy=2,
drawtext=fontfile=${FONT}:text='%{pts\\:hms}':fontsize=48:fontcolor=white:box=1:boxcolor=0x171222@0.85:boxborderw=22:x=w-text_w-75:y=65,
drawbox=x=0:y=0:w=iw:h=5:color=0x8B5CF6@0.75:t=fill,
drawbox=x=0:y=ih-5:w=iw:h=5:color=0x8B5CF6@0.75:t=fill,
format=yuv420p
"

remaining=$DURATION
failures=0

while (( remaining > 0 )); do
  began=$SECONDS

  log "Connecting to Restream"

  set +e

  ffmpeg -hide_banner -loglevel warning -nostdin \
    -re \
    -f lavfi \
    -i "color=c=#090811:s=${WIDTH}x${HEIGHT}:r=${FPS},noise=alls=5:allf=t+u" \
    "${AUDIO_INPUT[@]}" \
    -filter_complex "$VIDEO_FILTER" \
    -map 0:v:0 -map 1:a:0 \
    -t "$remaining" \
    -c:v libx264 \
    -preset veryfast \
    -tune zerolatency \
    -pix_fmt yuv420p \
    -r "$FPS" \
    -b:v 4500k \
    -maxrate 4500k \
    -bufsize 9000k \
    -g 60 \
    -keyint_min 60 \
    -sc_threshold 0 \
    -c:a aac \
    -b:a 128k \
    -ar 48000 \
    -ac 2 \
    -af "volume=0.30,aresample=48000" \
    -f flv "$RTMP_TARGET" &
  FFPID=$!

  wait "$FFPID"
  result=$?
  set -e

  elapsed=$((SECONDS-began))

  if (( elapsed > remaining )); then
    elapsed=$remaining
  fi

  remaining=$((remaining-elapsed))

  if (( remaining <= 0 )); then
    break
  fi

  if (( elapsed < 10 )); then
    failures=$((failures+1))
  else
    failures=0
  fi

  if (( failures >= 20 )); then
    die "Too many connection failures. Check Restream settings."
  fi

  log "Stream interrupted. Reconnecting in 5 seconds."
  sleep 5
done

log "3-hour broadcast completed"
