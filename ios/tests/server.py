"""Serves www/ at localhost:8123 and prints what the page reports."""
import http.server, os, urllib.parse
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "www"))
class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/log?"):
            print("PAGE", urllib.parse.unquote(self.path[5:]), flush=True)
            self.send_response(204); self.end_headers(); return
        super().do_GET()
    def log_message(self, *args): pass
http.server.ThreadingHTTPServer(("127.0.0.1", 8123), Handler).serve_forever()
