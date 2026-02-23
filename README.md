# runpod-vllm

Custom vLLM Docker image for [RunPod](https://www.runpod.io/) that fixes the CUDA compatibility driver bug and includes a maintenance API, readiness scripts, and benchmarking tools.

## The Problem

The official `vllm/vllm-openai` Docker image includes `/etc/ld.so.conf.d/00-cuda-compat.conf`, which points to CUDA compatibility libraries inside the container. On RunPod, where the host GPU driver (e.g. 580.x) is often **newer** than the container's bundled driver (e.g. 575.x), this causes `ldconfig` to resolve `libcuda.so.1` to the **older** container version — resulting in:

```
CUDA Error 803: system has unsupported display driver / cuda driver combination
```

This image fixes the issue at runtime by removing the compat config and refreshing `ldconfig` before starting vLLM.

## Quick Start

### 1. Deploy on RunPod

- **Docker Image:** `josiahbryan/vllm-fixed:latest`
- **Expose Ports:** `8000` (vLLM API) and `8001` (Maintenance API)
- **Container Start Command** (example for Qwen3-Coder-Next-FP8 on 2x H100 SXM):

```
Qwen/Qwen3-Coder-Next-FP8 --tensor-parallel-size 2 --served-model-name qwen3-coder-next --max-model-len 32768 --enable-auto-tool-choice --tool-call-parser qwen3_coder --host 0.0.0.0 --port 8000 --dtype auto --gpu-memory-utilization 0.75 --kv-cache-dtype fp8 --max-num-seqs 4 --api-key YOUR_API_KEY
```

### 2. Check Readiness (Remote)

No SSH needed — use the maintenance API on port 8001:

```bash
# Quick health check (no auth)
curl https://POD_ID-8001.proxy.runpod.net/health

# Detailed status (auth required)
curl https://POD_ID-8001.proxy.runpod.net/status \
  -H "Authorization: Bearer YOUR_API_KEY"

# Kubernetes-style readiness probe (204 = ready, 503 = not ready)
curl -o /dev/null -w "%{http_code}" https://POD_ID-8001.proxy.runpod.net/ready
```

### 3. Benchmark (Remote)

```bash
curl -X POST https://POD_ID-8001.proxy.runpod.net/bench \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"num_requests": 5, "max_tokens": 400}'
```

Returns JSON with per-request tok/sec and summary stats.

### 4. View Logs (Remote)

```bash
# Last 50 lines
curl https://POD_ID-8001.proxy.runpod.net/logs \
  -H "Authorization: Bearer YOUR_API_KEY"

# Search for errors
curl "https://POD_ID-8001.proxy.runpod.net/logs?lines=200&search=ERROR" \
  -H "Authorization: Bearer YOUR_API_KEY"
```

### 5. SSH Access (Alternative)

You can also use the built-in CLI tools via SSH:

```bash
ssh YOUR_POD@ssh.runpod.io -i ~/.ssh/runpod_id

# On the pod:
vllm-wait --api-key YOUR_API_KEY    # poll until ready + warmup
vllm-bench --api-key YOUR_API_KEY   # run benchmark
```

## Maintenance API

A lightweight Flask server runs on port **8001** alongside vLLM (port 8000). It uses the same `--api-key` passed to vLLM for authentication.

### Endpoints

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/health` | No | Liveness probe — always 200 if API is running |
| `GET` | `/ready` | No | Readiness probe — 204 if vLLM serving, 503 if not |
| `GET` | `/status` | Yes | Model info, GPU memory, uptime |
| `POST` | `/bench` | Yes | Run throughput benchmark, returns JSON |
| `GET` | `/logs` | Yes | Tail vLLM log (`?lines=50&search=ERROR`) |

### Example `/status` Response

```json
{
  "model": {
    "id": "qwen3-coder-next",
    "root": "Qwen/Qwen3-Coder-Next-FP8",
    "max_model_len": 32768,
    "ready": true
  },
  "gpus": [
    {"index": 0, "name": "NVIDIA H100 80GB HBM3", "memory_used_mib": 62979, "memory_total_mib": 81559, "memory_used_pct": 77.2, "temperature_c": 31, "utilization_pct": 0},
    {"index": 1, "name": "NVIDIA H100 80GB HBM3", "memory_used_mib": 62979, "memory_total_mib": 81559, "memory_used_pct": 77.2, "temperature_c": 28, "utilization_pct": 0}
  ],
  "uptime_s": 1234,
  "vllm_port": 8000,
  "log_file": "/workspace/vllm.log"
}
```

### Example `/bench` Response

```json
{
  "model": "qwen3-coder-next",
  "summary": {
    "completed": 5,
    "total": 5,
    "total_tokens": 2000,
    "total_time_s": 25.5,
    "avg_tok_per_sec": 78.1,
    "min_tok_per_sec": 78.0,
    "max_tok_per_sec": 78.3
  },
  "results": [
    {"request": 1, "tokens": 400, "elapsed_s": 5.12, "tok_per_sec": 78.1, "preview": "Here's a TypeScript implementation..."},
    ...
  ]
}
```

## What's in the Image

| File | Port | Description |
|------|------|-------------|
| `/fix-and-serve.sh` | — | Entrypoint: CUDA fix, starts vLLM + maintenance API |
| vLLM | 8000 | OpenAI-compatible LLM API |
| `/usr/local/bin/maintenance-api` | 8001 | Flask maintenance/monitoring API |
| `/usr/local/bin/vllm-wait` | — | CLI readiness check + warmup script |
| `/usr/local/bin/vllm-bench` | — | CLI throughput benchmark script |
| `/workspace/vllm.log` | — | vLLM output log (persistent) |
| `/workspace/maintenance-api.log` | — | Maintenance API log |

## Configuration

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `VLLM_PORT` | `8000` | vLLM API port |
| `VLLM_API_KEY` | (auto from `--api-key`) | API key for authentication |
| `VLLM_MODEL` | (auto-detect) | Model name for requests |
| `MAINTENANCE_PORT` | `8001` | Maintenance API port |
| `VLLM_LOG_FILE` | `/workspace/vllm.log` | Log file path |

### GPU Memory Utilization

We recommend `--gpu-memory-utilization 0.75` instead of the commonly used `0.95`. With 0.95, the model leaves almost no headroom for KV cache growth and CUDA overhead, leading to EngineCore crashes under load. With 0.75:

- Model weights: ~19 GB per GPU (with TP2)
- KV cache: ~20 GB per GPU (~888K tokens)
- Headroom: ~18 GB per GPU for CUDA graphs, activations, NCCL buffers
- Throughput: **unchanged at ~78 tok/sec** (memory bandwidth bound, not capacity bound)

## Building

```bash
# Build and push to Docker Hub
./build-and-push.sh

# Build only (no push)
./build-and-push.sh --build-only

# Custom repo/tag
./build-and-push.sh --repo myuser/my-vllm --tag v1.0
```

Requires Docker with `--platform linux/amd64` support (Docker Desktop on macOS works).

## Performance Reference

Tested with **Qwen/Qwen3-Coder-Next-FP8** on **2x NVIDIA H100 SXM 80GB**:

| Metric | Value |
|--------|-------|
| Throughput | ~78 tok/sec (stable) |
| Model memory | ~38 GB per GPU (TP2) |
| KV cache | ~20 GB per GPU |
| Max context | 32,768 tokens |
| Startup time | ~20 minutes |
| First request | ~20-45s (final CUDA graph compilation) |

## Crash Diagnosis

If the EngineCore crashes, the stack trace is captured in `/workspace/vllm.log`. You can access it remotely:

```bash
# Via maintenance API
curl "https://POD_ID-8001.proxy.runpod.net/logs?lines=200&search=ERROR" \
  -H "Authorization: Bearer YOUR_API_KEY"

# Or via SSH
ssh YOUR_POD@ssh.runpod.io -i ~/.ssh/runpod_id
tail -100 /workspace/vllm.log
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
```

## License

MIT
