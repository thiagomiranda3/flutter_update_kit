"""Serve only verified fixture assets and observe native, sequential relaunches."""
import http.server
import json
import subprocess
import threading
from urllib.parse import urlsplit


class SparkleHost(http.server.ThreadingHTTPServer):
    def __init__(self):
        super().__init__(('127.0.0.1', 0), Handler)
        self.feeds = {}
        self.assets = {}
        self.events = []
        self.transfers = []
        self.done = threading.Event()
        self.lock = threading.Lock()

    @property
    def prefix(self):
        return f'http://127.0.0.1:{self.server_port}/'

    def exercise(self, app, identifier, expected, inventory):
        self.identifier = identifier
        self.app = app
        self.expected = expected
        self.inventory = inventory
        thread = threading.Thread(target=self.serve_forever, daemon=True)
        thread.start()
        try:
            subprocess.run([app / 'Contents/MacOS' / app.stem], check=True,
                           timeout=110, env={'PATH': '/usr/bin:/bin'})
            if not self.done.wait(125):
                raise RuntimeError(f'Missing automatic relaunch: {self.events}')
            with self.lock:
                if self.events != ['frame/1', 'saved/1', 'frame/2', 'saved/2', 'frame/3', 'done/3']:
                    raise RuntimeError(f'Unexpected lifecycle: {self.events}')
                if self.transfers != [(1, '.delta', 200), (2, '.delta', 404), (2, '.zip', 200)]:
                    raise RuntimeError(f'Unexpected transfers: {self.transfers}')
                print(json.dumps(dict(nativeSparkle=self.events, transfers=self.transfers)), flush=True)
        finally:
            self.shutdown()
            thread.join()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        s = self.server
        path = urlsplit(self.path).path
        with s.lock:
            marker = '/' + s.identifier + '/'
            if path.startswith(marker):
                event = path[len(marker):]
                if event not in {'frame/1', 'frame/2', 'frame/3', 'saved/1', 'saved/2',
                                 'failure/1', 'failure/2', 'failure/3', 'done/3'}:
                    self.send_error(404)
                    return
                build = int(event[-1])
                if event.startswith('frame/') and s.inventory(s.app) != s.expected[build]:
                    event = 'failure/identity'
                s.events.append(event)
                self.send_response(204)
                self.end_headers()
                if event == 'done/3' or event.startswith('failure/'):
                    s.done.set()
                return
            version = s.events.count('frame/1') + s.events.count('frame/2')
            if path == '/appcast.xml' and version in (1, 2):
                data = s.feeds[version + 1]
            elif path in s.assets:
                asset = s.assets[path]
                missing = version == 2 and asset.suffix == '.delta'
                s.transfers.append((version, asset.suffix, 404 if missing else 200))
                if missing:
                    self.send_error(404)
                    return
                data = asset.read_bytes()
            else:
                self.send_error(404)
                return
        self.send_response(200)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
