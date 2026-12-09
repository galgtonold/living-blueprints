"""Minimal Source RCON client for driving a headless Factorio server."""
import socket
import struct

SERVERDATA_AUTH = 3
SERVERDATA_EXECCOMMAND = 2


class Rcon:
    def __init__(self, host: str, port: int, password: str, timeout: float = 30.0):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self._request_id = 1
        self._send(SERVERDATA_AUTH, password)
        response_id, _, _ = self._receive()
        if response_id == -1:
            raise RuntimeError("RCON authentication failed")

    def _send(self, packet_type: int, body: str) -> None:
        self._request_id += 1
        payload = struct.pack("<ii", self._request_id, packet_type) + body.encode("utf-8") + b"\x00\x00"
        self.sock.sendall(struct.pack("<i", len(payload)) + payload)

    def _receive(self):
        size = struct.unpack("<i", self._read_exact(4))[0]
        data = self._read_exact(size)
        request_id, packet_type = struct.unpack("<ii", data[:8])
        body = data[8:-2].decode("utf-8", errors="replace")
        return request_id, packet_type, body

    def _read_exact(self, count: int) -> bytes:
        chunks = b""
        while len(chunks) < count:
            chunk = self.sock.recv(count - len(chunks))
            if not chunk:
                raise ConnectionError("RCON connection closed")
            chunks += chunk
        return chunks

    def command(self, text: str) -> str:
        self._send(SERVERDATA_EXECCOMMAND, text)
        _, _, body = self._receive()
        return body

    def close(self) -> None:
        self.sock.close()
