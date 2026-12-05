# Capability recipe `docker` (feature 055). Runs as root under `sh -ec` in the target build.
# No parameters, no image variables. Installs what `build --docker` puts in the base:
# static docker client + compose/buildx plugins. The daemon lives in the engine sidecar.
# Pins equal the Dockerfile ARG defaults (guarded by capability_recipes_test).
DOCKER_VERSION=29.9.2
COMPOSE_VERSION=5.6.1
BUILDX_VERSION=0.38.1

arch="$(uname -m)"
case "$arch" in
  x86_64) compose_arch=x86_64; buildx_arch=amd64 ;;
  aarch64) compose_arch=aarch64; buildx_arch=arm64 ;;
  *) echo "unsupported architecture: $arch" >&2; exit 1 ;;
esac

if ! command -v curl >/dev/null 2>&1; then
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl
  rm -rf /var/lib/apt/lists/*
fi

curl -fsSL "https://download.docker.com/linux/static/stable/${arch}/docker-${DOCKER_VERSION}.tgz" \
  | tar -xz -C /tmp docker/docker
install -m 0755 /tmp/docker/docker /usr/local/bin/docker
rm -rf /tmp/docker
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL -o /usr/local/lib/docker/cli-plugins/docker-compose \
  "https://github.com/docker/compose/releases/download/v${COMPOSE_VERSION}/docker-compose-linux-${compose_arch}"
curl -fsSL -o /usr/local/lib/docker/cli-plugins/docker-buildx \
  "https://github.com/docker/buildx/releases/download/v${BUILDX_VERSION}/buildx-v${BUILDX_VERSION}.linux-${buildx_arch}"
chmod 0755 /usr/local/lib/docker/cli-plugins/docker-compose /usr/local/lib/docker/cli-plugins/docker-buildx
mkdir -p /etc/autonomous
printf '%s\n' "docker=${DOCKER_VERSION}" "compose=${COMPOSE_VERSION}" "buildx=${BUILDX_VERSION}" \
  > /etc/autonomous/container-engine
