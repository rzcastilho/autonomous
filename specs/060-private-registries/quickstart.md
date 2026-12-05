# Quickstart: validate private registries

Prerequisites: images built (`scripts/autonomous build`), a target checkout `$T` with a committed
`.autonomous.toml`, Python ≥ 3.11. Contracts: [target-file-registry](contracts/target-file-registry.md),
[wrapper-cli](contracts/wrapper-cli.md), [target-image-registry](contracts/target-image-registry.md),
[session-env-and-mask](contracts/session-env-and-mask.md).

## 1. Hermetic suite (default)

```bash
mise exec -- mix test test/autonomous/target_file_py_test.exs \
  test/autonomous/target_image_py_test.exs \
  test/autonomous/container_target_file_cli_test.exs \
  test/autonomous/container_target_image_cli_test.exs \
  test/autonomous/registry_tokens_test.exs \
  test/autonomous/credential_mask_test.exs \
  test/autonomous/declared_environment_test.exs \
  test/autonomous/session_env_inheritance_test.exs
mise exec -- mix test     # full suite, warnings as errors
```

Expected: green. Covers US1 (grammar, unknown `token`, userinfo `url`, derivation), US2 (exit 85 lists
every unset/short variable, StubDocker sees no docker call), US3 hermetic parts (argv/mounts/masked
log/layer-scan hit), US4 (inheritance, mask incl. tuples and store writes), US5 (tag unchanged, overlay
has no `engine`, Configuration row), FR-015 (byte-identical argv and Dockerfile without registries).

## 2. Refusal before anything exists (US2)

```toml
# append to $T/.autonomous.toml and commit
[[registry]]
name = "internal-npm"
ecosystem = "npm"
url = "https://npm.example.internal/"
```

```bash
unset AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM
scripts/autonomous console --target "$T"; echo "exit=$?"
```

Expected: `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM is not set (registry internal-npm)`, `exit=85`;
`docker ps -a`, `docker network ls`, `docker volume ls` unchanged. `export …=short` → same exit,
`shorter than 8 characters`, value not printed.

## 3. Real build with a private registry (US3) — container smoke

`scripts/container-smoke.sh registries` (new step):

1. Starts a throwaway registry container on the host (`verdaccio` or a minimal token-checking HTTP
   file server) needing `Authorization: Bearer $TOKEN`.
2. Fixture target whose manager `run` is
   `curl -fsS -H "Authorization: Bearer $AUTONOMOUS_REGISTRY_TOKEN_SMOKE" <url>/pkg -o /opt/autonomous/target/pkg && echo "$AUTONOMOUS_REGISTRY_TOKEN_SMOKE"`.
3. `release --target` → build succeeds; `build.log` contains `[masked:AUTONOMOUS_REGISTRY_TOKEN_SMOKE]`
   and not the value; `docker save <tag> | grep -c <value>` = 0.
4. A second fixture whose `run` writes the token to `~/.npmrc` → exit 84 at `registry token check`,
   tag absent from `docker image ls`, output has no value.
5. A third fixture whose `run` fails after echoing the token → exit 84, shown tail and log masked.

## 4. Sessions, records, sidecar (US4, US5)

With the smoke instance running (`image.capabilities.docker = true`):

```bash
scripts/autonomous rpc --target "$T" 'IO.inspect(System.get_env("AUTONOMOUS_REGISTRY_TOKEN_SMOKE") != nil)'   # true
docker inspect autonomous-<segment>-engine-1 --format '{{json .Config.Env}}' | grep -c REGISTRY_TOKEN  # 0
```

Run a single-spec whose description asks the agent to run `env`; then:

- conversation file under `transcript_root` and Run Detail: `[masked:AUTONOMOUS_REGISTRY_TOKEN_SMOKE]`,
  `grep -r <value>` over the conversation file and `Autonomous.Store.Export` output = 0 hits;
- Configuration page: `registries` row shows `smoke`, ecosystem, URL; no value.

## 5. Image reuse (FR-009)

Change only the registry's `url`, restart: start line says the image is reused (no `building`), tag
unchanged; Configuration shows the new URL.
