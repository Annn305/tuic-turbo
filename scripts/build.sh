#!/usr/bin/env bash
# Universal Linux/WSL2 build & verification script for TUIC v2.1.0-turbo.
set -euo pipefail

TUIC_REV="d1f0ca833dd77f2036063d6761870773a79f3b4c"
WIND_REV="5ca876ae0e96ba2efc3cc2fe7b0d7d7daafb0966"
QUICHE_REV="4a75e1e0781812cec88aa4d0dd300d2b13546448"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PATCHES_DIR="$REPO_ROOT/patches"

map_arch() {
  case "$1" in
    x86_64|amd64) echo "x86_64" ;;
    aarch64|arm64) echo "aarch64" ;;
    *) return 1 ;;
  esac
}

HOST_RAW_ARCH="$(uname -m)"
if ! HOST_ARCH="$(map_arch "$HOST_RAW_ARCH")"; then
  echo "ERROR: Unsupported host architecture: $HOST_RAW_ARCH" >&2
  exit 1
fi

ARCH=""
CPU="generic"
TARGET_TRIPLE="${TARGET_TRIPLE:-}"
UPSTREAM_DIR="${TUIC_LOCAL_UPSTREAM_DIR:-}"
UPSTREAM_DIR_EXPLICIT=0
BUILD_ROOT="${TUIC_BUILD_DIR:-$HOME/.cache/tuic-turbo-build}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist}"
MAX_GLIBC="${MAX_GLIBC:-2.36}"
OUTPUT_NAME="${OUTPUT_NAME:-}"
SKIP_TESTS=0
CLEAN_TARGET=0
USE_ZIGBUILD=0

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --arch <x86_64|aarch64>
      Target CPU architecture (default: host arch, detected $HOST_ARCH).
  --cpu <generic|x86-64-v2|x86-64-v3|ivybridge|native|neoverse-n1>
      Target microarchitecture tuning (default: generic).
  --target <rust_triple>
      Cargo target triple (auto-derived from --arch when omitted).
  --upstream-dir <dir>
      Optional read-only local mirror containing quiche/, wind/, tuic/
      (also configurable via TUIC_LOCAL_UPSTREAM_DIR; defaults to cloning pinned GitHub commits).
  --build-dir <dir>
      Workspace root for source checkouts & Cargo target cache
      (default: \${TUIC_BUILD_DIR:-\$HOME/.cache/tuic-turbo-build}).
  --dist-dir <dir>
      Output directory for verified binary and checksums (default: $REPO_ROOT/dist).
  --output-name <name>
      Override output binary filename (default: deterministic name by arch/cpu).
  --max-glibc <ver>
      Maximum allowed GLIBC version passed to verify_binary.sh (default: 2.36).
  --zigbuild
      Build release binary with \`cargo zigbuild --target <triple>.2.35\`
      for portable Debian 12+ compatibility on newer distros (e.g. Ubuntu 24.04/26.04).
  --skip-tests
      Skip cargo test regression gates (cross-arch builds always skip host tests).
  --clean-target
      Remove cached Cargo target directory before building.
  -h, --help
      Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      ARCH="${2:?missing value for --arch}"
      shift 2
      ;;
    --cpu)
      CPU="${2:?missing value for --cpu}"
      shift 2
      ;;
    --target)
      TARGET_TRIPLE="${2:?missing value for --target}"
      shift 2
      ;;
    --upstream-dir)
      UPSTREAM_DIR="${2:?missing value for --upstream-dir}"
      UPSTREAM_DIR_EXPLICIT=1
      shift 2
      ;;
    --build-dir)
      BUILD_ROOT="${2:?missing value for --build-dir}"
      shift 2
      ;;
    --dist-dir)
      DIST_DIR="${2:?missing value for --dist-dir}"
      shift 2
      ;;
    --output-name)
      OUTPUT_NAME="${2:?missing value for --output-name}"
      shift 2
      ;;
    --max-glibc)
      MAX_GLIBC="${2:?missing value for --max-glibc}"
      shift 2
      ;;
    --zigbuild)
      USE_ZIGBUILD=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    --clean-target)
      CLEAN_TARGET=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Derive and validate --arch and --target consistently.
if [[ -n "$ARCH" ]]; then
  if ! ARCH="$(map_arch "$ARCH")"; then
    echo "ERROR: Unsupported --arch '$ARCH' (expected x86_64 or aarch64)." >&2
    exit 2
  fi
fi

if [[ -n "$TARGET_TRIPLE" ]]; then
  TRIPLE_ARCH="${TARGET_TRIPLE%%-*}"
  if ! MAPPED_TRIPLE_ARCH="$(map_arch "$TRIPLE_ARCH")"; then
    echo "ERROR: Unsupported architecture prefix in --target '$TARGET_TRIPLE'." >&2
    exit 2
  fi
  if [[ -n "$ARCH" && "$ARCH" != "$MAPPED_TRIPLE_ARCH" ]]; then
    echo "ERROR: --arch '$ARCH' conflicts with --target '$TARGET_TRIPLE'." >&2
    exit 2
  fi
  ARCH="$MAPPED_TRIPLE_ARCH"
else
  ARCH="${ARCH:-$HOST_ARCH}"
  TARGET_TRIPLE="${ARCH}-unknown-linux-gnu"
fi

# Validate --cpu against target architecture.
case "$CPU" in
  generic)
    ;;
  native)
    if [[ "$ARCH" != "$HOST_ARCH" ]]; then
      echo "ERROR: --cpu native cannot be used when cross-compiling ($HOST_ARCH -> $ARCH)." >&2
      exit 2
    fi
    ;;
  x86-64-v2|x86-64-v3|ivybridge)
    if [[ "$ARCH" != "x86_64" ]]; then
      echo "ERROR: --cpu $CPU is only valid with --arch x86_64." >&2
      exit 2
    fi
    ;;
  neoverse-n1)
    if [[ "$ARCH" != "aarch64" ]]; then
      echo "ERROR: --cpu $CPU is only valid with --arch aarch64." >&2
      exit 2
    fi
    ;;
  *)
    echo "ERROR: Unsupported --cpu '$CPU' (expected generic|x86-64-v2|x86-64-v3|ivybridge|native|neoverse-n1)." >&2
    exit 2
    ;;
esac

if [[ -z "$OUTPUT_NAME" ]]; then
  case "$CPU" in
    generic)
      OUTPUT_NAME="tuic-server-linux-${ARCH}"
      ;;
    x86-64-v2)
      OUTPUT_NAME="tuic-server-linux-${ARCH}-v2"
      ;;
    x86-64-v3)
      OUTPUT_NAME="tuic-server-linux-${ARCH}-v3"
      ;;
    *)
      OUTPUT_NAME="tuic-server-linux-${ARCH}-${CPU}"
      ;;
  esac
fi

IS_CROSS=0
if [[ "$ARCH" != "$HOST_ARCH" ]]; then
  IS_CROSS=1
fi

echo "=== 1. Checking build environment ==="
echo "Host arch      : $HOST_ARCH"
echo "Target arch    : $ARCH ($TARGET_TRIPLE)"
echo "CPU tuning     : $CPU"
echo "Zigbuild       : $([[ "$USE_ZIGBUILD" -eq 1 ]] && echo "enabled (glibc 2.35)" || echo "disabled")"
echo "Max GLIBC gate : $MAX_GLIBC"
echo "Output name    : $OUTPUT_NAME"

for cmd in git python3 cargo rustc cmake perl pkg-config strings sha256sum; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Missing required tool '$cmd'." >&2
    echo "Install native build deps on Ubuntu/Debian with:" >&2
    echo "  sudo apt-get update && sudo apt-get install -y --no-install-recommends clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils" >&2
    exit 1
  fi
done

if [[ "$IS_CROSS" -eq 0 && ( "$USE_ZIGBUILD" -eq 0 || "$SKIP_TESTS" -eq 0 ) ]]; then
  for cmd in clang clang++ llvm-ar; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "ERROR: Missing required C/LLVM tool '$cmd' for native build/tests." >&2
      exit 1
    fi
  done
fi

if [[ "$USE_ZIGBUILD" -eq 1 ]]; then
  if ! cargo zigbuild --version >/dev/null 2>&1; then
    echo "ERROR: --zigbuild requested, but \`cargo zigbuild\` is not installed." >&2
    echo "Install with: pip install ziglang && cargo install --locked cargo-zigbuild" >&2
    exit 1
  fi
  if ! command -v zig >/dev/null 2>&1; then
    echo "ERROR: --zigbuild requested, but \`zig\` executable was not found in PATH." >&2
    echo "Install with: pip install ziglang" >&2
    exit 1
  fi
elif [[ "$IS_CROSS" -eq 1 ]]; then
  if [[ "$ARCH" == "aarch64" ]]; then
    export CC_aarch64_unknown_linux_gnu="${CC_aarch64_unknown_linux_gnu:-aarch64-linux-gnu-gcc}"
    export CXX_aarch64_unknown_linux_gnu="${CXX_aarch64_unknown_linux_gnu:-aarch64-linux-gnu-g++}"
    export AR_aarch64_unknown_linux_gnu="${AR_aarch64_unknown_linux_gnu:-aarch64-linux-gnu-ar}"
    export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER="${CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER:-$CC_aarch64_unknown_linux_gnu}"
    for cross_cmd in "$CC_aarch64_unknown_linux_gnu" "$CXX_aarch64_unknown_linux_gnu" "$AR_aarch64_unknown_linux_gnu"; do
      if ! command -v "$cross_cmd" >/dev/null 2>&1; then
        echo "ERROR: Cross-compiling to aarch64 requires '$cross_cmd' (or use --zigbuild)." >&2
        echo "Install on Ubuntu/Debian with: sudo apt-get install -y gcc-aarch64-linux-gnu g++-aarch64-linux-gnu binutils-aarch64-linux-gnu" >&2
        exit 1
      fi
    done
  elif [[ "$ARCH" == "x86_64" ]]; then
    export CC_x86_64_unknown_linux_gnu="${CC_x86_64_unknown_linux_gnu:-x86_64-linux-gnu-gcc}"
    export CXX_x86_64_unknown_linux_gnu="${CXX_x86_64_unknown_linux_gnu:-x86_64-linux-gnu-g++}"
    export AR_x86_64_unknown_linux_gnu="${AR_x86_64_unknown_linux_gnu:-x86_64-linux-gnu-ar}"
    export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="${CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER:-$CC_x86_64_unknown_linux_gnu}"
    for cross_cmd in "$CC_x86_64_unknown_linux_gnu" "$CXX_x86_64_unknown_linux_gnu" "$AR_x86_64_unknown_linux_gnu"; do
      if ! command -v "$cross_cmd" >/dev/null 2>&1; then
        echo "ERROR: Cross-compiling to x86_64 requires '$cross_cmd' (or use --zigbuild)." >&2
        echo "Install on Ubuntu/Debian with: sudo apt-get install -y gcc-x86-64-linux-gnu g++-x86-64-linux-gnu binutils-x86-64-linux-gnu" >&2
        exit 1
      fi
    done
  fi
fi

RUST_SYSROOT="$(rustc --print sysroot)"
if [[ ! -d "$RUST_SYSROOT/lib/rustlib/$TARGET_TRIPLE" ]]; then
  echo "ERROR: Rust target '$TARGET_TRIPLE' is not installed in sysroot ($RUST_SYSROOT)." >&2
  echo "Install it with: rustup target add $TARGET_TRIPLE" >&2
  exit 1
fi

if [[ "$BUILD_ROOT" == /mnt/* ]]; then
  echo "WARN: BUILD_ROOT ($BUILD_ROOT) is under /mnt/* (9P NTFS); native ext4 (e.g. \$HOME/.cache/tuic-turbo-build) is strongly recommended." >&2
fi

if [[ "$IS_CROSS" -eq 0 && "$USE_ZIGBUILD" -eq 0 ]]; then
  HOST_GLIBC_VER="$(LC_ALL=C ldd --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+$' || true)"
  if [[ -n "$HOST_GLIBC_VER" ]] && ! awk -v cur="$HOST_GLIBC_VER" -v max="$MAX_GLIBC" '
    BEGIN {
      split(cur, c, "."); split(max, m, ".");
      cmaj = c[1] + 0; cmin = (length(c) >= 2 ? c[2] + 0 : 0);
      mmaj = m[1] + 0; mmin = (length(m) >= 2 ? m[2] + 0 : 0);
      exit (cmaj > mmaj || (cmaj == mmaj && cmin > mmin)) ? 1 : 0;
    }
  '; then
    echo "WARN: Host GLIBC ($HOST_GLIBC_VER) exceeds --max-glibc ($MAX_GLIBC) and --zigbuild is off; verify_binary.sh will reject this binary unless --zigbuild or --max-glibc $HOST_GLIBC_VER is used." >&2
  fi
fi

rustc --version
cargo --version

mkdir -p "$BUILD_ROOT"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd -P)"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$BUILD_ROOT/target}"
if [[ "$CLEAN_TARGET" -eq 1 ]]; then
  echo "Cleaning Cargo target cache: $CARGO_TARGET_DIR"
  rm -rf "$CARGO_TARGET_DIR"
fi

clone_pinned() {
  local dir="$1"
  local url="$2"
  local rev="$3"
  rm -rf "$dir"
  mkdir -p "$dir"
  git init -q "$dir"
  git -C "$dir" remote add origin "$url"
  git -C "$dir" fetch --depth 1 origin "$rev"
  git -C "$dir" checkout -q --detach FETCH_HEAD
}

echo ""
echo "=== 2. Preparing clean v2.1.0 baseline in $BUILD_ROOT ==="
if [[ -n "$UPSTREAM_DIR" ]]; then
  if [[ -d "$UPSTREAM_DIR/tuic" && -d "$UPSTREAM_DIR/wind" && -d "$UPSTREAM_DIR/quiche" ]]; then
    echo "Copying local read-only baseline from $UPSTREAM_DIR ..."
    for repo in quiche wind tuic; do
      rm -rf "$BUILD_ROOT/$repo"
      cp -a "$UPSTREAM_DIR/$repo" "$BUILD_ROOT/$repo"
      if [[ -e "$BUILD_ROOT/$repo/.git" ]]; then
        git -C "$BUILD_ROOT/$repo" config core.autocrlf false
        git -C "$BUILD_ROOT/$repo" checkout -f HEAD
        git -C "$BUILD_ROOT/$repo" clean -fdq
      fi
    done
  elif [[ "$UPSTREAM_DIR_EXPLICIT" -eq 1 ]]; then
    echo "ERROR: --upstream-dir '$UPSTREAM_DIR' must contain quiche/, wind/, and tuic/ subdirectories." >&2
    exit 1
  else
    echo "WARN: TUIC_LOCAL_UPSTREAM_DIR ($UPSTREAM_DIR) incomplete; shallow cloning pinned commits ..." >&2
    clone_pinned "$BUILD_ROOT/quiche" "https://github.com/rust-proxy/quiche.git" "$QUICHE_REV"
    clone_pinned "$BUILD_ROOT/wind" "https://github.com/rust-proxy/wind.git" "$WIND_REV"
    clone_pinned "$BUILD_ROOT/tuic" "https://github.com/Itsusinn/tuic.git" "$TUIC_REV"
  fi
else
  echo "Shallow cloning pinned upstream commits ..."
  clone_pinned "$BUILD_ROOT/quiche" "https://github.com/rust-proxy/quiche.git" "$QUICHE_REV"
  clone_pinned "$BUILD_ROOT/wind" "https://github.com/rust-proxy/wind.git" "$WIND_REV"
  clone_pinned "$BUILD_ROOT/tuic" "https://github.com/Itsusinn/tuic.git" "$TUIC_REV"
fi

echo ""
echo "=== 3. Applying modular patches & injecting Cargo [patch] overrides ==="
python3 "$SCRIPT_DIR/apply_patches.py" "$BUILD_ROOT/tuic" --patches-dir "$PATCHES_DIR"

echo ""
echo "=== 4. Verifying Cargo local [patch] resolution ==="
TREE_DEPTH1="$(mktemp)"
TREE_FULL="$(mktemp)"
trap 'rm -f "$TREE_DEPTH1" "$TREE_FULL"' EXIT

(
  cd "$BUILD_ROOT/tuic"
  cargo tree -p tuic-server --edges normal --depth 1 | tee "$TREE_DEPTH1"
  cargo tree -p tuic-server --edges normal > "$TREE_FULL"
)

if ! grep -Fq "($BUILD_ROOT/wind/crates/wind-tuic)" "$TREE_DEPTH1"; then
  echo "ERROR: wind-tuic did not resolve to local $BUILD_ROOT/wind/crates/wind-tuic!" >&2
  exit 1
fi
if grep -Fq 'https://github.com/rust-proxy/wind' "$TREE_DEPTH1"; then
  echo "ERROR: Found unpatched remote https://github.com/rust-proxy/wind in cargo tree!" >&2
  exit 1
fi
if ! grep -Fq "($BUILD_ROOT/quiche/quiche)" "$TREE_FULL"; then
  echo "ERROR: quiche did not resolve to local $BUILD_ROOT/quiche/quiche!" >&2
  exit 1
fi
if grep -Fq 'https://github.com/rust-proxy/quiche' "$TREE_FULL"; then
  echo "ERROR: Found unpatched remote https://github.com/rust-proxy/quiche in cargo tree!" >&2
  exit 1
fi
echo "[PASS] Cargo local patch resolution verified."

export RUSTC_BOOTSTRAP=1
export AWS_LC_SYS_PREBUILT_NASM=1
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$(nproc 2>/dev/null || echo 4)}"
export CARGO_NET_GIT_FETCH_WITH_CLI=true

BASE_RUSTFLAGS="--cfg reqwest_unstable"
if [[ "$CPU" != "generic" ]]; then
  BASE_RUSTFLAGS="$BASE_RUSTFLAGS -C target-cpu=$CPU"
fi

if [[ "$IS_CROSS" -eq 1 ]]; then
  echo ""
  echo "=== 5. Skipping host unit tests (cross-compiling $HOST_ARCH -> $ARCH) ==="
elif [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo ""
  echo "=== 5. Running regression unit tests ==="
  (
    export CC=clang
    export CXX=clang++
    export AR=llvm-ar
    if command -v ld.lld >/dev/null 2>&1; then
      export RUSTFLAGS="$BASE_RUSTFLAGS -C link-arg=-fuse-ld=lld"
    else
      export RUSTFLAGS="$BASE_RUSTFLAGS"
    fi

    echo "--- 5a. quiche BBR / BBR2 / recovery / flowcontrol ---"
    cargo test --manifest-path "$BUILD_ROOT/quiche/Cargo.toml" -p quiche --features internal --lib -- recovery::congestion
    cargo test --manifest-path "$BUILD_ROOT/quiche/Cargo.toml" -p quiche --features internal --lib -- recovery::gcongestion::bbr2
    cargo test --manifest-path "$BUILD_ROOT/quiche/Cargo.toml" -p quiche --features internal --lib -- flowcontrol

    echo "--- 5b. wind-quic & wind-tuic ---"
    cargo test --manifest-path "$BUILD_ROOT/wind/Cargo.toml" -p wind-quic --lib
    cargo test --manifest-path "$BUILD_ROOT/wind/Cargo.toml" -p wind-tuic --lib

    echo "--- 5c. tuic-server ---"
    cargo test --manifest-path "$BUILD_ROOT/tuic/Cargo.toml" -p tuic-server --lib --features jemallocator
  )
  echo "[PASS] All regression unit tests passed."
else
  echo ""
  echo "=== 5. Skipping regression unit tests (--skip-tests) ==="
fi

echo ""
echo "=== 6. Building release tuic-server ($TARGET_TRIPLE, cpu=$CPU, jemallocator) ==="
BUILD_SUBCMD="build"
BUILD_TARGET="$TARGET_TRIPLE"

if [[ "$USE_ZIGBUILD" -eq 1 ]]; then
  BUILD_SUBCMD="zigbuild"
  BUILD_TARGET="${TARGET_TRIPLE}.2.35"
  export RUSTFLAGS="$BASE_RUSTFLAGS"
  # Let cargo-zigbuild manage zig cc / zig c++ / ar for the target glibc sysroot.
  unset CC CXX AR || true
elif [[ "$IS_CROSS" -eq 0 ]]; then
  export CC=clang
  export CXX=clang++
  export AR=llvm-ar
  if command -v ld.lld >/dev/null 2>&1; then
    export RUSTFLAGS="$BASE_RUSTFLAGS -C link-arg=-fuse-ld=lld"
  else
    export RUSTFLAGS="$BASE_RUSTFLAGS"
  fi
else
  export RUSTFLAGS="$BASE_RUSTFLAGS"
fi

cargo "$BUILD_SUBCMD" \
  --manifest-path "$BUILD_ROOT/tuic/Cargo.toml" \
  --release \
  --package tuic-server \
  --target "$BUILD_TARGET" \
  --features jemallocator

BUILT_BIN="$CARGO_TARGET_DIR/$TARGET_TRIPLE/release/tuic-server"
if [[ ! -f "$BUILT_BIN" ]]; then
  echo "ERROR: Expected built binary not found at $BUILT_BIN" >&2
  exit 1
fi

echo ""
echo "=== 7. Staging artifact & running verify_binary.sh ==="
mkdir -p "$DIST_DIR"
OUT_BIN="$DIST_DIR/$OUTPUT_NAME"
cp "$BUILT_BIN" "$OUT_BIN"
chmod +x "$OUT_BIN"

"$SCRIPT_DIR/verify_binary.sh" \
  --max-glibc "$MAX_GLIBC" \
  --expected-arch "$ARCH" \
  "$OUT_BIN"

echo ""
echo "Build & verification finished successfully: $OUT_BIN"
