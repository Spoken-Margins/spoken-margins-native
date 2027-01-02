"""The post-deploy share-link check (#7264), against a local host whose routes can be taken away. The real link server
answers it in Web/e2e/link-real-server.spec.ts."""
import contextlib
import io
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'ops/server-deploy'))
import live_link_probe as probe  # noqa: E402

APP = b'<!doctype html><html><head><base href="/" /></head></html>'


class Host(BaseHTTPRequestHandler):
    removed: tuple = ()
    methods: set = set()

    def do_GET(self):
        path = self.path
        self.methods.add(self.command)
        if any(path.startswith(prefix) for prefix in self.removed):
            return self.answer(404, 'text/plain', b'404 page not found')
        if path.startswith('/web/'):
            return self.answer(200, 'text/html; charset=utf-8', APP)
        if path.endswith(('/preview', '/packet', '/reply')):
            return self.answer(404, 'application/json', b'{"error":"not_found"}')
        if path.endswith('.mjs'):
            return self.answer(200, 'text/javascript; charset=utf-8', b'export {}')
        if path.endswith('card.png'):
            return self.answer(200, 'image/png', b'\x89PNG')
        return self.answer(404, 'text/html; charset=utf-8', b'<!doctype html><html></html>')

    def answer(self, status, kind, body):
        self.send_response(status)
        self.send_header('Content-Type', kind)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class LiveLinkProbe(unittest.TestCase):
    def setUp(self):
        self.httpd = ThreadingHTTPServer(('127.0.0.1', 0), Host)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)
        self.base = f'http://127.0.0.1:{self.httpd.server_address[1]}'
        Host.removed, Host.methods = (), set()

    def run_probe(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = probe.main([*argv, '--attempts', '2'], sleep=lambda _: None)
        return code, out.getvalue()

    def test_both_hosts_pass_and_only_gets_are_sent(self):
        code, said = self.run_probe('--server', self.base, '--web', self.base + '/web')
        self.assertEqual(code, 0, said)
        self.assertEqual(Host.methods, {'GET'})

    def test_a_server_without_its_link_routes_fails(self):
        Host.removed = ('/l/',)
        code, said = self.run_probe('--server', self.base)
        self.assertEqual(code, 1)
        self.assertEqual(said.count('::error'), len(probe.SERVER))

    def test_a_web_host_without_the_quote_route_fails(self):
        Host.removed = ('/web/q',)
        code, said = self.run_probe('--web', self.base + '/web')
        self.assertEqual(code, 1)
        self.assertIn('/web/q/', said)

    def test_no_answer_fails(self):
        self.assertEqual(self.run_probe('--web', 'http://127.0.0.1:1')[0], 1)

    def test_both_deploys_run_it_and_the_server_one_has_the_file(self):
        server = (ROOT / '.github/workflows/smserver-deploy.yml').read_text()
        web = (ROOT / '.github/workflows/deploy-web.yml').read_text()
        self.assertIn('ops/server-deploy/live_link_probe.py --server https://spokenmargins.com', server)
        self.assertIn('sparse-checkout: ops/server-deploy', server)
        self.assertIn('ops/server-deploy/live_link_probe.py --web https://app.spokenmargins.com', web)


if __name__ == '__main__':
    unittest.main()
