# OpenCV CUDA Builder

Automated build scripts for compiling OpenCV from source with full CUDA GPU support on Windows and Linux. The standard `opencv-python` wheel on PyPI is compiled **without CUDA** — it exposes `cv2.cuda.GpuMat` as a stub but omits every GPU processing function. These scripts fix that.

> **Why source?** Functions like `cv2.cuda.createGaussianFilter`, `cv2.cuda.resize`, and `cv2.cuda.cvtColor` only exist in a binary compiled with CUDA **and** the `opencv_contrib` modules. There is no pre-built PyPI wheel that includes them.

---

## Files

| File | Platform | Description |
|------|----------|-------------|
| `build_opencv_windows.ps1` | Windows | PowerShell build script |
| `build_opencv_unix.sh` | Linux / macOS | Bash build script |
| `README.md` | — | This file |

---

## Quick Start

### Windows (PowerShell)

```powershell
# Interactive — prompts for all options
.\build_opencv_windows.ps1

# Non-interactive (RTX 4060, CUDA 11.8, Python 3.10)
.\build_opencv_windows.ps1 `
    -CudaVersion   11.8 `
    -OpenCVVersion 4.9.0 `
    -PythonVersion 3.10 `
    -CondaEnv      avatarify-ng
```

### Linux / macOS (Bash)

```bash
chmod +x build_opencv_unix.sh

# Interactive
./build_opencv_unix.sh

# Non-interactive
./build_opencv_unix.sh \
    --cuda       11.8 \
    --opencv     4.9.0 \
    --python     3.10 \
    --conda-env  avatarify-ng
```

---

## Prerequisites

### All platforms

- **Git** — cloning OpenCV source
- **CMake ≥ 3.28** — build system
- **CUDA Toolkit** — must match the version you pass to the script
- **Python 3.9–3.12** — with NumPy installed in the target environment
- **Conda** *(optional)* — if using a conda environment

### Windows

Install Visual Studio 2022 Build Tools with the **Desktop development with C++** workload:

```powershell
winget install Kitware.CMake
winget install Git.Git
winget install Microsoft.VisualStudio.2022.BuildTools
```

Verify is CMake, Git, MS VS2022 BuildTools are installed

```powershell
cmake --version
```


### Linux (Ubuntu / Debian)

```bash
sudo apt update
sudo apt install -y build-essential cmake git python3-dev

# Add CUDA to PATH after installing toolkit — append to ~/.bashrc
export PATH=/usr/local/cuda-11.8/bin:$PATH
export LD_LIBRARY_PATH=/usr/local/cuda-11.8/lib64:$LD_LIBRARY_PATH
```

Download the CUDA Toolkit from the [CUDA archive](https://developer.nvidia.com/cuda-toolkit-archive).

### macOS

CUDA is not supported on modern macOS. The script detects Darwin and builds OpenCV with contrib modules **CPU-only** — all `cv2.cuda` symbols are present but GPU ops are unavailable.

```bash
xcode-select --install
brew install cmake git
```

---

## GPU Architecture Reference

Pass the correct `--cuda-arch` value for your GPU. Both scripts **auto-detect** this from `nvidia-smi` — this table is for manual overrides or verification.

| GPU Generation | Examples | CUDA Arch (SM) | Min CUDA Version |
|----------------|----------|:--------------:|:----------------:|
| Ada Lovelace (RTX 40xx) | RTX 4060, 4070, 4080, 4090 | `8.9` | 11.8 |
| Ampere — desktop (RTX 30xx) | RTX 3060, 3070, 3080, 3090 | `8.6` | 11.1 |
| Ampere — datacenter | A100, A40 | `8.0` | 11.1 |
| Turing (RTX 20xx / GTX 16xx) | RTX 2080, 2070, GTX 1660 | `7.5` | 10.0 |
| Volta | V100, Tesla V100 | `7.0` | 9.0 |
| Pascal | GTX 1080, 1070, P100 | `6.1` | 8.0 |
| Maxwell | GTX 980, 970, 960 | `5.2` | 7.0 |

> **CUDA Toolkit vs Driver** — `nvidia-smi` reports the *maximum* CUDA version your driver supports. `nvcc --version` shows the *installed toolkit*. You compile against the toolkit version. Example: driver supports 13.2, toolkit installed is 11.8 → pass `--cuda 11.8`.

---

## Script Parameters

### Windows — `build_opencv_windows.ps1`

| Parameter | Default | Description |
|-----------|---------|-------------|
| `-CudaVersion` | auto (`nvcc`) | CUDA toolkit version, e.g. `11.8` |
| `-OpenCVVersion` | `4.9.0` | OpenCV tag to clone and build |
| `-PythonVersion` | auto (`python`) | Python major.minor, e.g. `3.10` |
| `-CondaEnv` | *(prompt)* | Conda environment name; blank = system Python |
| `-BuildDir` | `%USERPROFILE%\opencv-cuda-build` | Root dir for clones and build artefacts |
| `-CudaArch` | auto (`nvidia-smi`) | CMake `CUDA_ARCH_BIN`, e.g. `8.9` |
| `-SkipClone` | off | Reuse existing source clone (faster rebuild) |
| `-DryRun` | off | Print resolved config without building |

### Linux / macOS — `build_opencv_unix.sh`

| Flag | Default | Description |
|------|---------|-------------|
| `--cuda VERSION` | auto (`nvcc`) | CUDA toolkit version, e.g. `11.8` |
| `--opencv VERSION` | `4.9.0` | OpenCV tag to clone |
| `--python VERSION` | auto (`python3`) | Python major.minor, e.g. `3.10` |
| `--conda-env NAME` | *(prompt)* | Conda env name; blank = system Python |
| `--build-dir PATH` | `~/opencv-cuda-build` | Build root directory |
| `--cuda-arch ARCH` | auto (`nvidia-smi`) | CMake `CUDA_ARCH_BIN` |
| `--skip-clone` | off | Reuse existing clone (faster rebuild) |
| `--dry-run` | off | Print config, skip build |

---

## Verifying the Build

Run this snippet in your target Python environment after the build completes:

```python
import cv2

print('OpenCV version :', cv2.__version__)
print('CUDA devices   :', cv2.cuda.getCudaEnabledDeviceCount())

for fn in ['createGaussianFilter', 'resize', 'cvtColor']:
    ok = hasattr(cv2.cuda, fn)
    print(f'  cv2.cuda.{fn}: {"OK" if ok else "MISSING"}')

# Functional smoke test
import numpy as np
cpu = np.zeros((480, 640, 3), dtype=np.uint8)
gpu = cv2.cuda.GpuMat()
gpu.upload(cpu)
out = cv2.cuda.resize(gpu, (320, 240))
print('GPU resize OK  :', out.size())
```

Expected output on a successful CUDA build:

```
OpenCV version : 4.9.0
CUDA devices   : 1
  cv2.cuda.createGaussianFilter: OK
  cv2.cuda.resize: OK
  cv2.cuda.cvtColor: OK
GPU resize OK  : (320, 240)
```

---

## Troubleshooting

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| `CUDA devices: 0` | Wrong arch or toolkit mismatch | Check `nvcc --version` matches `-CudaVersion`; verify `CUDA_ARCH_BIN` matches GPU |
| `cv2.cuda` functions `MISSING` | `opencv_contrib` not found | Check `OPENCV_EXTRA_MODULES_PATH` points to `opencv_contrib/modules` |
| CMake configure fails | VS Build Tools missing | Install VS 2022 Build Tools with C++ workload |
| DLL load error (Windows) | CUDA DLLs not on `PATH` | Add `C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v11.8\bin` to system PATH |
| `libpython` not found (Linux) | Python dev headers missing | `conda install python=3.10` or `apt install python3.10-dev` |
| Build killed / OOM | RAM exhausted | Reduce parallel jobs: change `-j$(nproc)` to `-j4` in the script |
| `ImportError: cv2` | `.pyd`/`.so` not in site-packages | Copy manually from `opencv_build/lib/python3/Release/` to your env's `site-packages` |

---

## Portability

A compiled OpenCV binary is portable across machines sharing the same **OS + CUDA Toolkit version + Python version**. The GPU model does not need to match.

| Scenario | Portable? | Notes |
|----------|:---------:|-------|
| Same OS + CUDA + Python, different GPU model | ✅ Yes | Copy `.pyd` (Windows) or `.so` (Linux) to site-packages |
| Windows build → Linux | ❌ No | OS-specific binaries; rebuild on Linux |
| CUDA 11.8 build on machine with CUDA 12 driver | ✅ Yes | Driver 520+ supports CUDA 11.8 runtime |
| Python 3.10 build → Python 3.11 env | ❌ No | Python ABI differs; rebuild for new Python version |
| Different conda env, same Python version | ✅ Yes | Copy `cv2*.pyd/.so` into new env's `site-packages` |
| CUDA 11.8 binary, machine has only CUDA 12 toolkit | ⚠️ Usually | Runtime is backward-compatible if driver is new enough |

> **Bottom line:** build once per OS + CUDA version + Python version combination. The resulting binary can be copied freely to any machine that matches all three.

---

## Resources

- [OpenCV 4.9.0 documentation](https://docs.opencv.org/4.9.0/)
- [CUDA Toolkit archive](https://developer.nvidia.com/cuda-toolkit-archive)
- [GPU compute capabilities](https://developer.nvidia.com/cuda-gpus)
- [opencv_contrib on GitHub](https://github.com/opencv/opencv_contrib)
