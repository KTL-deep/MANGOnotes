# Upstream TinyASR

Source: https://github.com/dkaraush/tinyasr/tree/39021c5372df3d311c9968583c60331e03ab097b
Revision: 39021c5372df3d311c9968583c60331e03ab097b
License: GPL-3.0-or-later. All original source, headers, README and GPL text
are included; the only local change is the additional cdylib crate type in
Cargo.toml, to expose the upstream C ABI through the native host.
No model weights are vendored. See docs/tinyasr.md for exact model downloads,
hashes, upstream training/checkpoint source and the Android distribution gate.
