#!/usr/bin/env bash
set -Eeuo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this installer as root: sudo bash install.sh" >&2
  exit 1
fi

SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
INSTALL_DIR="/opt/vomeet"
NODE_VERSION="v22.24.0"

retry() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if "$@"; then return 0; fi
    echo "Command failed (attempt ${attempt}/5); retrying..." >&2
    sleep "$((attempt * 3))"
  done
  return 1
}

download() {
  local output="$1" url
  shift
  for url in "$@"; do
    if retry curl --fail --location --connect-timeout 15 --retry 2 --output "$output" "$url"; then return 0; fi
  done
  echo "Could not download a required file from the available mirrors." >&2
  return 1
}

if ! command -v apt-get >/dev/null 2>&1; then
  echo "This installer supports Debian and Ubuntu systems with apt." >&2
  exit 1
fi

retry apt-get -o Acquire::Retries=5 update
retry apt-get -o Acquire::Retries=5 install -y curl ca-certificates xz-utils python3 build-essential cmake
for optional_package in caddy coturn ufw; do
  if ! apt-get -o Acquire::Retries=3 install -y "$optional_package"; then
    echo "WARNING: Optional package $optional_package could not be installed. Continue with your distribution package manager if needed." >&2
  fi
done

if ! command -v node >/dev/null 2>&1 || ! node -e 'const [major,minor]=process.versions.node.split(".").map(Number);process.exit(major>22||(major===22&&minor>=24)?0:1)' 2>/dev/null; then
  case "$(uname -m)" in
    x86_64) NODE_ARCH="x64" ;;
    aarch64|arm64) NODE_ARCH="arm64" ;;
    *) echo "Unsupported CPU architecture: $(uname -m). Supported: x86_64 and arm64." >&2; exit 1 ;;
  esac
  if ! ldd --version 2>&1 | head -n 1 | grep -Eq '2\.(2[8-9]|[3-9][0-9])'; then
    echo "This Linux release has an older GNU C library. Node.js 22 requires glibc 2.28 or newer; upgrade the OS before installing." >&2
    exit 1
  fi
  NODE_FILE="node-${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz"
  TEMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TEMP_DIR"' EXIT
  NODE_MIRRORS=("https://nodejs.org/dist" "https://npmmirror.com/mirrors/node")
  download "$TEMP_DIR/SHASUMS256.txt" "${NODE_MIRRORS[0]}/${NODE_VERSION}/SHASUMS256.txt" "${NODE_MIRRORS[1]}/${NODE_VERSION}/SHASUMS256.txt"
  download "$TEMP_DIR/$NODE_FILE" "${NODE_MIRRORS[0]}/${NODE_VERSION}/$NODE_FILE" "${NODE_MIRRORS[1]}/${NODE_VERSION}/$NODE_FILE"
  (cd "$TEMP_DIR" && grep " ${NODE_FILE}$" SHASUMS256.txt | sha256sum --check --status)
  tar -xJf "$TEMP_DIR/$NODE_FILE" -C /usr/local --strip-components=1
  rm -rf "$TEMP_DIR"
  trap - EXIT
  hash -r
fi

if ! node -e 'const [major,minor]=process.versions.node.split(".").map(Number);process.exit(major>22||(major===22&&minor>=24)?0:1)' 2>/dev/null; then
  echo "Node.js 22.24 or newer is required. The installer could not select a compatible runtime." >&2
  exit 1
fi

mkdir -p "$INSTALL_DIR"
if [ "$SOURCE_DIR" != "$INSTALL_DIR" ]; then
  for item in cli docs server src tests admin.html index.html login.html package.json package-lock.json vite.config.js install.sh make-installer.sh; do
    if [ -e "$SOURCE_DIR/$item" ]; then cp -a "$SOURCE_DIR/$item" "$INSTALL_DIR/"; fi
  done
fi

cd "$INSTALL_DIR"
retry npm ci --no-audit --no-fund
NODE_OPTIONS="--max-old-space-size=512" npm run build
npm prune --omit=dev --no-audit --no-fund
chmod -R a+rX "$INSTALL_DIR"

if [ -e /etc/vomeet/vomeet.env ]; then
  systemctl restart vomeet
  echo "VortixMeet was updated."
else
  node cli/platform.js install </dev/tty
fi
