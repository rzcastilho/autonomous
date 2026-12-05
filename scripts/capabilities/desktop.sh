# Capability recipe `desktop` (feature 055). Runs as root under `sh -ec` in the target build.
# No parameters, no image variables. Installs what `build --desktop` puts in the base:
# virtual display and the noVNC viewer stack.
apt-get update
apt-get install -y --no-install-recommends \
  xvfb xauth xdotool imagemagick x11vnc novnc websockify dbus-x11 \
  fonts-liberation fonts-noto-color-emoji \
  libnss3 libgtk-3-0 libasound2 libgbm1 libxss1
rm -rf /var/lib/apt/lists/*
