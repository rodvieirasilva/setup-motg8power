# telegram-mcp prebuilt wheels

The Android arm64 wheels that `uv sync` would otherwise compile from source
for `telegram-mcp`: cryptography, pydantic-core, rpds-py, pillow, cffi, pyyaml,
maturin (plus a few pure-Python ones). Built on the Moto G8 Power with
`ANDROID_API_LEVEL=30`, CPython 3.13, bionic - a cold build takes hours there.

Restore instead of compiling:

```sh
cd /data/adb/telegram-mcp
HOME=$PWD uv sync --python $PREFIX/bin/python3 \
  --find-links /path/to/setup-motog8power/artifacts/telegram-mcp/wheels
```

They are tied to CPython 3.13, aarch64 Android and API 30: useful for this
phone (or its replacement), not for a desktop. Refresh them by copying the
`*.whl` files out of the phone's uv cache (`~/.cache/uv` under the service
HOME) after a successful build.
