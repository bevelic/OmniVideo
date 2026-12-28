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
printf '%s\n' '<html><head><meta charset="utf-8"><title>摄影教程</title></head><body><video controls preload="none" src="/clip.mp4"></video></body></html>' >"$root/media/lesson.html"
python3 - "$root/media" >"$root/media.log" 2>&1 <<'PY' &
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import sys
from urllib.parse import unquote

class MediaHandler(SimpleHTTPRequestHandler):
    rejected = set()

    uploads = {}

    def reply(self, code, body=b"", length=None):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body) if length is None else length))
        if self.path in self.uploads:
            self.send_header("ETag", '"recorded"')
        self.end_headers()
        self.wfile.write(body)

    def dav(self):
        if not self.path.startswith("/dav/"):
            return False
        if self.headers.get("Authorization") != "Basic bGVuczpoYXJib3I=":
            self.reply(401)
        elif self.headers.get("Cookie"):
            self.reply(403)
        elif self.path.startswith("/dav/redirect"):
            self.send_response(302)
            self.send_header("Location", "/dav/")
            self.end_headers()
        else:
            return True
        return False

    def do_PROPFIND(self):
        if self.dav():
            if self.headers.get("Depth") != "0":
                return self.reply(400)
            self.reply(207, b'<d:multistatus xmlns:d="DAV:"><d:response><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response></d:multistatus>')

    def do_MKCOL(self):
        if self.dav():
            self.reply(201)

    def do_HEAD(self):
        if not self.path.startswith("/dav/"):
            return super().do_HEAD()
        if self.dav():
            if self.path in self.uploads:
                return self.reply(200, length=len(self.uploads[self.path]))
            self.reply(404)

    def do_PUT(self):
        if self.dav():
            if self.headers.get("If-None-Match") != "*" or self.path in self.uploads:
                return self.reply(412)
            if "夜景 · X" not in unquote(self.path):
                return self.reply(400)
            self.uploads[self.path] = self.rfile.read(int(self.headers["Content-Length"]))
            self.reply(201)

    def do_GET(self):
        if self.path.startswith("/dav/"):
            if self.dav():
                self.reply(200, self.uploads[self.path])
            return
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
