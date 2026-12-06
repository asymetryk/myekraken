.PHONY: generate build test
XCODEPROJ := MyEkraken.xcodeproj
SCHEME := MyEkraken

require-xcode:
	@command -v xcodebuild >/dev/null || (echo 'Install Xcode command-line tools: xcode-select --install' >&2; exit 1)

require-xcodegen:
	@command -v xcodegen >/dev/null || (echo 'Install XcodeGen: brew install xcodegen' >&2; exit 1)

generate: require-xcodegen
	xcodegen generate

build: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build

test: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
