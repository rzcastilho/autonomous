# 003-target-settings / 003 — Private registries

**Source:** [§ 7 Private registries](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#7-private-registries), [§ 2.3 Schema](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#23-schema), [§ 4.4 Trust](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#44-trust)

**Prerequisites:** 001-mvp/002-target-image-build.md

## Prompt

> A target whose toolchains or dependencies come from a private package registry can be built and run, with the registry declared in the tracked file and its token kept out of every file, image and record.
>
> The file gains `[[registry]]` entries with `name` (lowercase letters, digits, hyphens; unique), `ecosystem`, `url` and an optional `scope`. An entry declares no credential, and a key such as `token` or `token_env` is refused as unknown. The token for a registry named `<name>` comes from the host variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, with the name upper-cased and `-` replaced by `_`. A declared registry whose variable is unset refuses the start before any build, naming the variable. During the target image build the tokens are available to manager and setup commands as build secrets, addressed by registry name, and are written to no image layer and no build output. Changing `[[registry]]` does not change the target image hash. Tokens never reach the engine sidecar. The Configuration page lists declared registries by name, ecosystem and URL only.
>
> Sessions need the same tokens to install dependencies, so the tokens are delivered to agent sessions under the same variable names, and the existing credential mask covers them in conversation files, transcripts, the store and the console.
>
> Acceptance scenarios: when a file declares registry `internal-npm` and `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM` is unset, the start is refused naming that variable and nothing is built. When the variable is set and a manager's `run` command installs a package from the registry, the build succeeds and the token appears in no layer of the image and not in the build output shown on failure. When a session prints its environment, the recorded conversation shows the token masked. When the engine sidecar is running, its environment does not contain the token.

## Scope boundary

The orchestrator does not write registry configuration files for any ecosystem; manager, setup and session commands use the token themselves.

## Open questions

- Delivery of tokens to sessions is a recommendation of the source, not yet a decision; it differs from publishing credentials, which sessions never see.
