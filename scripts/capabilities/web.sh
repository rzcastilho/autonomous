# Capability recipe `web` (feature 055). Runs as root under `sh -ec` in the target build.
# Parameter: PLAYWRIGHT_VERSION (exact MAJOR.MINOR.PATCH, validated by target_file.py).
# The image variables (PLAYWRIGHT_BROWSERS_PATH, PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD, NODE_PATH)
# come from the registry's ENV line that precedes this step. Installs what `build --web` does.
NODE_MAJOR=22

: "${PLAYWRIGHT_VERSION:?PLAYWRIGHT_VERSION is required}"

# Node.js only when the base has no npm (a minimal base may not ship it).
if ! command -v npm >/dev/null 2>&1; then
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl gnupg
  curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash -
  apt-get install -y --no-install-recommends nodejs
  rm -rf /var/lib/apt/lists/*
fi

mkdir -p "$PLAYWRIGHT_BROWSERS_PATH"
npm install -g "playwright@${PLAYWRIGHT_VERSION}"
PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=0 playwright install --with-deps chromium firefox webkit
chmod -R a+rX "$PLAYWRIGHT_BROWSERS_PATH"
npm cache clean --force
rm -rf /var/lib/apt/lists/*
