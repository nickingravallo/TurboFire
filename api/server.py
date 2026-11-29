"""Local JSON API for the TurboFire solver."""

import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
SOLVER = ROOT / "build" / (
    "solver-worker.exe" if os.name == "nt" else "solver-worker"
)
solve_slot = Lock()


def solve_arguments(payload):
    if not isinstance(payload, dict) or payload.keys() - {"board", "mode", "iterations", "setup"}:
        raise ValueError("Expected a JSON object with board and optional mode, iterations and setup")
    board = payload.get("board")
    if not isinstance(board, str) or not re.fullmatch(r"(?:[2-9TJQKA][shdc]){3,5}", board):
        raise ValueError("board must contain three to five cards, such as 2s7sJsQs")
    cards = re.findall(r"..", board)
    if len(set(cards)) != len(cards):
        raise ValueError("Duplicate board card")
    mode = payload.get("mode", "shared")
    if mode not in ("shared", "full"):
        raise ValueError("mode must be shared or full")
    iterations = payload.get("iterations", 1)
    if type(iterations) is not int or not 1 <= iterations <= 2147483647:
        raise ValueError("iterations must be a positive 32-bit integer")
    return [board, mode, str(iterations)]


RANKS = "AKQJT98765432"
HAND_CLASSES = {rank * 2 for rank in RANKS} | {
    high + low + suit
    for i, high in enumerate(RANKS)
    for low in RANKS[i + 1:]
    for suit in "so"
}
PLAYERS = ("hero", "villain")


def valid_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def tree_arguments(setup, directory):
    if not isinstance(setup, dict) or setup.keys() != {"ranges", "bets", "raise"}:
        raise ValueError("setup must include ranges, bets and raise")
    ranges, bets, raise_to = setup["ranges"], setup["bets"], setup["raise"]
    for field, name in ((ranges, "ranges"), (bets, "bets")):
        if not isinstance(field, dict) or field.keys() != set(PLAYERS):
            raise ValueError(f"{name} must include hero and villain")
    if raise_to is not None and (not valid_number(raise_to) or raise_to <= 1):
        raise ValueError("Raise multiplier must be greater than 1")

    for player in PLAYERS:
        weights = ranges[player]
        if (not isinstance(weights, dict) or weights.keys() - HAND_CLASSES
                or any(not valid_number(value) or not 0 <= value <= 1 for value in weights.values())):
            raise ValueError(f"{player.title()} range must contain hand classes with weights from 0 to 1")
        if not any(weights.values()):
            raise ValueError(f"Set a {player} range before solving")
        sizes = bets[player]
        if (not isinstance(sizes, list) or len(sizes) > 3
                or any(not valid_number(size) or size <= 0 for size in sizes)):
            raise ValueError(f"{player.title()} needs up to three positive bet sizes")

    paths = []
    for player in PLAYERS:
        path = directory / f"{player}.csv"
        rows = [f"{hand},{weight}" for hand, weight in ranges[player].items()]
        path.write_text("hand,weight\n" + "\n".join(rows) + "\n", encoding="ascii")
        paths.append(str(path))
    return [
        "--tree", *paths,
        *(",".join(map(str, bets[player])) for player in PLAYERS),
        "" if raise_to is None else str(raise_to),
    ]


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body):
        self.reply_json(status, json.dumps(body, allow_nan=False).encode())

    def reply_json(self, status, data):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/api/health":
            self.reply(200, {"status": "ok"})
            return
        self.reply(404, {"error": "Unknown route"})

    def do_POST(self):
        if urlsplit(self.path).path != "/api/solve":
            return self.reply(404, {"error": "Unknown route"})
        if self.headers.get_content_type() != "application/json":
            return self.reply(415, {"error": "Use application/json"})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if size < 1:
                raise ValueError("Expected a JSON request body")
            if size > 16384:
                return self.reply(413, {"error": "Request body exceeds 16384 bytes"})
            payload = json.loads(self.rfile.read(size).decode("utf-8"))
            args = solve_arguments(payload)
        except (ValueError, RecursionError) as error:
            return self.reply(400, {"error": str(error)})
        if not solve_slot.acquire(blocking=False):
            return self.reply(429, {"error": "A solve is already running"})
        try:
            if "setup" in payload:
                with TemporaryDirectory() as temp:
                    try:
                        options = tree_arguments(payload["setup"], Path(temp))
                    except (ValueError, OverflowError) as error:
                        return self.reply(400, {"error": str(error)})
                    completed = subprocess.run([SOLVER, *args, *options], capture_output=True, check=True)
                data = completed.stdout
            else:
                completed = subprocess.run([SOLVER, *args], capture_output=True, text=True, check=True)
                fields = dict(item.split("=", 1) for item in completed.stdout.split())
                result = {
                    "action_nodes": int(fields["action_nodes"]),
                    "strategy_bytes": int(fields["strategy_bytes"]),
                    "hero_ev": float(fields["hero_ev"]),
                }
                data = json.dumps(result, allow_nan=False).encode()
        except OSError:
            return self.reply(503, {"error": "Solver unavailable. Build the solver executable first."})
        except (subprocess.CalledProcessError, ValueError, KeyError) as error:
            if isinstance(error, subprocess.CalledProcessError) and error.returncode == 2:
                message = error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr
                return self.reply(400, {"error": message.strip()})
            self.log_error("Solver failed: %s", getattr(error, "stderr", None) or error)
            return self.reply(500, {"error": "Solver failed. See the server log."})
        finally:
            solve_slot.release()
        self.reply_json(200, data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default=8000, type=int)
    options = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", options.port), Handler) as server:
        print(f"TurboFire API listening on http://127.0.0.1:{server.server_port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
