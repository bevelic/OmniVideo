#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIMULATOR_UDID:?请指定已安装的 iPhone 模拟器 UDID}"
export PATH="$(dirname "$(rustup which --toolchain stable rustc)"):$PATH"
for tool in ffmpeg ffprobe yt-dlp python3; do command -v "$tool" >/dev/null; done
xcrun swift-format lint --strict -r Apps Share Tests UITests
cargo fmt --manifest-path Core/Cargo.toml --all -- --check
cargo clippy --locked --manifest-path Core/Cargo.toml --all-targets -- -D warnings
cargo test --locked --manifest-path Core/Cargo.toml
Scripts/build-core.sh

root="$(mktemp -d)"
mkdir "$root/media"
ffmpeg -loglevel error -f lavfi -i testsrc2=size=640x360:rate=24 -f lavfi -i sine=frequency=440 -t 4 -c:v libx264 -c:a aac "$root/media/clip.mp4"
ffmpeg -loglevel error -i "$root/media/clip.mp4" -codec copy -hls_time 2 -hls_playlist_type vod "$root/media/lesson.m3u8"
ffmpeg -nostdin -loglevel error -i "$root/media/clip.mp4" -t 2 \
  -map 0:v -map 0:v -map 0:a -map 0:a \
  -c:v:0 libx264 -b:v:0 160k -s:v:0 320x180 \
  -c:v:1 libvpx-vp9 -b:v:1 520k -deadline realtime -cpu-used 7 \
  -c:a:0 aac -b:a:0 64k -c:a:1 libopus -b:a:1 160k -ar:a:1 48000 \
  -f dash "$root/media/stream.mpd"
cat > "$root/media/feed.xml" <<'XML'
<rss><channel><item><guid>studio</guid><title>摄影工作室</title><enclosure url="http://127.0.0.1:39671/clip.mp4" type="video/mp4"/></item></channel></rss>
XML
cat > "$root/media/music.xml" <<'XML'
<rss><channel>
<item><guid>stage</guid><title>Official Concert</title></item>
<item><guid>diary</guid><title>Official Vlog</title></item>
<item><guid>studio</guid><title>Official Backstage</title></item>
</channel></rss>
XML
printf '%s\n' '<html><head><title>摄影教程</title></head><body><video controls preload="none" src="/clip.mp4"></video></body></html>' >"$root/media/lesson.html"
python3 - "$root/media" >"$root/media.log" 2>&1 <<'PY' &
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import sys

class MediaHandler(SimpleHTTPRequestHandler):
    rejected = set()

    def do_GET(self):
        if self.path.startswith("/members.mp4?"):
            if self.path not in self.rejected:
                self.rejected.add(self.path)
                self.send_error(401)
                return
            self.path = "/clip.mp4"
        super().do_GET()

handler = partial(MediaHandler, directory=sys.argv[1])
ThreadingHTTPServer(("127.0.0.1", 39671), handler).serve_forever()
PY
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for i in {1..20}; do
    kill -0 "$server" || { cat "$root/media.log"; exit 1; }
    if curl -fs "http://127.0.0.1:39671/feed.xml" | cmp -s - "$root/media/feed.xml"; then break; fi
    sleep 0.2
done
kill -0 "$server"
echo "Test artifacts $root"
for os in macOS iOS; do
    dest=platform=macOS
    if [[ "$os" == iOS ]]; then dest="platform=iOS Simulator,id=$SIMULATOR_UDID"; fi
    xcodebuild -project OmniVideo.xcodeproj -scheme "OmniVideo-$os" -configuration Debug \
        -parallel-testing-enabled NO -derivedDataPath "$root/build" -destination "$dest" test
    xcodebuild -project OmniVideo.xcodeproj -scheme "OmniVideo-$os" -configuration Release \
        -derivedDataPath "$root/build" -destination "$dest" build
done
