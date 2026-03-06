APP_NAME = SunDial
BUILD_DIR = build
APP_BUNDLE = $(BUILD_DIR)/$(APP_NAME).app

.PHONY: all clean install

all: $(APP_BUNDLE)

$(APP_BUNDLE): Sources/main.swift Info.plist
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	@mkdir -p "$(APP_BUNDLE)/Contents/Resources"
	swiftc Sources/main.swift \
		-o "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)" \
		-target arm64-apple-macosx14.0 \
		-framework Cocoa \
		-framework SwiftUI
	@cp Info.plist "$(APP_BUNDLE)/Contents/"
	@codesign --force --sign - "$(APP_BUNDLE)"
	@echo "Built $(APP_BUNDLE)"

install: $(APP_BUNDLE)
	@cp -R "$(APP_BUNDLE)" /Applications/
	@echo "Installed to /Applications/$(APP_NAME).app"

clean:
	@rm -rf $(BUILD_DIR)
