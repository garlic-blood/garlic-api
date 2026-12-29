# garlic-api

Read [README.md](README.md) first, then [docs/guide.md](docs/guide.md) for the package you're changing. Blood's own rules apply: read Blood's skill (`skills/blood/SKILL.md` in https://github.com/anomalyco/blood) before writing Blood.

## Layout

- `pkg/<name>` is the package `garlic.<name>`. Packages depend only on each other and on Blood's packages.
- `examples/` are complete apps with tests; `examples/todo_api` uses nearly every package, so check it after changing a public API.
- `bench/` compares `examples/todo_api` with ASP.NET Core; `docs/benchmarks.md` holds the results.

## Rules

- Write `pub` or `priv` on every item. Wire services with layers and `provide`, never globals.
- New rules fail closed: an endpoint without `public: true` needs a signed-in caller, and a configuration error stops the server before it accepts a connection, with an error that starts with `configuration:`.
- Keep `docs/guide.md`'s .NET mapping table in step with a public API change.

## Checks

Run all three before you finish; CI runs the same:

```sh
blood check
blood lint garlic.<name> ...   # every package you touched
blood test
```
