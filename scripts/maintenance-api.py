#!/usr/bin/env python3
"""
Lightweight maintenance API for monitoring vLLM on RunPod.
Runs on a separate port (default 8001) alongside vLLM (port 8000).
Protected by the same API key.

Endpoints:
  GET  /health       - Quick liveness check (no auth required)
  GET  /status       - Detailed status: model, GPU memory, uptime, readiness
  POST /bench        - Run throughput benchmark, returns JSON results
  GET  /logs         - Tail vLLM log file (?lines=100, default 50)
  GET  /ready        - Kubernetes-style readiness probe (204 if ready, 503 if not)
"""

import json
import os
import subprocess
import time
from functools import wraps

import requests as http_requests
from flask import Flask, Response, jsonify, request

app = Flask(__name__)

# Config from env
VLLM_PORT = int(os.environ.get("VLLM_PORT", "8000"))
VLLM_API_KEY = os.environ.get("VLLM_API_KEY", "")
MAINTENANCE_PORT = int(os.environ.get("MAINTENANCE_PORT", "8001"))
LOG_FILE = os.environ.get("VLLM_LOG_FILE", "/workspace/vllm.log")
VLLM_BASE_URL = f"http://localhost:{VLLM_PORT}"

START_TIME = time.time()


def require_auth(f):
    """Check Bearer token matches the vLLM API key."""
    @wraps(f)
    def decorated(*args, **kwargs):
        if not VLLM_API_KEY:
            return f(*args, **kwargs)
        auth = request.headers.get("Authorization", "")
        if auth != f"Bearer {VLLM_API_KEY}":
            return jsonify({"error": "Unauthorized"}), 401
        return f(*args, **kwargs)
    return decorated


def vllm_headers():
    h = {"Content-Type": "application/json"}
    if VLLM_API_KEY:
        h["Authorization"] = f"Bearer {VLLM_API_KEY}"
    return h


def get_gpu_info():
    """Query nvidia-smi for GPU memory stats."""
    try:
        result = subprocess.run(
            ["nvidia-smi", "--query-gpu=index,name,memory.used,memory.total,temperature.gpu,utilization.gpu",
             "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=5
        )
        gpus = []
        for line in result.stdout.strip().split("\n"):
            if not line.strip():
                continue
            parts = [p.strip() for p in line.split(",")]
            if len(parts) >= 6:
                gpus.append({
                    "index": int(parts[0]),
                    "name": parts[1],
                    "memory_used_mib": int(parts[2]),
                    "memory_total_mib": int(parts[3]),
                    "memory_used_pct": round(int(parts[2]) / int(parts[3]) * 100, 1),
                    "temperature_c": int(parts[4]),
                    "utilization_pct": int(parts[5]),
                })
        return gpus
    except Exception as e:
        return [{"error": str(e)}]


def get_vllm_model():
    """Check if vLLM is responding and return model info."""
    try:
        r = http_requests.get(
            f"{VLLM_BASE_URL}/v1/models",
            headers=vllm_headers(),
            timeout=5
        )
        if r.status_code == 200:
            data = r.json()
            if data.get("data"):
                model = data["data"][0]
                return {
                    "id": model["id"],
                    "root": model.get("root", ""),
                    "max_model_len": model.get("max_model_len"),
                    "ready": True,
                }
        return {"ready": False, "status_code": r.status_code}
    except Exception as e:
        return {"ready": False, "error": str(e)}


# --- Endpoints ---

@app.route("/health")
def health():
    """Liveness probe - always returns 200 if the maintenance API is running."""
    return jsonify({"status": "ok", "uptime_s": round(time.time() - START_TIME)})


@app.route("/ready")
def ready():
    """Readiness probe - returns 204 if vLLM is serving, 503 if not."""
    model = get_vllm_model()
    if model.get("ready"):
        return "", 204
    return jsonify({"status": "not_ready", "detail": model}), 503


@app.route("/status")
@require_auth
def status():
    """Detailed status: model info, GPU memory, uptime."""
    model = get_vllm_model()
    gpus = get_gpu_info()
    return jsonify({
        "model": model,
        "gpus": gpus,
        "uptime_s": round(time.time() - START_TIME),
        "vllm_port": VLLM_PORT,
        "log_file": LOG_FILE,
    })


@app.route("/bench", methods=["POST"])
@require_auth
def bench():
    """Run throughput benchmark. Optional JSON body: {"num_requests": 5, "max_tokens": 400}"""
    body = request.get_json(silent=True) or {}
    num_requests = min(body.get("num_requests", 5), 20)
    max_tokens = min(body.get("max_tokens", 400), 2048)

    model_info = get_vllm_model()
    if not model_info.get("ready"):
        return jsonify({"error": "vLLM not ready", "detail": model_info}), 503

    model_name = model_info["id"]

    prompts = [
        "Write a TypeScript class implementing a min-heap with push, pop, and peek. Use generics.",
        "Write a Go HTTP middleware for rate-limiting by IP using token bucket. Include struct and handler.",
        "Write a Python async context manager for a PostgreSQL connection pool with asyncpg.",
        "Write a C++ template function merging two sorted vectors into one. Use iterators.",
        "Write a Java concurrent hash map with read-write lock and generic types. Include get, put, remove.",
        "Write a Rust function implementing binary search on a sorted Vec<i32>. Return Option<usize>.",
        "Write a Kotlin coroutine-based retry mechanism with exponential backoff and jitter.",
        "Write a Swift actor that manages a thread-safe LRU cache with a configurable max size.",
        "Write a Ruby module implementing the observer pattern with thread-safe notification dispatch.",
        "Write a Scala ZIO effect that reads a CSV file, validates rows, and writes errors to a separate file.",
    ]

    results = []
    for i in range(num_requests):
        prompt = prompts[i % len(prompts)]
        req_body = {
            "model": model_name,
            "messages": [{"role": "user", "content": prompt}],
            "max_tokens": max_tokens,
            "temperature": 0.1,
        }
        t0 = time.time()
        try:
            r = http_requests.post(
                f"{VLLM_BASE_URL}/v1/chat/completions",
                headers=vllm_headers(),
                json=req_body,
                timeout=300,
            )
            elapsed = time.time() - t0
            d = r.json()
            if "usage" in d:
                comp = d["usage"]["completion_tokens"]
                tps = round(comp / elapsed, 1) if elapsed > 0 else 0
                results.append({
                    "request": i + 1,
                    "tokens": comp,
                    "elapsed_s": round(elapsed, 2),
                    "tok_per_sec": tps,
                    "preview": d["choices"][0]["message"]["content"][:80],
                })
            else:
                results.append({
                    "request": i + 1,
                    "error": d.get("error", {}).get("message", str(d))[:200],
                    "elapsed_s": round(elapsed, 2),
                })
        except Exception as e:
            elapsed = time.time() - t0
            results.append({
                "request": i + 1,
                "error": str(e),
                "elapsed_s": round(elapsed, 2),
            })

    successful = [r for r in results if "tok_per_sec" in r]
    summary = {}
    if successful:
        speeds = [r["tok_per_sec"] for r in successful]
        total_tokens = sum(r["tokens"] for r in successful)
        total_time = sum(r["elapsed_s"] for r in successful)
        summary = {
            "completed": len(successful),
            "total": num_requests,
            "total_tokens": total_tokens,
            "total_time_s": round(total_time, 1),
            "avg_tok_per_sec": round(sum(speeds) / len(speeds), 1),
            "min_tok_per_sec": min(speeds),
            "max_tok_per_sec": max(speeds),
        }

    return jsonify({"model": model_name, "summary": summary, "results": results})


@app.route("/logs")
@require_auth
def logs():
    """Tail the vLLM log file. Query params: ?lines=50&search=ERROR"""
    lines = min(int(request.args.get("lines", 50)), 1000)
    search = request.args.get("search", "")

    try:
        result = subprocess.run(
            ["tail", f"-{lines}", LOG_FILE],
            capture_output=True, text=True, timeout=5
        )
        log_lines = result.stdout

        if search:
            log_lines = "\n".join(
                line for line in log_lines.split("\n") if search.lower() in line.lower()
            )

        return Response(log_lines, mimetype="text/plain")
    except Exception as e:
        return jsonify({"error": str(e)}), 500


if __name__ == "__main__":
    print(f"[maintenance-api] Starting on port {MAINTENANCE_PORT}")
    print(f"[maintenance-api] vLLM at localhost:{VLLM_PORT}")
    print(f"[maintenance-api] Auth: {'enabled' if VLLM_API_KEY else 'disabled'}")
    app.run(host="0.0.0.0", port=MAINTENANCE_PORT, threaded=True)
