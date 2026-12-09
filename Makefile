.PHONY: generate clean build test
XCODEPROJ := MyeKraken.xcodeproj
SCHEME := MyeKraken

require-xcode:
	@command -v xcodebuild >/dev/null || (echo 'Install Xcode command-line tools: xcode-select --install' >&2; exit 1)

require-xcodegen:
	@command -v xcodegen >/dev/null || (echo 'Install XcodeGen: brew install xcodegen' >&2; exit 1)

generate: require-xcodegen
	xcodegen generate

clean: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -configuration Debug -destination 'platform=macOS' clean

build: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -configuration Debug -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO 'OTHER_CODE_SIGN_FLAGS=-r=designated\ =>\ identifier\ "com.myekraken.MyeKraken"' build

test: require-xcode
	@test -d $(XCODEPROJ) || (echo 'Missing $(XCODEPROJ); run make generate' >&2; exit 1)
	xcodebuild -project $(XCODEPROJ) -scheme $(SCHEME) -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO test
