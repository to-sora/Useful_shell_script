#!/usr/bin/env bash
# Run with: bash gpu_matmul.sh
# Uses the first CUDA-visible GPU. Stop with Ctrl+C.
set -euo pipefail
for program in python3 nvidia-smi; do
    if ! command -v "$program" >/dev/null 2>&1; then
        echo "Missing required command: $program" >&2
        exit 1
    fi
done

# Keep one Python process alive so CUDA retains the allocation between runs.
exec python3 -u - <<'PY'
import subprocess
import sys
import time

try:
    import torch
except ImportError as exc:
    sys.exit(f"Install CUDA-enabled PyTorch for python3: {exc}")

if not torch.cuda.is_available():
    sys.exit("CUDA unavailable. Check the NVIDIA driver, GPU visibility and PyTorch build.")

INTERVAL = 120
BUFFER_BYTES = 2 * 1024**3
N = 4096

def main():
    print(f"Using cuda:0 ({torch.cuda.get_device_name(0)})")
    # Each float32 takes four bytes. All three matrices share this allocation.
    buffer = torch.zeros(BUFFER_BYTES // 4, dtype=torch.float32, device="cuda:0")
    a, b, result = buffer[:3 * N * N].view(3, N, N).unbind(0)
    a.fill_(1.0)
    b.fill_(0.5)
    torch.cuda.synchronize()
    print("Holding 2 GiB of tensor data. Press Ctrl+C to stop.")

    next_run = time.monotonic()
    while True:
        torch.mm(a, b, out=result)
        torch.cuda.synchronize()
        print(f"{time.strftime('%Y-%m-%d %H:%M:%S')}  {N}x{N} product complete, "
              f"C[0,0] = {result[0, 0].item():g}")
        # These readings include all processes on each GPU.
        try:
            subprocess.run(
                ["nvidia-smi", "--query-gpu=index,name,memory.used,memory.total",
                 "--format=csv"], check=True, timeout=10,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            print(f"GPU status unavailable: {exc}", file=sys.stderr)

        # Schedule from the previous start time, skipping any missed intervals.
        next_run += INTERVAL
        now = time.monotonic()
        if next_run <= now:
            next_run += (1 + (now - next_run) // INTERVAL) * INTERVAL
        time.sleep(next_run - now)

try:
    main()
except KeyboardInterrupt:
    print("\nStopping and releasing GPU memory.")
except RuntimeError as exc:
    sys.exit(f"GPU operation failed. Allow space for 2 GiB plus CUDA overhead.\n{exc}")
PY
