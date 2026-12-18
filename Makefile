.DEFAULT_GOAL := app
ifneq ($(shell uname -s),Darwin)
$(error TurboFire requires macOS)
endif

GO_PLATFORM := GOOS=darwin CGO_ENABLED=1
ifeq ($(shell uname -m),arm64)
GO_PLATFORM += GOARCH=arm64
else
GO_PLATFORM += GOARCH=amd64
endif
GO_LINK := -ldflags=-linkmode=external

include ios/Versions.xcconfig

XCODE := xcodebuild -quiet -project ios/TurboFire.xcodeproj -configuration Release -derivedDataPath build/apple CODE_SIGNING_ALLOWED=NO
PRODUCTS := build/apple/Build/Products
MAC_APP := build/TurboFire.app
MAC_ZIP := build/TurboFire-macOS-$(MACOS_VERSION).app.zip
IPA := build/TurboFire-iOS-$(IOS_VERSION)-unsigned.ipa

.PHONY: app check-app ipa release web-app check-web clean
app:
	$(XCODE) -scheme TurboFireMac -destination 'generic/platform=macOS,variant=Mac Catalyst' MACOS_VERSION=$(MACOS_VERSION) MACOS_BUILD=$(MACOS_BUILD)
	mkdir -p $(MAC_APP)
	rsync -a --delete $(PRODUCTS)/Release-maccatalyst/TurboFire.app/ $(MAC_APP)/
	codesign --force --sign - $(MAC_APP)

check-app: app
	codesign --verify --deep --strict $(MAC_APP)
	test -x $(MAC_APP)/Contents/MacOS/TurboFire
	test "$$(plutil -extract CFBundleShortVersionString raw $(MAC_APP)/Contents/Info.plist)" = "$(MACOS_VERSION)"

ipa:
	$(XCODE) -scheme TurboFire -destination 'generic/platform=iOS' IOS_VERSION=$(IOS_VERSION) IOS_BUILD=$(IOS_BUILD)
	mkdir -p build/ios-package/Payload/TurboFire.app
	rsync -a --delete $(PRODUCTS)/Release-iphoneos/TurboFire.app/ build/ios-package/Payload/TurboFire.app/
	test "$$(plutil -extract CFBundleShortVersionString raw build/ios-package/Payload/TurboFire.app/Info.plist)" = "$(IOS_VERSION)"
	test -z "$$(find build/ios-package/Payload -iname '*.mobileprovision' -o -iname '*.p12' -o -iname '*.p8' -o -name _CodeSignature)"
	ditto -c -k --norsrc --keepParent build/ios-package/Payload $(IPA)
	unzip -tq $(IPA)

release: check-app ipa
	ditto -c -k --norsrc --keepParent $(MAC_APP) $(MAC_ZIP)
	unzip -tq $(MAC_ZIP)

web-app:
	$(MAKE) -C solver worker
	npm --prefix web ci --no-audit --no-fund
	npm --prefix web run build
	cp launcher/server.go build/server.go
	cd build && $(GO_PLATFORM) go build -trimpath $(GO_LINK) -o turbofire server.go

check-web: web-app
	cp launcher/server_test.go build/server_test.go
	cd build && $(GO_PLATFORM) go test $(GO_LINK) server.go server_test.go

clean:
	rm -rf build
