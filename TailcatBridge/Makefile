GO ?= go
BUILD := build
SCRIPT := $(abspath script)
XCFRAMEWORK := CTailcatBridge.xcframework
TAGS := $(shell cat build-tags.txt)

export CGO_ENABLED = 1

.PHONY: all ios ios-sim xcframework clean

all: xcframework

$(BUILD):
	mkdir -p $(BUILD)

ios: $(BUILD)
	chmod +x $(SCRIPT)/*.sh
	GOOS=ios GOARCH=arm64 CC=$(SCRIPT)/clangwrap-ios.sh \
		$(GO) build -buildmode=c-archive -tags "ios,$(TAGS)" -ldflags "-s -w" \
		-o $(BUILD)/libtailcatbridge_ios.a .

ios-sim: $(BUILD)
	chmod +x $(SCRIPT)/*.sh
	GOOS=ios GOARCH=arm64 CC=$(SCRIPT)/clangwrap-ios-sim.sh \
		$(GO) build -buildmode=c-archive -tags "ios,$(TAGS)" -ldflags "-s -w" \
		-o $(BUILD)/libtailcatbridge_iossim.a .

xcframework: ios ios-sim
	mkdir -p $(BUILD)/include
	cp $(BUILD)/libtailcatbridge_ios.h $(BUILD)/include/libtailcatbridge.h
	cp module.modulemap $(BUILD)/include/module.modulemap
	rm -rf $(XCFRAMEWORK)
	xcodebuild -create-xcframework \
		-library $(BUILD)/libtailcatbridge_ios.a -headers $(BUILD)/include \
		-library $(BUILD)/libtailcatbridge_iossim.a -headers $(BUILD)/include \
		-output $(XCFRAMEWORK)

clean:
	rm -rf $(BUILD) $(XCFRAMEWORK)
