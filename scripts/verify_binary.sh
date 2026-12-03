#!/usr/bin/env bash
# Binary verification gate for TUIC v2.1.0-turbo:
#   - Verifies ELF architecture via readelf/file/llvm-objdump (never executes cross binaries)
#   - Verifies dynamic GLIBC_* symbol ceiling <= --max-glibc (default 2.36)
#   - Verifies all required turbo & Careful Resume strings via strings
#   - Generates <bin_name>.sha256 and updates sha256sum.txt
set -euo pipefail

MAX_GLIBC="2.36"
EXPECTED_ARCH=""
BIN_PATH=""

usage() {
  cat <<EOF
Usage: $0 [options] <path-to-tuic-server-binary>

Options:
  --max-glibc <major.minor>        Maximum allowed GLIBC symbol version (default: 2.36)
  --expected-arch <x86_64|aarch64> Assert ELF architecture matches expected arch
  -h, --help                       Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --max-glibc)
      MAX_GLIBC="${2:?missing value for --max-glibc}"
      shift 2
      ;;
    --expected-arch)
      EXPECTED_ARCH="${2:?missing value for --expected-arch}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [[ -n "$BIN_PATH" ]]; then
        echo "ERROR: Unexpected extra positional argument: $1" >&2
        usage >&2
        exit 2
      fi
      BIN_PATH="$1"
      shift
      ;;
  esac
done

if [[ -z "$BIN_PATH" ]]; then
  usage >&2
  exit 2
fi

if [[ ! "$MAX_GLIBC" =~ ^([0-9]+)\.([0-9]+)$ ]]; then
  echo "ERROR: Invalid --max-glibc '$MAX_GLIBC' (expected <major.minor>, e.g. 2.36)." >&2
  exit 2
fi
MAX_GLIBC_MAJOR="${BASH_REMATCH[1]}"
MAX_GLIBC_MINOR="${BASH_REMATCH[2]}"

map_arch() {
  case "$1" in
    x86_64|amd64) echo "x86_64" ;;
    aarch64|arm64) echo "aarch64" ;;
    *) return 1 ;;
  esac
}

if [[ -n "$EXPECTED_ARCH" ]]; then
  if ! EXPECTED_ARCH="$(map_arch "$EXPECTED_ARCH")"; then
    echo "ERROR: Invalid --expected-arch '$EXPECTED_ARCH' (expected x86_64 or aarch64)." >&2
    exit 2
  fi
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Binary not found: $BIN_PATH" >&2
  exit 1
fi

for cmd in strings grep sort tail awk sha256sum dirname basename ls mktemp; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required tool not found in PATH: $cmd" >&2
    exit 1
  fi
done

BIN_DIR="$(cd "$(dirname "$BIN_PATH")" && pwd)"
BIN_NAME="$(basename "$BIN_PATH")"
BIN_ABS="$BIN_DIR/$BIN_NAME"
SHA_PER_BIN="$BIN_DIR/${BIN_NAME}.sha256"
SHA_MANIFEST="$BIN_DIR/sha256sum.txt"

HOST_RAW_ARCH="$(uname -m)"
HOST_ARCH="$(map_arch "$HOST_RAW_ARCH" || echo "$HOST_RAW_ARCH")"

detect_elf_arch() {
  local bin="$1"
  local machine=""

  if command -v readelf >/dev/null 2>&1; then
    local hdr
    if hdr="$(LC_ALL=C readelf -h "$bin" 2>/dev/null)"; then
      machine="$(printf '%s\n' "$hdr" | awk -F: '/Machine:/ {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}')"
      case "$machine" in
        *X86-64*|*x86-64*|*AMD64*) echo "x86_64"; return 0 ;;
        *AArch64*|*aarch64*) echo "aarch64"; return 0 ;;
      esac
    fi
  fi

  if command -v file >/dev/null 2>&1; then
    local fdesc
    if fdesc="$(LC_ALL=C file -L -b "$bin" 2>/dev/null)"; then
      case "$fdesc" in
        *x86-64*|*x86_64*) echo "x86_64"; return 0 ;;
        *aarch64*|*AArch64*) echo "aarch64"; return 0 ;;
      esac
    fi
  fi

  if command -v llvm-objdump >/dev/null 2>&1; then
    local fhdr
    if fhdr="$(LC_ALL=C llvm-objdump -f "$bin" 2>/dev/null)"; then
      case "$fhdr" in
        *elf64-x86-64*) echo "x86_64"; return 0 ;;
        *elf64-*aarch64*) echo "aarch64"; return 0 ;;
      esac
    fi
  fi

  return 1
}

BIN_ARCH="$(detect_elf_arch "$BIN_ABS" || true)"
if [[ -z "$BIN_ARCH" ]]; then
  echo "ERROR: Unable to determine ELF architecture for $BIN_ABS (ensure readelf, file, or llvm-objdump is installed)." >&2
  exit 1
fi

echo "=== 1. Binary metadata, ELF architecture & SHA256 ==="
ls -lh "$BIN_ABS"
echo "Host architecture     : $HOST_ARCH"
echo "Detected ELF arch     : $BIN_ARCH"
if [[ -n "$EXPECTED_ARCH" ]]; then
  echo "Expected ELF arch     : $EXPECTED_ARCH"
  if [[ "$BIN_ARCH" != "$EXPECTED_ARCH" ]]; then
    echo "ERROR: Architecture mismatch: expected $EXPECTED_ARCH, got $BIN_ARCH ($BIN_ABS)." >&2
    exit 1
  fi
fi

if [[ "$BIN_ARCH" == "$HOST_ARCH" ]]; then
  if [[ -x "$BIN_ABS" ]]; then
    "$BIN_ABS" --version || true
  fi
else
  echo "[INFO] Cross-architecture binary ($BIN_ARCH on $HOST_ARCH host); skipping --version execution."
fi

(
  cd "$BIN_DIR"
  sha256sum "$BIN_NAME" > "${BIN_NAME}.sha256"
  if [[ -f sha256sum.txt ]]; then
    tmp_sha="$(mktemp)"
    awk -v target="$BIN_NAME" '{ f = $2; sub(/^\*/, "", f); if (f != target) print }' sha256sum.txt > "$tmp_sha"
    cat "${BIN_NAME}.sha256" >> "$tmp_sha"
    mv "$tmp_sha" sha256sum.txt
    chmod 0644 sha256sum.txt
  else
    cp "${BIN_NAME}.sha256" sha256sum.txt
  fi
)
cat "$SHA_PER_BIN"

echo ""
echo "=== 2. Shared library & GLIBC <= ${MAX_GLIBC_MAJOR}.${MAX_GLIBC_MINOR} gate ==="
if [[ "$BIN_ARCH" == "$HOST_ARCH" ]] && command -v ldd >/dev/null 2>&1; then
  ldd "$BIN_ABS" || true
fi

declare -a OBJDUMP_CANDIDATES=()
if [[ "$BIN_ARCH" == "aarch64" && "$HOST_ARCH" != "aarch64" ]]; then
  OBJDUMP_CANDIDATES=("aarch64-linux-gnu-objdump" "llvm-objdump" "objdump")
elif [[ "$BIN_ARCH" == "x86_64" && "$HOST_ARCH" != "x86_64" ]]; then
  OBJDUMP_CANDIDATES=("x86_64-linux-gnu-objdump" "llvm-objdump" "objdump")
else
  OBJDUMP_CANDIDATES=("objdump" "llvm-objdump")
fi

OBJDUMP_OUT=""
OBJDUMP_USED=""
for cand in "${OBJDUMP_CANDIDATES[@]}"; do
  if command -v "$cand" >/dev/null 2>&1; then
    if out="$(LC_ALL=C "$cand" -T "$BIN_ABS" 2>/dev/null)" && [[ -n "$out" ]]; then
      OBJDUMP_OUT="$out"
      OBJDUMP_USED="$cand"
      break
    fi
  fi
done

if [[ -z "$OBJDUMP_USED" ]] && command -v readelf >/dev/null 2>&1; then
  if out="$(LC_ALL=C readelf -V -W "$BIN_ABS" 2>/dev/null)" && [[ "$out" == *GLIBC_* ]]; then
    OBJDUMP_OUT="$out"
    OBJDUMP_USED="readelf -V -W"
  fi
fi

if [[ -z "$OBJDUMP_USED" ]]; then
  echo "ERROR: No working objdump or readelf tool (${OBJDUMP_CANDIDATES[*]}, readelf) could inspect dynamic symbols of $BIN_ABS ($BIN_ARCH)." >&2
  exit 1
fi
echo "Dynamic symbol reader : $OBJDUMP_USED"

GLIBC_VERSIONS="$(
  printf '%s\n' "$OBJDUMP_OUT" \
    | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' \
    | sort -Vu || true
)"

if [[ -z "$GLIBC_VERSIONS" ]]; then
  echo "ERROR: No GLIBC_* dynamic symbols found via $OBJDUMP_USED -T $BIN_ABS" >&2
  exit 1
fi

echo "Top 10 GLIBC symbol versions:"
printf '%s\n' "$GLIBC_VERSIONS" | tail -n 10

HIGHEST_GLIBC="$(printf '%s\n' "$GLIBC_VERSIONS" | tail -n 1)"
HIGHEST_NUM="${HIGHEST_GLIBC#GLIBC_}"
echo "Highest GLIBC version detected: $HIGHEST_GLIBC"

if ! awk -v ver="$HIGHEST_NUM" -v max_maj="$MAX_GLIBC_MAJOR" -v max_min="$MAX_GLIBC_MINOR" '
  BEGIN {
    split(ver, parts, ".");
    maj = parts[1] + 0;
    min = (length(parts) >= 2 ? parts[2] + 0 : 0);
    if (maj > max_maj || (maj == max_maj && min > max_min)) {
      exit 1;
    }
    exit 0;
  }
'; then
  echo "ERROR: Highest GLIBC version ($HIGHEST_GLIBC) exceeds limit (GLIBC_${MAX_GLIBC_MAJOR}.${MAX_GLIBC_MINOR})!" >&2
  exit 1
fi
echo "[PASS] GLIBC compatibility gate passed ($HIGHEST_GLIBC <= GLIBC_${MAX_GLIBC_MAJOR}.${MAX_GLIBC_MINOR})."

echo ""
echo "=== 3. Required turbo & Careful Resume strings gate ==="
TMP_STRINGS="$(mktemp)"
trap 'rm -f "$TMP_STRINGS"' EXIT
strings "$BIN_ABS" > "$TMP_STRINGS"

REQUIRED_STRINGS=(
  "bbr_turbo"
  "bbr2_turbo"
  "bbr2_gcongestion"
  "ignoring malformed stream on authenticated TUIC connection"
  "QUIC Careful Resume enabled on wind-tuic (quiche) inbound"
)

MISSING=0
for needle in "${REQUIRED_STRINGS[@]}"; do
  if grep -Fq -- "$needle" "$TMP_STRINGS"; then
    echo "  [OK] Found required string: $needle"
  else
    echo "  [FAIL] Missing required string: $needle" >&2
    MISSING=1
  fi
done

for info_needle in "quiche local connection close error" "QUIC Careful Resume evaluated"; do
  if grep -Fq -- "$info_needle" "$TMP_STRINGS"; then
    echo "  [INFO] Found auxiliary string: $info_needle"
  fi
done

if [[ "$MISSING" -ne 0 ]]; then
  echo "ERROR: One or more required strings were not found in $BIN_ABS" >&2
  exit 1
fi

echo ""
echo "ALL BINARY VERIFICATION GATES PASSED."
