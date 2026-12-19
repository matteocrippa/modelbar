#!/usr/bin/env python3
"""End-to-end check of a Strata server using curl.

Starts `strata serve` (foreground, mock engine by default) on a free port,
waits for it to warm up, then exercises the HTTP surface with curl:
/v1/models, /v1/chat/completions (plain and streamed), /v1/messages and the
invalid-JSON error shape. Stops the server on exit.

Usage:
    python3 scripts/strata_e2e.py                 # mock engine, fast
    python3 scripts/strata_e2e.py --real          # real model via strata launch
    python3 scripts/strata_e2e.py --real --context 32k
    python3 scripts/strata_e2e.py --url http://127.0.0.1:8097  # existing server

Exit code 0 when every check passes, 1 otherwise.
"""

import argparse
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

STRATA = shutil.which("strata") or os.path.expanduser("~/.local/bin/strata")
DEFAULT_MODEL = os.path.expanduser(
    "~/.cache/huggingface/hub/models--strata-engine--Qwen4-35B-A3B-Strata/snapshots/"
    "7075570aadec5c33168c9295521d032bc2b83c48"
)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def curl(*args, timeout=120):
    cmd = ["curl", "-s", "--max-time", str(timeout), *args]
    out = subprocess.run(cmd, capture_output=True, text=True)
    return out.stdout, out.returncode


def wait_ready(url, timeout, label="server"):
    deadline = time.time() + timeout
    started = time.time()
    while time.time() < deadline:
        code, _ = curl("-o", "/dev/null", "-w", "%{http_code}", f"{url}/v1/models", timeout=3)
        if code == "200":
            print(f"  ready after {time.time() - started:.1f}s")
            return True
        time.sleep(1)
    print(f"  {label} did not answer within {timeout}s")
    return False


def check(name, condition, detail=""):
    mark = "ok" if condition else "FAIL"
    print(f"  [{mark}] {name}" + (f" - {detail}" if detail and not condition else ""))
    return condition


def run_checks(url):
    passed = True

    body, _ = curl(f"{url}/v1/models")
    try:
        model = json.loads(body)["data"][0]["id"]
    except (ValueError, KeyError, IndexError):
        model = None
    passed &= check("/v1/models lists one model", model is not None, body[:200])
    print(f"       model: {model}")

    body, _ = curl("-X", "POST", f"{url}/v1/chat/completions",
                   "-H", "Content-Type: application/json",
                   "-d", json.dumps({"messages": [{"role": "user", "content": "hi"}], "max_tokens": 8}))
    try:
        chat = json.loads(body)
    except ValueError:
        chat = {}
    passed &= check(
        "/v1/chat/completions returns an OpenAI response",
        chat.get("object") == "chat.completion" and bool(chat.get("choices")) and bool(chat.get("usage")),
        body[:300],
    )

    body, _ = curl("-N", "-X", "POST", f"{url}/v1/chat/completions",
                   "-H", "Content-Type: application/json",
                   "-d", json.dumps({"messages": [{"role": "user", "content": "hi"}], "max_tokens": 8, "stream": True}))
    passed &= check(
        "streamed chat sends SSE chunks and [DONE]",
        "chat.completion.chunk" in body and "[DONE]" in body,
        body[:300],
    )

    body, _ = curl("-X", "POST", f"{url}/v1/messages",
                   "-H", "Content-Type: application/json",
                   "-d", json.dumps({"max_tokens": 8, "messages": [{"role": "user", "content": "hi"}]}))
    try:
        message = json.loads(body)
    except ValueError:
        message = {}
    passed &= check(
        "/v1/messages returns an Anthropic message",
        message.get("type") == "message" and message.get("role") == "assistant" and "content" in message,
        body[:300],
    )

    body, code = curl("-X", "POST", f"{url}/v1/chat/completions",
                      "-H", "Content-Type: application/json", "-d", "not json",
                      "-w", "\n%{http_code}")
    raw, _, status = body.rpartition("\n")
    try:
        error = json.loads(raw).get("error", {})
    except ValueError:
        error = {}
    passed &= check(
        "invalid JSON returns 400 invalid_request_error",
        error.get("type") == "invalid_request_error" and status == "400",
        f"{status} {raw[:200]}",
    )
    return passed


def mock_server(port, workdir):
    tokenizer = os.path.join(workdir, "tokenizer")
    os.makedirs(tokenizer, exist_ok=True)
    with open(os.path.join(tokenizer, "tokenizer.json"), "w") as f:
        f.write('{"version":"1.0","model":{"type":"BPE","vocab":{"a":0,"b":1,"<unk>":2},"merges":[]},"added_tokens":[]}')
    profile = os.path.join(workdir, "profile.json")
    with open(profile, "w") as f:
        json.dump({"model_name": "e2e-mock", "arch": "qwen4exp_q4_lite", "exe": "mock", "args": [], "tokenizer": tokenizer}, f)
    return subprocess.Popen(
        [STRATA, "serve", "--profile", profile, "--engine", "mock", "--port", str(port), "--output", "jsonl"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )


def real_server(port, model_path, context):
    subprocess.run(
        [STRATA, "launch", "--model-path", model_path, "--port", str(port),
         "--no-tui", "--yes", "--context", context],
        capture_output=True, text=True,
    )


def stop_everything(proc):
    if proc is not None and proc.poll() is None:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    subprocess.run([STRATA, "launch", "--stop"], capture_output=True, text=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--url", help="check an already running server instead of starting one")
    parser.add_argument("--real", action="store_true", help="start the real model instead of the mock engine")
    parser.add_argument("--model-path", default=DEFAULT_MODEL)
    parser.add_argument("--context", default="32k", help="context for --real (32k fits a 32 GB Mac)")
    parser.add_argument("--port", type=int, help="port to use (default: a free one)")
    parser.add_argument("--timeout", type=int, default=900, help="seconds to wait for warm-up")
    args = parser.parse_args()

    if args.url:
        print(f"Checking {args.url}")
        ok = run_checks(args.url.rstrip("/"))
        print("PASS" if ok else "FAIL")
        return 0 if ok else 1

    if not os.access(STRATA, os.X_OK):
        print(f"strata not found at {STRATA}")
        return 1

    port = args.port or free_port()
    url = f"http://127.0.0.1:{port}"
    proc = None
    if args.real:
        print(f"Starting the real model on {url} (context {args.context}); loading can take minutes")
        real_server(port, args.model_path, args.context)
    else:
        print(f"Starting the mock engine on {url}")
        workdir = tempfile.mkdtemp(prefix="strata-e2e-")
        proc = mock_server(port, workdir)

    try:
        if not wait_ready(url, args.timeout if args.real else 60, "server"):
            if args.real:
                log = os.path.expanduser("~/.local/state/strata/launch")
                newest = sorted(
                    (os.path.join(log, f) for f in os.listdir(log) if f.endswith(".engine.log")),
                    key=os.path.getmtime, reverse=True,
                )[:1]
                if newest:
                    print("  engine log tail:")
                    with open(newest[0]) as f:
                        for line in f.readlines()[-15:]:
                            print("   ", line.rstrip())
            return 1
        ok = run_checks(url)
        print("PASS" if ok else "FAIL")
        return 0 if ok else 1
    finally:
        stop_everything(proc)
        print("Stopped.")


if __name__ == "__main__":
    sys.exit(main())
