# TinyASR

Telegram's speech recognizer, copied from
[dkaraush/tinyasr](https://github.com/dkaraush/tinyasr) at `c2e03f2`
(Apache 2.0, see LICENSE). Changes from upstream:

- `src/absorb.rs`: the calls the app makes, run on the phone's fast cores
- `Cargo.toml`: built as a shared library, C API on by default
- `src/lib.rs`, `src/lid/mod.rs`: the lines that let `absorb.rs` in

Built for Android by `scripts/build-tinyasr`. Models are downloaded by the app
(`lib/services/tinyasr_engine.dart`), not shipped.
