.PHONY: check fmt test build build-release build-linux-amd64 build-linux-arm64 clean

check:
	cargo fmt --check
	cargo clippy --all-targets -- -D warnings

fmt:
	cargo fmt

test:
	cargo test

build:
	cargo build

build-release:
	cargo build --release

# Requires cargo-zigbuild and musl targets:
#   rustup target add x86_64-unknown-linux-musl aarch64-unknown-linux-musl
#   cargo install cargo-zigbuild
build-linux-amd64:
	cargo zigbuild --release --target x86_64-unknown-linux-musl

build-linux-arm64:
	cargo zigbuild --release --target aarch64-unknown-linux-musl

clean:
	cargo clean
