#!/usr/bin/env bash
# =============================================================================
#  build_opencv_unix.sh
#  OpenCV + CUDA automated builder for Linux / macOS
#  Supports: CUDA 11.x / 12.x  |  Python 3.9 – 3.12  |  OpenCV 4.x
#  macOS note: CUDA is only available on macOS ≤ 10.15 with Nvidia eGPU.
#              On Apple Silicon this script builds CPU-only OpenCV with contrib.
# =============================================================================
#  Usage:
#    chmod +x build_opencv_unix.sh
#    ./build_opencv_unix.sh                               # interactive
#    ./build_opencv_unix.sh --cuda 11.8 \
#                           --opencv 4.9.0 \
#                           --python 3.10 \
#                           --conda-env avatarify-ng      # non-interactive
# =============================================================================

set -euo pipefail

# ─── Colour helpers ───────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; NC='\033[0m'
header()  { echo -e "\n${CYAN}══ $* ══${NC}"; }
step()    { echo -e "  ${YELLOW}► $*${NC}"; }
success() { echo -e "  ${GREEN}✔ $*${NC}"; }
warn()    { echo -e "  ${MAGENTA}⚠ $*${NC}"; }
err()     { echo -e "  ${RED}✘ $*${NC}"; exit 1; }

# ─── Defaults ─────────────────────────────────────────────────────────────────
CUDA_VERSION=""
OPENCV_VERSION=""
PYTHON_VERSION=""
CONDA_ENV=""
BUILD_DIR="$HOME/opencv-cuda-build"
CUDA_ARCH=""
SKIP_CLONE=0
DRY_RUN=0
OS="$(uname -s)"   # Linux or Darwin

# ─── Argument parsing ─────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case $1 in
        --cuda)        CUDA_VERSION="$2";  shift 2 ;;
        --opencv)      OPENCV_VERSION="$2"; shift 2 ;;
        --python)      PYTHON_VERSION="$2"; shift 2 ;;
        --conda-env)   CONDA_ENV="$2";     shift 2 ;;
        --build-dir)   BUILD_DIR="$2";     shift 2 ;;
        --cuda-arch)   CUDA_ARCH="$2";     shift 2 ;;
        --skip-clone)  SKIP_CLONE=1;       shift ;;
        --dry-run)     DRY_RUN=1;          shift ;;
        *) err "Unknown argument: $1" ;;
    esac
done

# ─── GPU SM auto-detect ───────────────────────────────────────────────────────
detect_cuda_arch() {
    if ! command -v nvidia-smi &>/dev/null; then echo ""; return; fi
    local gpu_name
    gpu_name=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1 | tr -d '[:space:]')
    [[ -z "$gpu_name" ]] && echo "" && return
    step "Detected GPU: $gpu_name"

    if   [[ $gpu_name =~ "RTX40"|"RTX 40"|"RTX4060"|"RTX4070"|"RTX4080"|"RTX4090" ]]; then echo "8.9"
    elif [[ $gpu_name =~ "RTX30"|"RTX 30"|"RTX3060"|"RTX3070"|"RTX3080"|"RTX3090"|"A100" ]]; then echo "8.6"
    elif [[ $gpu_name =~ "A100" ]]; then echo "8.0"
    elif [[ $gpu_name =~ "RTX20"|"RTX 20"|"RTX2060"|"RTX2070"|"RTX2080"|"T4"|"GTX16" ]]; then echo "7.5"
    elif [[ $gpu_name =~ "V100"|"Tesla V" ]]; then echo "7.0"
    elif [[ $gpu_name =~ "GTX10"|"GTX 10"|"P100"|"P4"|"P40" ]]; then echo "6.1"
    elif [[ $gpu_name =~ "GTX9"|"GTX 9"|"M40" ]]; then echo "5.2"
    else echo ""
    fi
}

# ─── Prerequisite checks ──────────────────────────────────────────────────────
check_prerequisites() {
    header "Checking prerequisites"

    command -v cmake &>/dev/null || err "cmake not found. Install: sudo apt install cmake (Ubuntu) or brew install cmake (macOS)"
    success "cmake $(cmake --version | head -1 | grep -oP '\d+\.\d+\.\d+')"

    command -v git &>/dev/null || err "git not found. Install: sudo apt install git or brew install git"
    success "git $(git --version)"

    if [[ "$OS" == "Linux" ]]; then
        command -v nvcc &>/dev/null || err "nvcc not found. Install CUDA Toolkit and add to PATH."
        local nvcc_ver
        nvcc_ver=$(nvcc --version | grep -oP "release \K[\d.]+")
        success "nvcc $nvcc_ver"

        # Check for essential build tools
        for pkg in gcc g++ make; do
            command -v $pkg &>/dev/null || err "$pkg not found. Install: sudo apt install build-essential"
        done
        success "build-essential (gcc/g++/make)"

    elif [[ "$OS" == "Darwin" ]]; then
        warn "macOS detected. CUDA is not officially supported on modern macOS."
        warn "Building OpenCV with contrib modules (CPU-only) instead."
        command -v clang &>/dev/null || err "Xcode command line tools missing: xcode-select --install"
        success "Xcode CLT (clang)"
    fi

    if [[ -n "$CONDA_ENV" ]]; then
        command -v conda &>/dev/null || err "conda not found. Install Miniconda or Anaconda."
        success "conda $(conda --version)"
    fi
}

# ─── Interactive prompts ──────────────────────────────────────────────────────
prompt_config() {
    header "Build Configuration"

    if [[ -z "$CUDA_VERSION" && "$OS" == "Linux" ]]; then
        local detected=""
        command -v nvcc &>/dev/null && detected=$(nvcc --version | grep -oP "release \K[\d.]+")
        detected="${detected:-11.8}"
        read -rp "  CUDA version [$detected]: " input
        CUDA_VERSION="${input:-$detected}"
    elif [[ "$OS" == "Darwin" ]]; then
        CUDA_VERSION="none"
    fi

    if [[ -z "$OPENCV_VERSION" ]]; then
        read -rp "  OpenCV version [4.9.0]: " input
        OPENCV_VERSION="${input:-4.9.0}"
    fi

    if [[ -z "$PYTHON_VERSION" ]]; then
        local py_detected
        py_detected=$(python3 --version 2>/dev/null | grep -oP "\d+\.\d+" | head -1 || echo "3.10")
        read -rp "  Python version [$py_detected]: " input
        PYTHON_VERSION="${input:-$py_detected}"
    fi

    if [[ -z "$CONDA_ENV" ]]; then
        read -rp "  Conda env name (blank = system Python): " CONDA_ENV
    fi

    if [[ -z "$CUDA_ARCH" && "$OS" == "Linux" ]]; then
        local auto_arch
        auto_arch=$(detect_cuda_arch)
        if [[ -n "$auto_arch" ]]; then
            success "Auto-detected CUDA arch: $auto_arch"
            CUDA_ARCH="$auto_arch"
        else
            read -rp "  CUDA arch bin (e.g. 8.9 RTX40, 8.6 RTX30, 7.5 RTX20) [8.6]: " input
            CUDA_ARCH="${input:-8.6}"
        fi
    fi
}

# ─── Resolve Python paths ──────────────────────────────────────────────────────
get_python_paths() {
    if [[ -n "$CONDA_ENV" ]]; then
        CONDA_BASE=$(conda info --base 2>/dev/null | tr -d '[:space:]')
        PY_PREFIX="$CONDA_BASE/envs/$CONDA_ENV"
        [[ -d "$PY_PREFIX" ]] || err "Conda env '$CONDA_ENV' not found at $PY_PREFIX"
    else
        PY_PREFIX=$(python3 -c "import sys; print(sys.prefix)")
    fi

    PY_EXEC="$PY_PREFIX/bin/python3"
    [[ -f "$PY_EXEC" ]] || PY_EXEC="$PY_PREFIX/bin/python"
    PY_INCLUDE="$PY_PREFIX/include/python${PYTHON_VERSION}"
    PY_LIB=$(find "$PY_PREFIX/lib" -name "libpython${PYTHON_VERSION}*.so*" 2>/dev/null | head -1 || true)
    [[ -z "$PY_LIB" ]] && PY_LIB=$(find "$PY_PREFIX/lib" -name "libpython${PYTHON_VERSION}*.dylib" 2>/dev/null | head -1 || true)
    PY_NUMPY="$PY_PREFIX/lib/python${PYTHON_VERSION}/site-packages/numpy/core/include"
    PY_SITE="$PY_PREFIX/lib/python${PYTHON_VERSION}/site-packages"
}

# ─── Resolve CUDA root (Linux only) ───────────────────────────────────────────
get_cuda_root() {
    [[ "$OS" == "Darwin" ]] && { CUDA_ROOT=""; return; }
    if [[ -n "${CUDA_PATH:-}" && -d "$CUDA_PATH" ]]; then
        CUDA_ROOT="$CUDA_PATH"
    elif [[ -d "/usr/local/cuda-$CUDA_VERSION" ]]; then
        CUDA_ROOT="/usr/local/cuda-$CUDA_VERSION"
    elif [[ -d "/usr/local/cuda" ]]; then
        warn "Exact CUDA $CUDA_VERSION path not found; using /usr/local/cuda"
        CUDA_ROOT="/usr/local/cuda"
    else
        err "CUDA Toolkit not found. Set CUDA_PATH or install CUDA $CUDA_VERSION."
    fi
    success "CUDA root: $CUDA_ROOT"
}

# ─── Number of parallel jobs ──────────────────────────────────────────────────
get_jobs() {
    if [[ "$OS" == "Darwin" ]]; then
        sysctl -n hw.logicalcpu
    else
        nproc --all 2>/dev/null || echo 4
    fi
}

# ─── Main build ───────────────────────────────────────────────────────────────
run_build() {
    get_python_paths
    [[ "$OS" == "Linux" ]] && get_cuda_root

    SRC_DIR="$BUILD_DIR/opencv"
    CONT_DIR="$BUILD_DIR/opencv_contrib"
    BLD_DIR="$BUILD_DIR/opencv_build"
    JOBS=$(get_jobs)

    header "Build Summary"
    echo "  OS             : $OS"
    echo "  OpenCV version : $OPENCV_VERSION"
    echo "  CUDA version   : $CUDA_VERSION"
    [[ "$OS" == "Linux" ]] && echo "  CUDA arch      : $CUDA_ARCH"
    echo "  Python         : $PYTHON_VERSION  ($PY_EXEC)"
    echo "  Conda env      : ${CONDA_ENV:-(system)}"
    echo "  Build dir      : $BUILD_DIR"
    echo "  Parallel jobs  : $JOBS"

    [[ "$DRY_RUN" -eq 1 ]] && { warn "Dry-run — exiting."; return; }

    # ── Clone ────────────────────────────────────────────────────────────────
    mkdir -p "$BUILD_DIR"
    if [[ "$SKIP_CLONE" -eq 0 ]]; then
        header "Cloning OpenCV $OPENCV_VERSION"
        rm -rf "$SRC_DIR" "$CONT_DIR"
        step "Cloning opencv core..."
        git clone --branch "$OPENCV_VERSION" --depth 1 https://github.com/opencv/opencv.git "$SRC_DIR"
        step "Cloning opencv_contrib..."
        git clone --branch "$OPENCV_VERSION" --depth 1 https://github.com/opencv/opencv_contrib.git "$CONT_DIR"
    else
        warn "SkipClone set — reusing $SRC_DIR"
    fi

    # ── Uninstall existing opencv ─────────────────────────────────────────────
    header "Removing existing OpenCV wheels"
    "$PY_EXEC" -m pip uninstall opencv-python opencv-contrib-python opencv-python-headless -y 2>/dev/null || true
    success "Old wheels removed"

    # ── CMake configure ───────────────────────────────────────────────────────
    header "Configuring CMake"
    mkdir -p "$BLD_DIR"
    cd "$BLD_DIR"

    CMAKE_ARGS=(
        "$SRC_DIR"
        -DCMAKE_BUILD_TYPE=Release
        "-DOPENCV_EXTRA_MODULES_PATH=$CONT_DIR/modules"
        -DBUILD_opencv_python3=ON
        -DBUILD_opencv_python2=OFF
        "-DPYTHON3_EXECUTABLE=$PY_EXEC"
        "-DPYTHON3_INCLUDE_DIR=$PY_INCLUDE"
        "-DPYTHON3_NUMPY_INCLUDE_DIRS=$PY_NUMPY"
        -DBUILD_TESTS=OFF
        -DBUILD_PERF_TESTS=OFF
        -DBUILD_EXAMPLES=OFF
        -DBUILD_JAVA=OFF
        -DBUILD_opencv_apps=OFF
        -DOPENCV_GENERATE_PKGCONFIG=ON
    )

    # Add python library if found
    [[ -n "$PY_LIB" ]] && CMAKE_ARGS+=("-DPYTHON3_LIBRARY=$PY_LIB")

    if [[ "$OS" == "Linux" ]]; then
        CMAKE_ARGS+=(
            -DWITH_CUDA=ON
            -DWITH_CUDNN=ON
            -DOPENCV_DNN_CUDA=ON
            "-DCUDA_ARCH_BIN=$CUDA_ARCH"
            -DCUDA_ARCH_PTX=""
            "-DCUDA_TOOLKIT_ROOT_DIR=$CUDA_ROOT"
        )
    else
        # macOS — no CUDA, but build with contrib so all modules are available
        CMAKE_ARGS+=(
            -DWITH_CUDA=OFF
        )
        warn "macOS: building without CUDA (no Nvidia support on modern macOS)"
    fi

    cmake "${CMAKE_ARGS[@]}"

    # ── Build ─────────────────────────────────────────────────────────────────
    header "Building with $JOBS parallel jobs (15–30 min)"
    cmake --build . --config Release -- -j"$JOBS"

    # ── Install ───────────────────────────────────────────────────────────────
    header "Installing"
    cmake --install . --config Release 2>/dev/null || sudo cmake --install . --config Release

    # ── Copy .so to site-packages if not auto-installed ───────────────────────
    SO_FILE=$(find "$BLD_DIR/lib/python3" -name "cv2*.so" 2>/dev/null | head -1 || true)
    if [[ -n "$SO_FILE" && ! -f "$PY_SITE/$(basename "$SO_FILE")" ]]; then
        cp "$SO_FILE" "$PY_SITE/"
        success "Copied $(basename "$SO_FILE") → $PY_SITE"
    fi

    # ── Verify ────────────────────────────────────────────────────────────────
    header "Verification"
    "$PY_EXEC" - <<'PYEOF'
import cv2, sys
print(f"OpenCV version : {cv2.__version__}")
if hasattr(cv2, 'cuda'):
    print(f"CUDA devices   : {cv2.cuda.getCudaEnabledDeviceCount()}")
    for fn in ['createGaussianFilter', 'resize', 'cvtColor']:
        ok = hasattr(cv2.cuda, fn)
        mark = 'OK' if ok else 'MISSING'
        print(f"  cv2.cuda.{fn}: {mark}")
else:
    print("  CUDA module not present (expected on macOS)")
PYEOF

    header "Done"
    success "OpenCV $OPENCV_VERSION built successfully on $OS."
    echo ""
    echo "  Build artefacts : $BLD_DIR"
    echo "  To rebuild later: ./build_opencv_unix.sh --skip-clone (reuses clone)"
}

# ─── Entry point ──────────────────────────────────────────────────────────────
check_prerequisites
prompt_config
run_build
