# Feature 049: one build definition shared by the CI `images` check and the
# `publish` job (contracts/workflows.md). Feature 057: the published base is
# minimal, UID/GID 1000 only. Browsers, display stack and container client come
# from a target's `.autonomous.toml` `[image.capabilities]`, never from here.
# Never set DOCKER_VERSION: the Dockerfile default is the engine stage's single pin
# (feature 064: the other build arguments no longer exist).

variable "VERSION" {
  default = "dev"
}

variable "REVISION" {
  default = ""
}

variable "CREATED" {
  default = ""
}

variable "SOURCE" {
  default = "https://github.com/rzcastilho/autonomous"
}

group "ci" {
  targets = ["dev", "release", "engine"]
}

target "_published" {
  context    = "."
  dockerfile = "Dockerfile"
  args = {
    UID = "1000"
    GID = "1000"
  }
  labels = {
    "org.opencontainers.image.version"  = VERSION
    "org.opencontainers.image.revision" = REVISION
    "org.opencontainers.image.source"   = SOURCE
    "org.opencontainers.image.created"  = CREATED
    "dev.autonomous.uid"                = "1000"
    "dev.autonomous.gid"                = "1000"
    "dev.autonomous.identity"           = "any"
  }
}

target "dev" {
  inherits = ["_published"]
  target   = "dev"
  tags     = ["autonomous-dev:ci"]
}

target "release" {
  inherits = ["_published"]
  target   = "release"
  tags     = ["autonomous-release:ci"]
}

target "engine" {
  inherits = ["_published"]
  target   = "engine"
  tags     = ["autonomous-engine:ci"]
}
