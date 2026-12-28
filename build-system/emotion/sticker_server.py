"""Stands in for the sticker backend in the simulator tests: serves /s/<hash>.mp4 on this machine only.

Usage: sticker_server.py <port> <folder with the stickers> <hash to answer slowly for>
"""
import os
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, folder, slow_hash = int(sys.argv[1]), sys.argv[2], sys.argv[3]
SLOW_SECONDS = 4


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        match = re.fullmatch(r'/s/([0-9a-f]{64})\.mp4', self.path)
        path = os.path.join(folder, match.group(1) + '.mp4') if match else ''
        if not os.path.isfile(path):
            self.send_error(404)
            return
        if match.group(1) == slow_hash:
            time.sleep(SLOW_SECONDS)
        with open(path, 'rb') as file:
            body = file.read()
        self.send_response(200)
        self.send_header('Content-Type', 'video/mp4')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


ThreadingHTTPServer(('127.0.0.1', port), Handler).serve_forever()
