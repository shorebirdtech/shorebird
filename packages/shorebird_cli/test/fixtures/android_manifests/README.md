# Android manifests

`source.xml` compiled by `aapt2 link` (build-tools 36.0.0, android-36):

- `binary_<versionName>+<versionCode>.xml`: the binary XML an .apk holds.
- `proto_<versionName>+<versionCode>.pb`: the protobuf an .aab holds
  (`--proto-format`).

```sh
aapt2 link --manifest source.xml -I android.jar --version-code 42 \
  --version-name 1.2.3 -o app.apk [--proto-format]
unzip -p app.apk AndroidManifest.xml
```
