#!/bin/bash
# Wait for vLLM to be ready, then send a warmup request.
# Run this on the pod via SSH after starting/restarting the container.
#
# Usage:
#   vllm-wait                          # uses defaults
#   vllm-wait --api-key YOUR_KEY       # custom API key
#   vllm-wait --port 8001              # custom port
#   vllm-wait --model my-model         # custom model name
#
# Can also be run from your local machine against the pod:
#   ssh <pod>@ssh.runpod.io -i ~/.ssh/runpod_id 'vllm-wait'

set -euo pipefail

# Defaults
PORT="${VLLM_PORT:-8000}"
API_KEY="${VLLM_API_KEY:-}"
MODEL="${VLLM_MODEL:-}"
INTERVAL=15

# Parse args
while [[ $# -gt 0 ]]; do
    case $1 in
        --port) PORT="$2"; shift 2 ;;
        --api-key) API_KEY="$2"; shift 2 ;;
        --model) MODEL="$2"; shift 2 ;;
        --interval) INTERVAL="$2"; shift 2 ;;
        *) echo "Unknown arg: $1"; exit 1 ;;
    esac
done

BASE_URL="http://localhost:${PORT}"
AUTH_HEADER=""
if [[ -n "$API_KEY" ]]; then
    AUTH_HEADER="-H \"Authorization: Bearer ${API_KEY}\""
fi

echo "Waiting for vLLM at ${BASE_URL}..."
echo "Checking every ${INTERVAL}s..."
echo ""

SECONDS_WAITED=0
while true; do
    RESPONSE=$(eval curl -s --max-time 5 "${BASE_URL}/v1/models" ${AUTH_HEADER} 2>/dev/null || true)

    if echo "$RESPONSE" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['data'][0]['id'])" 2>/dev/null; then
        DETECTED_MODEL=$(echo "$RESPONSE" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['data'][0]['id'])" 2>/dev/null)
        if [[ -z "$MODEL" ]]; then
            MODEL="$DETECTED_MODEL"
        fi

        MINS=$((SECONDS_WAITED / 60))
        SECS=$((SECONDS_WAITED % 60))
        echo ""
        echo "=== MODEL '${MODEL}' LOADED after ${MINS}m${SECS}s ==="
        echo ""

        # GPU memory check
        if command -v nvidia-smi &>/dev/null; then
            echo "GPU Memory:"
            nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv,noheader
            echo ""
        fi

        echo "Sending warmup request (compiles remaining CUDA graphs)..."
        WARMUP_BODY="{\"model\":\"${MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"Write a hello world in Python\"}],\"max_tokens\":100,\"temperature\":0.1}"

        WARMUP_RESULT=$(python3 -c "
import requests, time, json
API = '${BASE_URL}/v1/chat/completions'
HDR = {'Content-Type': 'application/json'}
if '${API_KEY}':
    HDR['Authorization'] = 'Bearer ${API_KEY}'
body = json.loads('${WARMUP_BODY}')
t0 = time.time()
r = requests.post(API, headers=HDR, json=body, timeout=300)
elapsed = time.time() - t0
d = r.json()
if 'usage' in d:
    comp = d['usage']['completion_tokens']
    tps = comp / elapsed if elapsed > 0 else 0
    print(f'OK: {comp} tokens in {elapsed:.1f}s = {tps:.1f} tok/s (warmup)')
else:
    print(f'FAIL: {json.dumps(d)[:200]}')
" 2>&1)

        echo "$WARMUP_RESULT"

        if echo "$WARMUP_RESULT" | grep -q "^OK:"; then
            echo ""
            echo "=== READY! vLLM is serving and warm. ==="
            echo "Run 'vllm-bench' to benchmark throughput."
            exit 0
        else
            echo "Warmup failed, retrying in ${INTERVAL}s..."
        fi
    else
        MINS=$((SECONDS_WAITED / 60))
        SECS=$((SECONDS_WAITED % 60))
        printf "\r  [%dm%02ds] Not ready yet..." "$MINS" "$SECS"
    fi

    sleep "$INTERVAL"
    SECONDS_WAITED=$((SECONDS_WAITED + INTERVAL))
done
