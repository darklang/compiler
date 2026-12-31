"""Check the TechEmpower response contract before measuring either server."""

import io
import unittest
from email.utils import formatdate
from unittest.mock import patch

from server.run import verify_tfb


class ServerTests(unittest.TestCase):
    def verify(self, path, depth, body, content_type):
        headers = (f"HTTP/1.1 200 OK\r\nServer: fixture\r\nDate: {formatdate(usegmt=True)}\r\n"
                   f"Content-Type: {content_type}\r\nContent-Length: {len(body)}\r\n\r\n")
        with patch("server.run.socket.create_connection") as connect:
            sock = connect.return_value.__enter__.return_value
            sock.makefile.return_value = io.BytesIO((headers.encode() + body) * (2 * depth))
            verify_tfb(8000, path, depth)
            self.assertEqual(sock.sendall.call_count, 2)
            for batch in sock.sendall.call_args_list:
                self.assertEqual(batch.args[0].count(f"GET {path} HTTP/1.1".encode()), depth)

    def test_accepts_axum_charset_and_json(self):
        self.verify("/plaintext", 16, b"Hello, World!", "text/plain; charset=utf-8")
        self.verify("/json", 1, b'{"message":"Hello, World!"}', "application/json")

    def test_rejects_wrong_content_type_or_body(self):
        with self.assertRaisesRegex(ValueError, "invalid TFB response"):
            self.verify("/plaintext", 16, b"Hello, World!", "application/json")
        with self.assertRaisesRegex(ValueError, "invalid TFB body"):
            self.verify("/json", 1, b'{"message":"Hello"}', "application/json")
