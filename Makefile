.PHONY: bootstrap project test build ipa clean

SCHEME      := Rubidium
SIMULATOR   := platform=iOS Simulator,name=iPhone 15

## Fetch dependencies and generate the Xcode project.
bootstrap:
	./bootstrap.sh

## Regenerate the project after editing project.yml.
project:
	xcodegen generate

## Run the bridge tests. Start here after a fresh build.
test:
	xcodebuild test -scheme $(SCHEME) -destination '$(SIMULATOR)' | xcpretty || \
	xcodebuild test -scheme $(SCHEME) -destination '$(SIMULATOR)'

## Build for a connected device.
build:
	xcodebuild build -scheme $(SCHEME) -destination 'generic/platform=iOS'

## Build an unsigned IPA into build/release.
ipa:
	Tools/build-ipa.sh

clean:
	rm -rf build DerivedData Rubidium.xcodeproj
