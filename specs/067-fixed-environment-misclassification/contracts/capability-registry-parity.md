# Contract: capability registry parity

Covers FR-006 (single source, no drifting copy).

## 1. `scripts/capabilities.py registry`

New read-only subcommand, stdlib, runs under `python3 -I`, reads no recipe script, no argument:

```json
{"android":{"path_suffix":"/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator","variables":[["ANDROID_HOME","/opt/android"],["ANDROID_SDK_ROOT","/opt/android"],["ANDROID_AVD_HOME","/opt/android/avd"]]},
 "desktop":{"path_suffix":null,"variables":[]},
 "docker":{"path_suffix":null,"variables":[]},
 "web":{"path_suffix":null,"variables":[["PLAYWRIGHT_BROWSERS_PATH","/opt/ms-playwright"],["PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD","1"],["NODE_PATH","/usr/lib/node_modules"]]}}
```

`sort_keys=True`, variables in registry order, exit 0. The existing `variables` subcommand is unchanged.

## 2. `capability_registry_parity_test` (default suite, hermetic)

- Runs `python3 -I scripts/capabilities.py registry`, decodes, and asserts equality with
  `Autonomous.Capability.all/0` projected to the same shape (names, variables in order, `path_suffix`
  joined with `:`).
- Asserts `Capability.all/0` names equal `capabilities.py` `NAMES` order (`web desktop android docker`).
- Invokes Python the way `harness_catalog_parity_test` does (`System.cmd("python3", ["-I", …])`,
  no skip): the suite already requires `python3` on the test host.
- Adding a recipe or changing a variable in the registry without updating `Autonomous.Capability`
  fails this test.
