# runpod-vllm

Custom vLLM Docker image for [RunPod](https://www.runpod.io/) that fixes the CUDA compatibility driver bug and includes utility scripts for readiness checking and benchmarking.

## The Problem

The official `vllm/vllm-openai` Docker image includes `/etc/ld.so.conf.d/00-cuda-compat.conf`, which points to CUDA compatibility libraries inside the container. On RunPod, where the host GPU driver (e.g. 580.x) is often **newer** than the container's bundled driver (e.g. 575.x), this causes `ldconfig` to resolve `libcuda.so.1` to the **older** container version — resulting in:

```
CUDA Error 803: system has unsupported display driver / cuda driver combination
```

This image fixes the issue at runtime by removing the compat config and refreshing `ldconfig` before starting vLLM.

## Quick Start

### 1. Deploy on RunPod

- **Docker Image:** `josiahbryan/vllm-fixed:latest`
- **Container Start Command** (example for Qwen3-Coder-Next-FP8 on 2x H100 SXM):

```
Qwen/Qwen3-Coder-Next-FP8 --tensor-parallel-size 2 --served-model-name qwen3-coder-next --max-model-len 32768 --enable-auto-tool-choice --tool-call-parser qwen3_coder --host 0.0.0.0 --port 8000 --dtype auto --gpu-memory-utilization 0.75 --kv-cache-dtype fp8 --max-num-seqs 4 --api-key YOUR_API_KEY
```

### 2. Wait for Readiness

SSH into the pod and run the built-in wait script:

```bash
ssh YOUR_POD@ssh.runpod.io -i ~/.ssh/runpod_id

# On the pod:
vllm-wait --api-key YOUR_API_KEY
```

This polls the `/v1/models` endpoint every 15 seconds, then sends a warmup request to compile CUDA graphs. Typical startup: **~20 minutes** (model loading + DeepGEMM kernel compilation).

### 3. Benchmark

```bash
# On the pod:
vllm-bench --api-key YOUR_API_KEY
```

Runs 5 unique code generation prompts and reports tok/sec for each.

## What's in the Image

| File | Description |
|------|-------------|
| `/fix-and-serve.sh` | Entrypoint — fixes CUDA compat, starts vLLM with logging |
| `/usr/local/bin/vllm-wait` | Readiness check + warmup script |
| `/usr/local/bin/vllm-bench` | Throughput benchmark script |
| `/workspace/vllm.log` | vLLM output log (persistent, survives EngineCore crashes) |

## Configuration

### Environment Variables

The utility scripts support env vars as an alternative to CLI flags:

| Variable | Default | Description |
|----------|---------|-------------|
| `VLLM_PORT` | `8000` | vLLM API port |
| `VLLM_API_KEY` | (none) | API key for authentication |
| `VLLM_MODEL` | (auto-detect) | Model name for requests |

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

If the EngineCore crashes, the stack trace is captured in `/workspace/vllm.log`:

```bash
# SSH into the pod
ssh YOUR_POD@ssh.runpod.io -i ~/.ssh/runpod_id

# Check logs
tail -100 /workspace/vllm.log

# Check GPU memory (0 MiB = engine crashed)
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
```

## License

MIT
