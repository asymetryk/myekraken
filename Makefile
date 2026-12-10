.PHONY: build test audit run clean bundle swift-generate swift-clean swift-build swift-test

XCODEPROJ := MyeKraken.xcodeproj
SCHEME := MyeKraken
CARGO := $(shell command -v cargo || echo /opt/homebrew/bin/cargo)

require-cargo:
	@test -x "$(CARGO)" || (echo 'Install Rust via rustup or Homebrew: brew install rust' >&2; exit 1)

require-xcode:
	@command -v xcodebuild >/dev/null || (echo 'Install Xcode command-line tools: xcode-select --install' >&2; exit 1)

require-xcodegen:
	@command -v xcodegen >/dev/null || (echo 'Install XcodeGen: brew install xcodegen' >&2; exit 1)

# --- Rust + wgpu + egui cross-platform targets (default on rust-wgpu branch) ---

build: require-cargo
	@if [ "$$(uname -s)" = "Darwin" ]; then \
		./Scripts/bundle-macos-rust.sh; \
	else \
		"$(CARGO)" build --release --locked -p myekraken-app; \
	fi

bundle: require-cargo
	./Scripts/bundle-macos-rust.sh

test: require-cargo
	"$(CARGO)" test --workspace --locked

audit: require-cargo
	python3 ./Scripts/audit-crates.py
	@if command -v cargo-audit >/dev/null 2>&1; then \
		"$(CARGO)" audit; \
	else \
		echo "Note: cargo-audit not installed (install with: cargo install cargo-audit --locked)"; \
	fi
	@if command -v cargo-deny >/dev/null 2>&1; then \
		"$(CARGO)" deny check; \
	else \
		echo "Note: cargo-deny not installed (install with: cargo install cargo-deny --locked)"; \
	fi

run: build
	@if [ "$$(uname -s)" = "Darwin" ]; then \
		open build/MyeKraken.app; \
	else \
		./target/release/myekraken; \
	fi

clean: require-cargo
	"$(CARGO)" clean
	rm -rf build/MyeKraken.app

# --- Legacy native Swift/Metal macOS targets ---

swift-generate: require-xcodegen
	xcodegen generate

swift-clean: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make swift-generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -configuration Debug -destination 'platform=macOS' clean

swift-build: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make swift-generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -configuration Debug -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO 'OTHER_CODE_SIGN_FLAGS=-r=designated\ =>\ identifier\ "com.myekraken.MyeKraken"' build

swift-test: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make swift-generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO test
