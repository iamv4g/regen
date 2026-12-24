# flutter_reload

`flutter run` through regen's compiler starter, as `regen init` sets it up,
on the headless flutter-tester device. `tool/reload_test.py` starts the
app with no generated part on disk, then adds a field to `User` three
times and hot reloads; each time the regenerated `toJson()` must include
it.

```sh
flutter pub get
python3 tool/reload_test.py
```

Delete `.dart_tool/regen` first to start from a fresh clone, where the
generator runner is compiled on the first start.
