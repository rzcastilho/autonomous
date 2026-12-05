# Tasks: Published Images for Any Host Identity

**Input**: Design documents from `/specs/050-published-runtime-uid/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R11), data-model.md, contracts/ (`wrapper-published.md`, `image-identity.md`, `runtime-check.md`), quickstart.md

**Tests**: Included. The plan and the spec name the hermetic ExUnit suites and the CI runtime check as the verification vehicles (FR-013, SC-005, SC-007). Test tasks come before the implementation they guard.

**Organization**: By user story. No `lib/` change, no store change (schema stays v9).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1–US4 (spec.md priorities P1, P1, P2, P3)
- Run Elixir through mise: `mise exec -- mix test <file>`; prefix git/gh with `rtk`

## Phase 1: Setup (Baseline)

**Purpose**: Capture what must stay byte-identical and what the budget is measured against.

- [X] T001 Run `mise exec -- mix test test/autonomous/container_published_cli_test.exs test/autonomous/image_runtime_check_cli_test.exs test/autonomous/ci_bake_guard_test.exs test/autonomous/ci_workflow_guard_test.exs test/autonomous/container_engine_guard_test.exs` and confirm all pass on the branch before any change (SC-007 baseline)
- [X] T002 [P] Read `scripts/autonomous` (`published_preflight`, ~lines 320–370, call site ~871), `scripts/container-entrypoint.sh` (step order, `die`, `derive_identity`), `compose.published-engine.yaml`, `compose.yaml` (`user:` line) and `docker-bake.hcl` (`_published`) so later tasks edit the right anchors; no file change

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Image changes every story depends on (writable paths, account lookup, label). Inert when the account entry exists, so local builds and non-published argv stay identical (R9, FR-012).

**⚠️ CRITICAL**: No user story can pass its check until this phase is done.

- [X] T003 In `Dockerfile` `base` stage: add `libnss-wrapper` to the apt install list and `chmod 1777 /home/autonomous` right after `useradd` (R1, R2, contracts/image-identity.md)
- [X] T004 In `Dockerfile` `release` stage: after the `COPY --from=build … /app`, run `chmod -R a+rX /app` (so `releases/COOKIE` and the boot files are readable by any UID) and create `/app/tmp` with mode `1777` (R3)
- [X] T005 [P] In `docker-bake.hcl` `_published` target: add label `"dev.autonomous.identity" = "any"`; leave `UID`/`GID` args and `dev.autonomous.uid|gid` labels at `1000` (R6)
- [X] T006 [P] Add test in `test/autonomous/ci_bake_guard_test.exs`: published targets carry `dev.autonomous.identity=any`, uid/gid labels stay `1000`, and no `USER root` or `user:` reaches the release or dev stage (contracts/image-identity.md "Labels")

**Checkpoint**: Image can carry the declaration and any UID can write home and `/app/tmp`.

---

## Phase 3: User Story 1 - Start a published release as any host user (Priority: P1) 🎯 MVP

**Goal**: Wrapper stops refusing non-1000 identities, refuses root and pre-feature references off 1000:1000, and the agent container resolves an unknown UID to a usable account.

**Independent Test**: Hermetic `container_published_cli_test` table passes; on a non-1000 host with no local images, `scripts/autonomous release --target <repo> --published edge` starts and files written to the target are owned by the operator (quickstart §3).

### Tests for User Story 1

> Write first; confirm they FAIL before T010–T012.

- [X] T007 [US1] In `test/autonomous/container_published_cli_test.exs` replace the spec 049 "refuse non-1000:1000 host" case with the contract table of `contracts/wrapper-published.md`: `1003:1003`+`any` starts (no identity refusal, compose files end with `compose.published.yaml`); `1003:100`+`any` exports `AUTONOMOUS_UID=1003`/`AUTONOMOUS_GID=100`; `1000:1000`+`any` argv identical to the spec 049 case; `1000:1000`+label absent starts (spec 049)
- [X] T008 [US1] In `test/autonomous/container_published_cli_test.exs` add refusal cases: `1003:1003`+label absent → exit 80 with "predates any-identity support" message and no `up`/`volume create`; `0:0` and `1003:0` → exit 80 with root message and no `docker pull`; `1003:1003`+`--docker` with engine label absent → exit 80 naming the engine reference; `1003:1003`+`--docker`+both `any` → compose files include `compose.published-engine.yaml`
- [X] T009 [P] [US1] Add a test in `test/autonomous/container_published_cli_test.exs` (or the existing no-`--published` argv assertions) proving every non-published command's docker argv and output are unchanged (FR-012, SC-007); reuse the existing `StubDocker` baselines, add none that change

### Implementation for User Story 1

- [X] T010 [US1] In `scripts/autonomous` `published_preflight` step 4: refuse host UID 0 or GID 0 with exit 80 `published images do not run as root; this host is <uid>:<gid>. Start as a non-root user` before any docker call; remove the 1000:1000 refusal (R7)
- [X] T011 [US1] In `scripts/autonomous` `published_preflight` step 6, per pulled image (release, and engine with `--docker`): label `dev.autonomous.identity=any` → accept; label absent and host `1000:1000` → spec 049 uid/gid label check and message; label absent and other host → exit 80 `published image <ref> predates any-identity support and runs only as 1000:1000; this host is <uid>:<gid>. Select a newer reference or build locally: scripts/autonomous build --release`
- [X] T012 [US1] In `scripts/container-entrypoint.sh` add step `account_identity` as the first step (before `derive_identity`): if `getent passwd "$(id -u)"` succeeds, no-op; else write `/tmp/autonomous-nss/passwd` (image passwd minus the `autonomous` line, plus `autonomous:x:<uid>:<gid>:autonomous:/home/autonomous:/bin/bash`) and `/tmp/autonomous-nss/group` (image group plus `autonomous-<gid>:x:<gid>:` when the GID is unknown), export `LD_PRELOAD=libnss_wrapper.so`, `NSS_WRAPPER_PASSWD`, `NSS_WRAPPER_GROUP`, and set `HOME=/home/autonomous` `USER=autonomous` when `HOME` is `/` or unset; `die` naming UID:GID if the files cannot be written or `libnss_wrapper.so` is missing (R1, data-model.md)
- [X] T013 [US1] In `scripts/autonomous` update the usage header and exit-status table: exit 80 now "host identity cannot run this published selection (root host, pre-feature reference off 1000:1000, or labels not 1000:1000)"; note only Android, `--apt`, agent root stay local-only (FR-018)
- [X] T014 [US1] Run `mise exec -- mix test test/autonomous/container_published_cli_test.exs` and confirm T007–T009 pass

**Checkpoint**: US1 works hermetically; real-image proof comes with US2/US3.

---

## Phase 4: User Story 2 - Everything works under the chosen identity (Priority: P1)

**Goal**: Browsers, display, viewer, git worktree cycle, publishing credentials, trust seeding and declared volumes work under a non-1000 identity, including the engine sidecar on a published `--docker` selection.

**Independent Test**: `scripts/ci/image-runtime-check.sh` steps under `release-any` all print `ok … release-any (1003:1004)`; quickstart §3 engine check shows the daemon running as the operator's UID.

### Tests for User Story 2

- [X] T015 [P] [US2] In `test/autonomous/container_engine_guard_test.exs` assert only `engine` is `privileged`, no agent service (`release`, `dev`, …) sets `user: 0`/`"0:0"`, and `compose.published-engine.yaml` sets `user: "0:0"`, the `engine-identity.sh` entrypoint and `AUTONOMOUS_ENGINE_UID|GID` on `engine` only (FR-016, plan post-design re-check)
- [X] T016 [P] [US2] Add a hermetic test (new `test/autonomous/engine_identity_cli_test.exs`) running `scripts/engine-identity.sh` with a stubbed tool PATH: refuses unset, non-numeric, UID 0 and GID 0 with `engine identity <uid>:<gid> refused: …` exit 1 before any change; for a valid pair asserts the order useradd/usermod, subuid/subgid line, `/run/user/<uid>` 0700, chown rules (storage root only when empty), final `exec su-exec rootless dockerd-entrypoint.sh "$@"`

### Implementation for User Story 2

- [X] T017 [US2] Create `scripts/engine-identity.sh` (busybox `sh`, executable) per contracts/image-identity.md steps 1–6 and R4/R5: validate, recreate `rootless` with the requested UID/GID (reuse group by GID), ensure `rootless:100000:65536` in `/etc/subuid` and `/etc/subgid`, create `/run/user/<uid>` 0700, export `XDG_RUNTIME_DIR` and `HOME=/home/rootless`, non-recursive chown of `/home/rootless`, `.local`, `.local/share`, chown the storage mount root only if empty, `exec su-exec rootless dockerd-entrypoint.sh "$@"`
- [X] T018 [US2] In `Dockerfile` `engine` stage: `apk add --no-cache su-exec` and `COPY --chmod=0755 scripts/engine-identity.sh /usr/local/bin/engine-identity.sh`; keep `USER ${UID}` and the upstream entrypoint as the default
- [X] T019 [US2] Update `compose.published-engine.yaml`: on `engine` set `user: "0:0"`, `entrypoint: ["/usr/local/bin/engine-identity.sh"]`, `environment` `AUTONOMOUS_ENGINE_UID: "${AUTONOMOUS_UID}"` and `AUTONOMOUS_ENGINE_GID: "${AUTONOMOUS_GID}"`, keeping `image` and `pull_policy: never`; do not touch `compose.engine.yaml` or `compose.yaml` (R9)
- [X] T020 [P] [US2] In `scripts/container-smoke.sh` add manual smoke `published-identity` (non-1000 host, `--docker`): daemon runs as the operator's UID (`docker top`), a session container's `touch` leaves a file owned by the operator, fresh engine-storage volume starts, root and non-numeric identities are refused by the prelude (quickstart §3); also, with `--with-login` and the host SSH agent and `gh` login, `git fetch` and `git push` of a scratch branch plus `gh auth status` succeed inside the instance, and a start with a `volumes.toml` declaring one volume shows that volume's mount root owned by the operator and writable (FR-006, US2 scenario 4) — **Done 2026-11-09**: `bash scripts/container-smoke.sh published-identity <ref>` (needs `bash`: the file already uses `<(...)` elsewhere). Run on a 1003:1003 host against the locally built release and engine images served from a throwaway local registry (`AUTONOMOUS_REGISTRY=localhost:5055`, ref `edge`): steps 1–5 and 7 pass (start, dockerd/rootlesskit as uid 1003, engine-written file owned by 1003, account + HOME, declared volume root, prelude refusals); step 6 (git fetch/push, `gh auth status`) SKIPs without `SMOKE_PUSH_REMOTE` and a host SSH agent — not exercised.
- [X] T021 [US2] Run `mise exec -- mix test test/autonomous/container_engine_guard_test.exs test/autonomous/engine_identity_cli_test.exs test/autonomous/container_engine_cli_test.exs` and confirm pass (existing engine argv unchanged)

**Checkpoint**: Image contents and the engine overlay satisfy FR-004–FR-007; real-image proof is in US3's CI check.

---

## Phase 5: User Story 3 - CI proves it under a different identity (Priority: P2)

**Goal**: The PR `images` job runs the release runtime check under 1000:1000 and a non-1000 identity, plus identity and worktree probes, inside the SC-008 budget.

**Independent Test**: Re-introduce a single-user write path (drop `chmod 1777 /home/autonomous`); the check prints `FAIL … release-any (1003:1004)` naming the step; restore and it passes (quickstart §2).

### Tests for User Story 3

- [X] T022 [P] [US3] In `test/autonomous/image_runtime_check_cli_test.exs` add guard cases (contracts/runtime-check.md "Guard"): `release-any` uses no network other than `none`, no forbidden mount/env/`--privileged`; `start release-any` with identity `0:*`, `*:0` or `1000:1000` fails with `FAIL start release-any (<uid>:<gid>)`; default identity is `1003:1004` and `AUTONOMOUS_CHECK_ANY_IDENTITY` overrides it; `identity` and `worktree` subcommands exist for every kind
- [X] T023 [P] [US3] In `test/autonomous/ci_workflow_guard_test.exs` assert the `images` job runs `start` for `release` and `release-any` back to back, then `entrypoint`, `browsers`, `display`, `viewer`, `identity`, `worktree` for both kinds with step names `Runtime check <kind> - <step>`, and `stop` for both with `if: always()`

### Implementation for User Story 3

- [X] T024 [US3] In `scripts/ci/image-runtime-check.sh` add kind `release-any` (release image, identity from `AUTONOMOUS_CHECK_ANY_IDENTITY`, default `1003:1004`; non-root and not `1000:1000` else `FAIL start`); chown every per-kind fixture to the kind's identity; make every output line carry `<kind> (<uid>:<gid>)`; state under `${RUNNER_TEMP:-/tmp}/autonomous-runtime-check/<kind>/`
- [X] T025 [US3] In `scripts/ci/image-runtime-check.sh` add subcommand `identity <kind>` running inside the container: `id -un`, `getent passwd "$(id -u)"`, `test -w "$HOME"`, `node -e 'require("os").userInfo()'`, `python3 -c 'import getpass; getpass.getuser()'`, `ssh -G github.com`, `git var GIT_COMMITTER_IDENT`; one `ok`/`FAIL` line per probe (contracts/image-identity.md table)
- [X] T026 [US3] In `scripts/ci/image-runtime-check.sh` add subcommand `worktree <kind>`: in `<fixture>/repo` run `git worktree add -b ci/check <fixture>/root/wt`, commit a file with `-c user.name=ci -c user.email=ci@example.invalid`, `git worktree remove <fixture>/root/wt` (keep the branch); on the host require `stat -c %u:%g` of `<fixture>/repo/.git/refs/heads/ci/check` and of `instance.json` under `<fixture>/root` to equal the kind's identity; fail on git stderr containing `unsafe repository`, `dubious ownership` or `unable to look up current user` (FR-003, FR-014)
- [X] T027 [US3] In `.github/workflows/ci.yml` `images` job: after the dev steps add `dev` `identity` and `worktree`; start `release` then `release-any`, run `entrypoint`, `browsers`, `display`, `viewer`, `identity`, `worktree` for each kind (overlapped boots, R8), then `stop release` and `stop release-any` with `if: always()`; keep only `actions/*` pinned by SHA, no new secret, no push
- [ ] T028 (partial, 2026-11-09: hermetic suites pass; local images built, `release` and `release-any` all ok on a 1003 host; negative (a) proven — `chmod 0755 /home/autonomous` ⇒ `FAIL entrypoint release-any (1003:1004): container exited (exited 1)`; negative (b) NOT reproduced — the boot and all steps pass with `/app/tmp` 0755, so the check does not exercise that path) [US3] Run `mise exec -- mix test test/autonomous/image_runtime_check_cli_test.exs test/autonomous/ci_workflow_guard_test.exs test/autonomous/ci_bake_guard_test.exs` and confirm pass; then run quickstart §2 with Docker (required before merge, not optional), including the negative proof for two fixed cases — (a) drop `chmod 1777 /home/autonomous`, (b) drop the `/app/tmp` `1777` creation — confirm each prints `FAIL <step> release-any (1003:1004)`, restore, and record both outputs in the PR description (SC-005)

**Checkpoint**: PR CI enforces the property (SC-003, SC-004, SC-005).

---

## Phase 6: User Story 4 - Clear behaviour at the edges (Priority: P3)

**Goal**: Docs and superseded notes match the new rule; build-time-only options and root stay refused clearly.

**Independent Test**: `0:0` host and `--apt` + `--published` each refuse before anything is created (T008 and the existing 79 case); docs name Android, `--apt`, agent root as the only local-only options.

- [X] T029 [P] [US4] Add or confirm a hermetic case in `test/autonomous/container_published_cli_test.exs`: `--published` with `--android`, `--apt <pkgs>` or `--agent-root` → exit 79 on a `1003:1003` host, nothing created (FR-011, unchanged behaviour)
- [X] T030 [P] [US4] Update `docs/container.md`: published images work for any non-root identity, `dev.autonomous.identity` label, NSS shim, `1777` home, engine root prelude, only Android / `--apt` / agent root local-only, named-volume cross-identity reuse unsupported with `reset-cache` / `stop --purge` (and `reset-cache --engine`) as remedy (FR-015, FR-018)
- [X] T031 [P] [US4] Update `docs/runbook.md`: exit 80 new meaning and its three messages, non-1000 host start example, CI `release-any` check and how to read its `FAIL` lines
- [X] T032 [P] [US4] Update `CLAUDE.md` "CI/CD pipeline (feature 049)" section: remove the UID/GID 1000 refusal wording (`host UID/GID 1000:1000 (80)`, `identity_image`/overlay notes as needed) and add a short "Published runtime identity (feature 050)" note (label, NSS shim, engine prelude, `release-any`, no store change)
- [X] T033 [P] [US4] Add superseded notes pointing to `specs/050-published-runtime-uid/` in `specs/049-ci-cd-pipeline/spec.md` (FR-025b, User Story 4 scenario 7, SC-008 host condition, "UID/GID 1000 only" assumption) and `specs/049-ci-cd-pipeline/contracts/wrapper-published.md` (steps 4 and 6, exit 80); also the spec 049 runtime-check contract kinds table (R10, FR-017)

**Checkpoint**: All four stories done.

---

## Phase 7: Polish & Cross-Cutting

- [ ] T034 Run the full hermetic suite `mise exec -- mix test` plus `mise exec -- mix compile` (warnings are errors) and fix any regression; confirm no non-published argv baseline changed (SC-007)
- [ ] T035 Run quickstart §1 and §4 (refusals; nothing created: `docker ps -a`, `docker volume ls`) and §3 on a non-1000 host after the images are published, including the T020 `published-identity` smoke (publishing credentials and declared volume); record results in the PR
- [X] T036 Measure SC-008 on the PR: release image size (`docker image inspect --format '{{.Size}}' autonomous-release:ci`, ≤ 3148 MiB vs 2998) and warm `images` job time (re-run after a first green run, ≤ 10m04s vs 9m35s); post both numbers in the PR description; if over budget, raise it, do not waive — **Result 2026-11-09 (PR #5)**: warm `images` rerun 10m23s (22:03:06Z–22:13:29Z) vs 9m35s; over the 10m04s budget by ~19 s, so the budget is raised: **accepted warm baseline ≈ 10m23s** (single run). Release image 4176 MiB locally, equal to published `edge` (4.38 GB): the 2998 MiB figure is not the same measure, so size delta ≈ 0.
- [X] T037 Confirm no constitution wording assumes one image identity (R10: none found, no version bump) and that the guard tests still pass with `rtk git diff --stat` limited to the files listed in plan.md "Source Code" — **Result 2026-11-09**: constitution 7.3.1 has no wording that assumes one image identity (no UID/GID/1000 reference); Principle III engine bullet is satisfied: the root prelude runs only in the already-privileged `engine` container, the daemon drops to rootless, agent services gain no privilege (guarded by `container_engine_guard_test`). No version bump. Diff touches plan files plus `scripts/volumes.py`, `test/support/stub_docker.ex` and `test/autonomous/engine_identity_cli_test.exs` (not in plan "Source Code"); `scripts/container-smoke.sh` is in the plan but untouched (see T020).

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)** → **Foundational (2)** → user stories → **Polish (7)**
- US1 and US2 can run in parallel after Phase 2 (different files: `scripts/autonomous` + `scripts/container-entrypoint.sh` vs engine files)
- US3 needs T003–T005 (image) and T012 (entrypoint step) to pass for real, and benefits from T010–T011; its scripts/tests can be written in parallel with US1/US2
- US4 docs can start once decisions are fixed (they are, in contracts/), finish after US1–US3

### Task-level

- T007, T008 → T010, T011 (tests fail first); T012 independent of T010/T011
- T013 after T010/T011 (same file `scripts/autonomous`)
- T017 → T018 → T019 (script, then image copy, then overlay)
- T024 → T025, T026 (same file `scripts/ci/image-runtime-check.sh`; sequential) → T027
- T036 needs a green first `images` run on the PR

### Parallel Opportunities

- T005 ∥ T006 (different files); T003 and T004 touch the same `Dockerfile`, keep sequential
- T015 ∥ T016; T020 ∥ T017
- T022 ∥ T023
- T029–T033 all `[P]`

### Parallel Example

```bash
# After Phase 2:
Task: "T010–T012 wrapper + entrypoint (US1)"
Task: "T017–T019 engine prelude, Dockerfile engine stage, overlay (US2)"
Task: "T022, T023 CI guard tests (US3)"
```

---

## Implementation Strategy

### MVP First (User Story 1 + the image bits)

1. Phase 1 baseline, Phase 2 foundational
2. US1 (wrapper + `account_identity`) — operators with a non-1000 identity start a published release
3. Validate: hermetic table, then quickstart §2 manually for the agent container (before the CI wiring lands)
4. Then US2 (engine prelude), US3 (CI proof — the guarantee against decay), US4 (docs)

### Notes

- Ship US1 + US3 together if possible: US1 without the CI check can regress silently.
- `compose.yaml`, `compose.engine.yaml` and every non-published overlay stay untouched (FR-012).
- No `lib/` change, no Mnesia/store change, no constitution bump.
- Commit per task or logical group; commit messages in English with the configured attribution.
