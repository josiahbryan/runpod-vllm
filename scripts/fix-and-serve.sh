#!/bin/bash
# Entrypoint for vLLM on RunPod
#
# Fixes the CUDA compat driver downgrade bug (vLLM PR #30784 added cuda-compat.conf
# to ldconfig, which can downgrade a newer host driver to an older container driver,
# causing CUDA Error 803: "unsupported display driver / cuda driver combination").
#
# Also logs all vLLM output to /workspace/vllm.log for crash diagnosis,
# and starts the maintenance API on port 8001.

set -euo pipefail

LOG_FILE="/workspace/vllm.log"

log() {
    echo "[fix-and-serve] $*" | tee -a "$LOG_FILE"
}

# Fix CUDA compat issue
rm -f /etc/ld.so.conf.d/00-cuda-compat.conf /etc/ld.so.conf.d/cuda-compat.conf
ldconfig

log "CUDA compat fix applied, ldconfig refreshed"
log "Starting: vllm serve $*"
log "Log file: $LOG_FILE"
log "Utility scripts: vllm-wait, vllm-bench (run via SSH)"

# Extract --api-key from vLLM args to share with maintenance API
VLLM_API_KEY=""
ARGS=("$@")
for i in "${!ARGS[@]}"; do
    if [[ "${ARGS[$i]}" == "--api-key" ]] && [[ $((i + 1)) -lt ${#ARGS[@]} ]]; then
        VLLM_API_KEY="${ARGS[$((i + 1))]}"
        break
    fi
done
export VLLM_API_KEY

# Start maintenance API on port 8001
log "Starting maintenance API on port 8001"
VLLM_LOG_FILE="$LOG_FILE" python3 /usr/local/bin/maintenance-api >> /workspace/maintenance-api.log 2>&1 &
MAINT_PID=$!

# Run vllm, log everything to file, tail to stdout for RunPod dashboard
vllm serve "$@" >> "$LOG_FILE" 2>&1 &
VLLM_PID=$!

# Tail log to stdout so RunPod dashboard shows it
tail -f "$LOG_FILE" &
TAIL_PID=$!

# Forward signals for graceful shutdown
cleanup() {
    kill $VLLM_PID 2>/dev/null
    kill $MAINT_PID 2>/dev/null
    kill $TAIL_PID 2>/dev/null
    exit
}
trap cleanup SIGTERM SIGINT

# Wait for vllm to exit
wait $VLLM_PID
EXIT_CODE=$?
kill $MAINT_PID 2>/dev/null
kill $TAIL_PID 2>/dev/null
log "vLLM exited with code $EXIT_CODE"
exit $EXIT_CODE
