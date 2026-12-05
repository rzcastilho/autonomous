# syntax=docker/dockerfile:1
#
# Always-containerized runtime (feature 031). One multi-stage Dockerfile:
#
#   base       OS, git, gh, Node (tool runtime for the agent CLI), the agent CLI,
#              non-root user, the default system packages (scripts/apt/base-packages).
#              Feature 064: no optional capability or operator package lives here; those
#              come from `.autonomous.toml` (`image.apt`, `image.capabilities.*`), built into
#              the per-target image. The release image is built from this later.
#   toolchain  base + build deps + mise + the repository's mise.toml toolchain.
#   dev        toolchain; source is bind-mounted at /workspace, not copied.
#   build      toolchain + the sources; compiles `mix release` (MIX_ENV=prod).
#   engine     (opt-in, feature 046) rootless container-engine sidecar; not part of dev/release
#   release    base + the release only: no mise, no Erlang/Elixir install, no
#              sources at runtime (FR-002). Started by `bin/autonomous start`.
#
# Erlang/Elixir versions are NOT restated here (FR-010): `mise install` reads
# mise.toml, the single version source. No secret is a build arg or ENV (FR-015).

ARG DEBIAN_TAG=bookworm-slim
# Pins the `engine` stage's base tag only (feature 046). The docker client pin lives in
# scripts/capabilities/docker.sh; a guard keeps the two equal (feature 064, FR-015b).
ARG DOCKER_VERSION=29.9.2

# ---------------------------------------------------------------------------
FROM debian:${DEBIAN_TAG} AS base

ARG UID=1000
ARG GID=1000
ARG GH_VERSION=2.102.0
ARG NODE_MAJOR=22
ARG CLAUDE_CODE_VERSION=2.1.286
ARG CLAUDE_AGENT_ACP_VERSION=0.70.0

ENV DEBIAN_FRONTEND=noninteractive \
    AUTONOMOUS_CONTAINER=1 \
    AUTONOMOUS_CONSOLE_IP=0.0.0.0 \
    LANG=C.UTF-8

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git openssh-client python3 util-linux procps libnss-wrapper \
 && rm -rf /var/lib/apt/lists/*

# Node.js: runtime for the coding-agent CLI only (no console build step).
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
 && apt-get install -y --no-install-recommends nodejs \
 && rm -rf /var/lib/apt/lists/*

# gh, pinned, from the official release tarball.
RUN arch="$(dpkg --print-architecture)" \
 && curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${arch}.tar.gz" \
      | tar -xz -C /tmp \
 && install -m 0755 "/tmp/gh_${GH_VERSION}_linux_${arch}/bin/gh" /usr/local/bin/gh \
 && rm -rf "/tmp/gh_${GH_VERSION}_linux_${arch}"

# The coding-agent CLI, pinned (FR-011). Resolves on PATH for every user.
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
 && npm cache clean --force

# 065: the ACP adapter jido_harness v3 spawns for the :claude provider. Pinned to the
# version the harness adapter pins (guard: acp_adapter_pin_test).
RUN npm install -g "@agentclientprotocol/claude-agent-acp@${CLAUDE_AGENT_ACP_VERSION}" \
 && npm cache clean --force

# The adapter otherwise runs the CLI bundled in its own claude-agent-sdk dependency
# (0.70.0 bundles 2.1.232, which the API refuses for current models). Point it at the
# CLAUDE_CODE_VERSION pin above so the pinned CLI is the one every session runs.
ENV CLAUDE_CODE_EXECUTABLE=/usr/bin/claude

# Non-root user with the host's ids so bind-mounted files stay owned by the
# operator (FR-006). Reuse a pre-existing group with the requested gid.
RUN (getent group "${GID}" >/dev/null || groupadd -g "${GID}" autonomous) \
 && useradd -m -u "${UID}" -g "${GID}" -s /bin/bash autonomous \
 && chmod 1777 /home/autonomous

# The only repositories in the container are the ones deliberately mounted, and
# their owner is the host operator (FR-008).
RUN git config --system safe.directory '*'

COPY --chmod=0755 scripts/android-emulator /usr/local/bin/android-emulator

# Feature 048: publish over SSH trusting only GitHub's pinned host keys, never prompting.
COPY --chmod=0644 scripts/ssh/github_known_hosts /etc/ssh/github_known_hosts
COPY --chmod=0644 scripts/ssh/50-autonomous.conf /etc/ssh/ssh_config.d/50-autonomous.conf

# ---- Default system packages (scripts/apt/base-packages) -------------------------
# Committed list installed into every image, published ones included. An install
# failure fails the build (no `|| true`). The copied file is the in-image record.
# Create the directory first: `COPY --chmod` applies the file mode to the parent
# directories it creates, and a 0644 /etc/autonomous is not traversable.
RUN mkdir -p /etc/autonomous && chmod 0755 /etc/autonomous
COPY --chmod=0644 scripts/apt/base-packages /etc/autonomous/base-apt-packages
RUN pkgs="$(grep -Ev '^[[:space:]]*(#|$)' /etc/autonomous/base-apt-packages || true)"; \
    if [ -n "$pkgs" ]; then \
      apt-get update \
   && apt-get install -y --no-install-recommends $pkgs \
   && rm -rf /var/lib/apt/lists/*; \
    fi

# ---------------------------------------------------------------------------
FROM base AS toolchain

ENV MISE_DATA_DIR=/opt/mise \
    MISE_CACHE_DIR=/opt/mise/cache \
    MISE_YES=1 \
    MISE_TRUSTED_CONFIG_PATHS=/workspace:/build \
    MIX_HOME=/opt/mix \
    HEX_HOME=/opt/hex \
    PATH=/opt/mise/shims:${PATH}

# Erlang is compiled from source by mise; these are its documented build deps.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential autoconf m4 libncurses-dev libssl-dev libssh-dev \
      unixodbc-dev xsltproc fop libxml2-utils unzip \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh

RUN mkdir -p /opt/mise /opt/mix /opt/hex /build \
 && chown -R autonomous: /opt/mise /opt/mix /opt/hex /build

USER autonomous
WORKDIR /build

# Cached layer keyed on mise.toml alone.
COPY --chown=autonomous mise.toml ./mise.toml
RUN mise install \
 && mise exec -- mix local.hex --force \
 && mise exec -- mix local.rebar --force

# ---------------------------------------------------------------------------
FROM toolchain AS dev

# Source is bind-mounted at /workspace; _build and deps are per-project named
# volumes (compose.yaml), so host- and container-compiled artefacts never mix.
USER root
RUN mkdir -p /workspace/_build /workspace/deps \
 && chown -R autonomous: /workspace
USER autonomous
WORKDIR /workspace

# erlexec (the agent CLI transport) refuses to start without SHELL.
ENV SHELL=/bin/bash

ENTRYPOINT ["/workspace/scripts/container-entrypoint.sh"]
CMD ["shell"]

# ---------------------------------------------------------------------------
FROM toolchain AS build

ENV MIX_ENV=prod
WORKDIR /build

# Dependency layers first: cached until mix.exs / mix.lock / config change.
COPY --chown=autonomous mix.exs mix.lock ./
COPY --chown=autonomous config config
RUN mise exec -- mix deps.get --only prod \
 && mise exec -- mix deps.compile

COPY --chown=autonomous lib lib
COPY --chown=autonomous priv priv
COPY --chown=autonomous rel rel
RUN mise exec -- mix release autonomous --path /build/release

# ---------------------------------------------------------------------------
FROM base AS release

# The release bundles its ERTS; these are the shared libraries it links against
# (the base already carries libssl3 through curl, listed here to pin the intent).
RUN apt-get update \
 && apt-get install -y --no-install-recommends libstdc++6 libncurses6 libssl3 \
 && rm -rf /var/lib/apt/lists/*

COPY --from=build --chown=autonomous /build/release /app
# Feature 050: any non-root uid reads the release tree (releases/COOKIE, boot files)
# and the release boot writes its runtime sys.config under /app/tmp (RELEASE_TMP).
RUN chmod -R a+rX /app \
 && mkdir -p /app/tmp \
 && chmod 1777 /app/tmp
COPY --chmod=0755 scripts/container-entrypoint.sh /usr/local/bin/container-entrypoint.sh

USER autonomous
WORKDIR /app

# erlexec (the agent CLI transport) refuses to start without SHELL.
ENV SHELL=/bin/bash

ENTRYPOINT ["/usr/local/bin/container-entrypoint.sh"]
CMD ["release"]

# ---------------------------------------------------------------------------
# Container-engine sidecar (feature 046, research R1). Only built for the
# `engine` compose service (compose.engine.yaml); `dev` and `release` never
# depend on it. Rootless on purpose (constitution III): `docker run --privileged`
# from a session is privileged only inside a user namespace whose root is the
# operator's uid, and files written to a bind-mounted worktree stay operator-owned.
# The upstream image's `rootless` user is uid 1000; re-create it with the
# operator's ids (reusing a pre-existing group with the requested gid, as `base`
# does) so any uid works. Its subordinate id ranges live in /etc/subuid|subgid.
FROM docker:${DOCKER_VERSION}-dind-rootless AS engine

ARG UID=1000
ARG GID=1000

USER root
RUN set -eux; \
    [ "${UID}" != 0 ] || { echo "the engine sidecar must not run as uid 0 (rootless)" >&2; exit 1; }; \
    deluser rootless; \
    (delgroup rootless || true); \
    grp="$(getent group "${GID}" | cut -d: -f1 || true)"; \
    if [ -z "$grp" ]; then grp=rootless; addgroup -g "${GID}" "$grp"; fi; \
    adduser -D -h /home/rootless -u "${UID}" -G "$grp" rootless; \
    grep -q '^rootless:' /etc/subuid || echo 'rootless:100000:65536' >> /etc/subuid; \
    grep -q '^rootless:' /etc/subgid || echo 'rootless:100000:65536' >> /etc/subgid; \
    mkdir -p /home/rootless/.local/share/docker; \
    chown -R "${UID}:${GID}" /home/rootless; \
    apk add --no-cache su-exec
# Published selections start this stage as root through scripts/engine-identity.sh
# (compose.published-engine.yaml, feature 050) so any operator uid works without a rebuild.
COPY --chmod=0755 scripts/engine-identity.sh /usr/local/bin/engine-identity.sh
USER ${UID}
