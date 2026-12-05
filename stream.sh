
#!/usr/bin/env bash
set -Eeuo pipefail

# -------- Restream --------
RESTREAM_KEY="re_12215822_event7443f45547114c8aaf6a9153b0da6831"
RESTREAM_SERVER="rtmp://live.restream.io/live"
RTMP_TARGET="${RESTREAM_SERVER%/}/${RESTREAM_KEY}"

# -------- Media sources --------
VIDEO_URL="https://www.image2url.com/r2/default/videos/1796469318087-d9c47bed-f6ee-491e-ab1b-13021571eb40.mp4"
AUDIO_URL="https://www.image2url.com/r2/default/audio/1796465109680-e6b6a911-a78a-43f0-8e81-26bbe4cd373b.mp3"

# -------- Broadcast settings --------
DURATION=10800
VIDEO_BITRATE="4000k"
AUDIO_BITRATE="128k"
AUDIO_VOLUME="0.30"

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

log "Downloading video source"

curl --location --fail --show-error \
  --retry 5 --retry-delay 3 \
  --connect-timeout 30 \
  --max-time 900 \
  "$VIDEO_URL" \
  --output "$VIDEO_FILE"

[[ -s "$VIDEO_FILE" ]] || {
  log "Video download failed or file is empty"
  exit 1
}

if ! ffprobe -v error -select_streams v:0 \
  -show_entries stream=codec_type \
  -of csv=p=0 "$VIDEO_FILE" | grep -q video; then
  log "Downloaded file does not contain a valid video stream"
  exit 1
fi

log "Downloading audio source"

AUDIO_OK=0

if curl --location --fail --silent --show-error \
  --retry 4 --retry-delay 3 \
  --connect-timeout 30 \
  --max-time 300 \
  "$AUDIO_URL" \
  --output "$AUDIO_FILE"; then

  if ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_type \
    -of csv=p=0 "$AUDIO_FILE" | grep -q audio; then
    AUDIO_OK=1
  fi
fi

if [[ "$AUDIO_OK" == "1" ]]; then
  log "Audio source is ready"
else
  log "Audio unavailable; using silent stereo fallback"
fi

log "Starting direct FFmpeg broadcast"
log "No browser, no HTML, no screen capture"

start_time=$SECONDS
end_time=$((start_time + DURATION))
failures=0

while (( SECONDS < end_time )); do
  remaining=$((end_time - SECONDS))

  if (( remaining <= 0 )); then
    break
  fi

  log "Connecting to Restream; remaining ${remaining}s"

  set +e

  if [[ "$AUDIO_OK" == "1" ]]; then
    ffmpeg -hide_banner -loglevel info -nostdin \
      -re \
      -stream_loop -1 -i "$VIDEO_FILE" \
      -re \
      -stream_loop -1 -i "$AUDIO_FILE" \
      -map 0:v:0 \
      -map 1:a:0 \
      -t "$remaining" \
      -c:v libx264 \
      -preset veryfast \
      -tune zerolatency \
      -pix_fmt yuv420p \
      -r 30 \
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
    result=$?
  else
    ffmpeg -hide_banner -loglevel info -nostdin \
      -re \
      -stream_loop -1 -i "$VIDEO_FILE" \
      -f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000" \
      -map 0:v:0 \
      -map 1:a:0 \
      -t "$remaining" \
      -c:v libx264 \
      -preset veryfast \
      -tune zerolatency \
      -pix_fmt yuv420p \
      -r 30 \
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
    result=$?
  fi

  set -e

  if (( SECONDS >= end_time )); then
    break
  fi

  failures=$((failures + 1))

  if (( failures >= 30 )); then
    log "Too many connection failures. Stopping to avoid endless retries."
    exit 1
  fi

  log "FFmpeg exited with code ${result}; retrying in 8 seconds"
  sleep 8
done

log "Broadcast duration completed"
