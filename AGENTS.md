# Working in this repository

Instructions for coding agents (and people) changing Sampler X.

## Layout

- `sampler_x/` is the pure-Dart package published on pub.dev. It must stay
  free of Flutter and platform-specific imports in `lib/sampler_x.dart`, so
  it runs on web (JS and Wasm), Android, iOS, desktop and the Dart VM. Only
  `lib/sampler_x_io.dart` may touch files, through conditional imports.
- `sampler_x_demo/` is the example Flutter app. Its samples in
  `assets/samples/` are CC0 (Versilian Community Sample Library); add only
  samples whose licence allows public redistribution, and list their source
  in `assets/samples/README.md`.
- `/assets/` at the root is ignored by git: it may hold private recordings
  and must never be committed or used for tests or fixtures.

## Checks

```bash
cd sampler_x
dart format lib bin test tool example
dart analyze
dart test                     # VM; also: dart test -p chrome, --compiler dart2wasm
dart pub publish --dry-run    # must report no warnings besides a dirty git tree

cd ../sampler_x_demo
flutter analyze
# web self tests: flutter build web, serve build/web, open /?selftest=1
```

## Documentation must match the code before every push

Whenever functionality changes, check the documentation and update it to
match. Do this right before pushing to the repository, not after each
change. Check all of these:

- `sampler_x/README.md` (features, snippets) and the root `README.md`
- `sampler_x/doc/AGENT_GUIDE.md` (the contract agents follow)
- `sampler_x/example/sampler_x_example.dart`
- the example app (`sampler_x_demo/`, its README and self tests)
- `sampler_x/CHANGELOG.md` and the version in `sampler_x/pubspec.yaml`
- dartdoc comments on changed public API, `SPEC.md` and `PLAN.md`

Every snippet in the READMEs and the guide must compile against the current
API.

## Publishing

Publishing to pub.dev (`dart pub publish`) is done by the owner. Prepare the
release (version, changelog, dry run) but do not publish unless asked.
