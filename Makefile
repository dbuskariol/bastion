# Standardized local dev entrypoint for dbuskariol macOS apps.

APP_NAME  ?= Bastion
SCHEME    ?= $(APP_NAME)
XCODEPROJ ?= $(APP_NAME).xcodeproj
DERIVED   := $(HOME)/Library/Developer/Xcode/DerivedData/$(APP_NAME)
ARCH      := $(shell uname -m)
PREFIX    ?= /usr/local

.PHONY: generate build test run verify clean icon install uninstall status doctor

generate:
	@if [ -f project.yml ]; then xcodegen generate --spec project.yml; fi

build: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Debug" \
	  build

test: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Test" \
	  CODE_SIGNING_ALLOWED=NO \
	  test

run: build
	open "$(DERIVED)/Debug/Build/Products/Debug/$(APP_NAME).app"

verify: test
	git diff --check
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Release \
	  -derivedDataPath "$(DERIVED)/ReleaseVerify" \
	  ARCHS="arm64 x86_64" \
	  ONLY_ACTIVE_ARCH=NO \
	  CODE_SIGNING_ALLOWED=NO \
	  CODE_SIGNING_REQUIRED=NO \
	  CODE_SIGN_IDENTITY="" \
	  build

clean:
	rm -rf "$(DERIVED)" dist .build App/AppIcon.icns App/AppIcon.iconset

# ---- Bastion-specific dev & CLI helpers -------------------------------------

icon:
	swift Scripts/make_app_icon.swift

# Symlink the built CLI into $(PREFIX)/bin/bastion (override PREFIX=$$HOME/.local for user install).
install: build
	install -d "$(PREFIX)/bin"
	ln -sf "$(DERIVED)/Debug/Build/Products/Debug/$(APP_NAME).app/Contents/Resources/bastion" "$(PREFIX)/bin/bastion"

uninstall:
	rm -f "$(PREFIX)/bin/bastion"

status:
	swift run bastion status

doctor:
	swift run bastion config doctor
