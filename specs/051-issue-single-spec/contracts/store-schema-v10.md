# Contract: Store schema v10

- `Migrations.current_version/0` → `10`.
- `Migrations.all/0` gains `{10, "append speckit_feature_run.issue", &add_issue/0}`.
- `@feature_run_v10_attributes = @feature_run_v9_attributes ++ [:issue]`; migration 9 keeps its own
  pinned v9 list (the 047 lesson: never read the current schema inside an old migration).
- `add_issue/0`: `transform_table(:speckit_feature_run, &Tuple.insert_at(&1, tuple_size(&1), nil),
  @feature_run_v10_attributes)`.
- `Schema` / `Records.FeatureRun`: `issue: map() | nil`, last attribute.
- Boot: a v9 store upgrades to v10 at startup; a store newer than 10 still fails loud
  (`{:schema_version_ahead, v, 10}`).
- No row dropped, no field moved.

## Record value

`nil` or `%{number: pos_integer(), url: binary(), title: binary(), default_branch: binary()}`.

## Export

Feature document gains `"issue": {"number", "url", "title", "default_branch"}` only when non-nil.

## Tests

- v9 fixture rows migrate to v10 with `issue: nil`; `Query.run/1` and `Recovery.to_feature/1` return
  `issue: nil`.
- A v10 write/read round trip keeps all four fields.
- `Query.issue_features/2` returns only rows of the given repository and number, inside a read
  transaction.
