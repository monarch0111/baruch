# Serves the browser test page on localhost and prints what the page reports.
# Usage: web-call-server.py <repo folder> <folder for the port, ready and start files>
import http.server, os, sys
root, tmp = sys.argv[1:]
files = {"/": ("Tests/web-call.html", "text/html"), "/them.wav": ("build/audio/them.wav", "audio/wav")}
class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path
        if path == "/start":
            started = os.path.exists(f"{tmp}/start")
            body = open(f"{tmp}/start", "rb").read() if started else b""
            self.send_response(200 if started else 204); self.end_headers(); self.wfile.write(body); return
        if path not in files: return self.send_error(404)
        name, kind = files[path]
        body = open(f"{root}/{name}", "rb").read()
        self.send_response(200); self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        text = self.rfile.read(int(self.headers["Content-Length"])).decode()
        print("page: " + text + "\n", end="")
        if text == "ready": open(f"{tmp}/ready", "w").close()
        self.send_response(204); self.end_headers()
    def log_message(self, *a): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
open(f"{tmp}/port", "w").write(str(server.server_port))
server.serve_forever()
