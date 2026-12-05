#!/usr/bin/env bash
set -Eeuo pipefail

# ================= RESTREAM =================
RESTREAM_KEY="re_12215822_event7443f45547114c8aaf6a9153b0da6831"
RESTREAM_SERVER="rtmp://live.restream.io/live"
RTMP_TARGET="${RESTREAM_SERVER%/}/${RESTREAM_KEY}"

# ================= MEDIA ==================
VIDEO_URL="https://raw.githubusercontent.com/mhnd6611/Image/main/lv_0_20261205141441.mp4"

AUDIO_URL="https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3"

# ================= SETTINGS ===============
DURATION=10800
FPS=30
VIDEO_BITRATE="4000k"
AUDIO_BITRATE="128k"
AUDIO_VOLUME="0.30"
# =========================================

WORK="$(mktemp -d)"
VIDEO_FILE="$WORK/video.mp4"
AUDIO_FILE="$WORK/audio.mp3"

log() {
  echo "[$(date -u '+%H:%M:%S')] $*"
}

cleanup() {
  set +e
  [[ -n "${FFPID:-}" ]] && kill -INT "$FFPID" 2>/dev/null
  rm -rf "$WORK"
}

trap cleanup EXIT INT TERM

# ---------- Download video ----------
log "Downloading video from GitHub Raw"

curl -fL \
  --retry 5 \
  --retry-delay 5 \
  --retry-all-errors \
  --connect-timeout 30 \
  --max-time 1200 \
  "$VIDEO_URL" \
  -o "$VIDEO_FILE"

if [[ ! -s "$VIDEO_FILE" ]]; then
  log "ERROR: Video download is empty"
  exit 1
fi

if ! ffprobe -v error \
  -select_streams v:0 \
  -show_entries stream=codec_type \
  -of csv=p=0 "$VIDEO_FILE" | grep -q video; then
  log "ERROR: Downloaded file is not a valid video"
  exit 1
fi

log "Video downloaded and verified"

# ---------- Download audio ----------
log "Downloading MP3 audio"

AUDIO_OK=0

if curl -fL \
  --retry 5 \
  --retry-delay 4 \
  --retry-all-errors \
  --connect-timeout 30 \
  --max-time 300 \
  "$AUDIO_URL" \
  -o "$AUDIO_FILE"; then

  if ffprobe -v error \
    -select_streams a:0 \
    -show_entries stream=codec_type \
    -of csv=p=0 "$AUDIO_FILE" | grep -q audio; then
    AUDIO_OK=1
  fi
fi

if [[ "$AUDIO_OK" == "1" ]]; then
  log "MP3 audio verified"
else
  log "Audio unavailable; using silent fallback"
fi

# ---------- Broadcast timer ----------
START_TIME=$SECONDS
END_TIME=$((START_TIME + DURATION))
RETRIES=0

log "Starting 3-hour broadcast"
log "Video and audio will loop automatically"
log "Audio volume: 30 percent"

while (( SECONDS < END_TIME )); do
  REMAINING=$((END_TIME - SECONDS))

  (( REMAINING <= 0 )) && break

  log "Connecting to Restream"

  set +e

  if [[ "$AUDIO_OK" == "1" ]]; then

    ffmpeg -hide_banner -loglevel warning -nostdin \
      -re \
      -stream_loop -1 \
      -i "$VIDEO_FILE" \
      -re \
      -stream_loop -1 \
      -i "$AUDIO_FILE" \
      -map 0:v:0 \
      -map 1:a:0 \
      -t "$REMAINING" \
      -c:v libx264 \
      -preset veryfast \
      -tune zerolatency \
      -pix_fmt yuv420p \
      -r "$FPS" \
      -b:v "$VIDEO_BITRATE" \
      -maxrate "$VIDEO_BITRATE" \
      -bufsize 8000k \
      -g 60 \
      -keyint_min 60 \
      -sc_threshold 0 \
      -c:a aac \
      -b:a "$AUDIO_BITRATE" \
      -ar 48000 \
      -ac 2 \
      -af "volume=${AUDIO_VOLUME},aresample=48000" \
      -flvflags no_duration_filesize \
      -f flv "$RTMP_TARGET"

    RESULT=$?

  else

    ffmpeg -hide_banner -loglevel warning -nostdin \
      -re \
      -stream_loop -1 \
      -i "$VIDEO_FILE" \
      -f lavfi \
      -i "anullsrc=channel_layout=stereo:sample_rate=48000" \
      -map 0:v:0 \
      -map 1:a:0 \
      -t "$REMAINING" \
      -c:v libx264 \
      -preset veryfast \
      -tune zerolatency \
      -pix_fmt yuv420p \
      -r "$FPS" \
      -b:v "$VIDEO_BITRATE" \
      -maxrate "$VIDEO_BITRATE" \
      -bufsize 8000k \
      -g 60 \
      -keyint_min 60 \
      -sc_threshold 0 \
      -c:a aac \
      -b:a "$AUDIO_BITRATE" \
      -ar 48000 \
      -ac 2 \
      -flvflags no_duration_filesize \
      -f flv "$RTMP_TARGET"

    RESULT=$?
  fi

  set -e

  (( SECONDS >= END_TIME )) && break

  RETRIES=$((RETRIES + 1))

  if (( RETRIES > 30 )); then
    log "ERROR: Too many RTMP connection failures"
    exit 1
  fi

  log "Connection ended (code $RESULT)"
  log "Retrying in 8 seconds"

  sleep 8
done

log "Broadcast finished after 180 minutes"
