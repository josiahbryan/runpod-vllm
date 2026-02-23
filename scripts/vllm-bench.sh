#!/bin/bash
# Benchmark vLLM throughput with 5 unique code generation prompts.
# Run this on the pod via SSH after vllm-wait completes.
#
# Usage:
#   vllm-bench                          # uses defaults
#   vllm-bench --api-key YOUR_KEY       # custom API key
#   vllm-bench --port 8001              # custom port
#   vllm-bench --model my-model         # custom model name
#   vllm-bench --max-tokens 200         # custom max tokens
#   vllm-bench --num-requests 10        # more requests

set -euo pipefail

# Defaults
PORT="${VLLM_PORT:-8000}"
API_KEY="${VLLM_API_KEY:-}"
MODEL="${VLLM_MODEL:-}"
MAX_TOKENS=400
NUM_REQUESTS=5

# Parse args
while [[ $# -gt 0 ]]; do
    case $1 in
        --port) PORT="$2"; shift 2 ;;
        --api-key) API_KEY="$2"; shift 2 ;;
        --model) MODEL="$2"; shift 2 ;;
        --max-tokens) MAX_TOKENS="$2"; shift 2 ;;
        --num-requests|-n) NUM_REQUESTS="$2"; shift 2 ;;
        *) echo "Unknown arg: $1"; exit 1 ;;
    esac
done

BASE_URL="http://localhost:${PORT}"

# Auto-detect model if not specified
if [[ -z "$MODEL" ]]; then
    AUTH_HEADER=""
    if [[ -n "$API_KEY" ]]; then
        AUTH_HEADER="-H \"Authorization: Bearer ${API_KEY}\""
    fi
    MODEL=$(eval curl -s --max-time 5 "${BASE_URL}/v1/models" ${AUTH_HEADER} 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)['data'][0]['id'])" 2>/dev/null || echo "")
    if [[ -z "$MODEL" ]]; then
        echo "ERROR: Could not detect model. Is vLLM running? Try: vllm-wait"
        exit 1
    fi
fi

echo "=== vLLM Benchmark ==="
echo "Model:      ${MODEL}"
echo "Endpoint:   ${BASE_URL}"
echo "Max tokens: ${MAX_TOKENS}"
echo "Requests:   ${NUM_REQUESTS}"
echo ""

python3 << PYEOF
import requests, time, json

API = "${BASE_URL}/v1/chat/completions"
HDR = {"Content-Type": "application/json"}
API_KEY = "${API_KEY}"
if API_KEY:
    HDR["Authorization"] = f"Bearer {API_KEY}"

MODEL = "${MODEL}"
MAX_TOKENS = int("${MAX_TOKENS}")
NUM_REQUESTS = int("${NUM_REQUESTS}")

PROMPTS = [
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

total_tokens = 0
total_time = 0.0
results = []

for i in range(NUM_REQUESTS):
    prompt = PROMPTS[i % len(PROMPTS)]
    body = {"model": MODEL, "messages": [{"role": "user", "content": prompt}], "max_tokens": MAX_TOKENS, "temperature": 0.1}
    t0 = time.time()
    try:
        r = requests.post(API, headers=HDR, json=body, timeout=300)
        elapsed = time.time() - t0
        d = r.json()
        if "usage" in d:
            comp = d["usage"]["completion_tokens"]
            tps = comp / elapsed if elapsed > 0 else 0
            snippet = d["choices"][0]["message"]["content"][:50].replace("\n", " ")
            print(f"  Req {i+1:2d}: {comp:3d} tok in {elapsed:5.1f}s = {tps:5.1f} tok/s | {snippet}...")
            total_tokens += comp
            total_time += elapsed
            results.append(tps)
        else:
            print(f"  Req {i+1:2d}: ERROR - {json.dumps(d)[:150]}")
    except Exception as e:
        elapsed = time.time() - t0
        print(f"  Req {i+1:2d}: EXCEPTION after {elapsed:.1f}s - {e}")

if results:
    avg_tps = sum(results) / len(results)
    min_tps = min(results)
    max_tps = max(results)
    print(f"\n{'='*50}")
    print(f"  Completed: {len(results)}/{NUM_REQUESTS} requests")
    print(f"  Total:     {total_tokens} tokens in {total_time:.1f}s")
    print(f"  Average:   {avg_tps:.1f} tok/s")
    print(f"  Range:     {min_tps:.1f} - {max_tps:.1f} tok/s")
    print(f"{'='*50}")
else:
    print("\nNo successful requests.")
PYEOF
