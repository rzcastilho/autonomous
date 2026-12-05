# Capability recipe `android` (feature 055). Runs as root under `sh -ec` in the target build.
# No parameters. ANDROID_HOME, ANDROID_SDK_ROOT, ANDROID_AVD_HOME and the PATH suffix come
# from the registry's ENV lines that precede this step. Installs what `build --android` does;
# `scripts/android-emulator` is already in every base (research R5).
# Pins equal the Dockerfile ARG defaults (guarded by capability_recipes_test).
ANDROID_CMDLINE_TOOLS=11076708
ANDROID_SYSTEM_IMAGE="system-images;android-34;google_apis;x86_64"
ANDROID_PLATFORM="platforms;android-34"

apt-get update
apt-get install -y --no-install-recommends curl ca-certificates openjdk-17-jdk-headless unzip libpulse0 libnss3 libx11-6 libxcb1 libxext6
rm -rf /var/lib/apt/lists/*
mkdir -p "$ANDROID_HOME/cmdline-tools" "$ANDROID_AVD_HOME"
curl -fsSL -o /tmp/cmdline-tools.zip "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS}_latest.zip"
unzip -q /tmp/cmdline-tools.zip -d "$ANDROID_HOME/cmdline-tools"
mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
rm /tmp/cmdline-tools.zip
yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses >/dev/null || true
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "platform-tools" "emulator" "${ANDROID_PLATFORM}" "${ANDROID_SYSTEM_IMAGE}"
echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n autonomous -k "${ANDROID_SYSTEM_IMAGE}" --force
chmod -R a+rwX "$ANDROID_HOME"
