# SPDX-License-Identifier: MPL-2.0
.PHONY: project build test icon archive upload distribute status tip-products cloudkit-schema beta-info listing feedback clean

# App Store Connect API key (git-ignored): ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, EXTERNAL
-include Config/AppStoreConnect.local.mk

ARCHIVE_DIR := .build/archives
BUNDLE_ID := digital.wltr.talareno
LISTING_VERSION ?= 1.0
EXTERNAL ?= 0

## Regenerates Talareno.xcodeproj from project.yml
project:
	xcodegen generate

## Builds both platforms without signing (quick check)
build: project
	xcodebuild -project Talareno.xcodeproj -scheme Talareno -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build -quiet
	xcodebuild -project Talareno.xcodeproj -scheme Talareno -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build -quiet

## Runs the logic tests
test:
	cd ../../Packages/Core && swift test

## Redraws the app icon
icon:
	swift scripts/make-icon.swift Resources/Assets.xcassets/AppIcon.appiconset

## Archives iOS and macOS with the team signed in to Xcode (registers App IDs/capabilities automatically)
archive: project
	rm -rf $(ARCHIVE_DIR) && mkdir -p $(ARCHIVE_DIR)
	date -u +%Y-%m-%dT%H:%M:%SZ > $(ARCHIVE_DIR)/started
	xcodebuild archive -project Talareno.xcodeproj -scheme Talareno -configuration Release \
		-destination 'generic/platform=iOS' -archivePath $(ARCHIVE_DIR)/Talareno-iOS.xcarchive -allowProvisioningUpdates
	xcodebuild archive -project Talareno.xcodeproj -scheme Talareno -configuration Release \
		-destination 'generic/platform=macOS' -archivePath $(ARCHIVE_DIR)/Talareno-macOS.xcarchive -allowProvisioningUpdates

## Uploads both archives to App Store Connect (TestFlight). Never submits for App Review.
upload: archive
	xcodebuild -exportArchive -archivePath $(ARCHIVE_DIR)/Talareno-iOS.xcarchive \
		-exportOptionsPlist Config/ExportOptions-AppStore.plist -exportPath $(ARCHIVE_DIR)/export-iOS -allowProvisioningUpdates
	xcodebuild -exportArchive -archivePath $(ARCHIVE_DIR)/Talareno-macOS.xcarchive \
		-exportOptionsPlist Config/ExportOptions-AppStore.plist -exportPath $(ARCHIVE_DIR)/export-macOS -allowProvisioningUpdates
	@echo "upload: iOS and macOS builds sent to App Store Connect"
	SINCE=$$(cat $(ARCHIVE_DIR)/started) $(MAKE) --no-print-directory distribute

## Waits for processing and hands the builds to TestFlight (internal testers; external groups if EXTERNAL=1)
distribute:
	@test -n "$(ASC_KEY_ID)" || { echo "distribute: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	@PLATFORMS=IOS,MAC_OS EXTERNAL=$(EXTERNAL) swift scripts/testflight-distribute.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) $(ASC_KEY_PATH) $(BUNDLE_ID) docs/AppStore/testflight.md

## Shows the app's builds in App Store Connect
status:
	@test -n "$(ASC_KEY_ID)" || { echo "status: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	@swift scripts/appstore-status.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) $(ASC_KEY_PATH) $(BUNDLE_ID)

clean:
	rm -rf .build Talareno.xcodeproj

## Creates the tip in-app purchases in App Store Connect (idempotent)
tip-products:
	@test -n "$(ASC_KEY_ID)" || { echo "tip-products: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	@swift scripts/create-tip-products.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) $(ASC_KEY_PATH) $(BUNDLE_ID)

## Imports the CloudKit schema into the Development environment (needs `xcrun cktool save-token --type management`).
## Afterwards deploy it to Production in the CloudKit Console – TestFlight and App Store builds use Production.
cloudkit-schema:
	xcrun cktool validate-schema --team-id 7G26R64955 --container-id iCloud.digital.wltr.talareno --environment development --file Config/CloudKitSchema.ckdb
	xcrun cktool import-schema --team-id 7G26R64955 --container-id iCloud.digital.wltr.talareno --environment development --file Config/CloudKitSchema.ckdb

## TestFlight test information (description, feedback email, privacy policy), Beta App Review contact and notes,
## external group. REVIEW_CONTACT="First|Last|+49…|mail" (or in Config/AppStoreConnect.local.mk).
## Newest TestFlight feedback (screenshots and crashes); crash logs land in .build/feedback.
feedback:
	@test -n "$(ASC_KEY_ID)" || { echo "feedback: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	swift scripts/testflight-feedback.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) $(ASC_KEY_PATH) $(BUNDLE_ID) $(or $(COUNT),10)

beta-info:
	@test -n "$(ASC_KEY_ID)" || { echo "beta-info: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	REVIEW_CONTACT="$(REVIEW_CONTACT)" swift scripts/testflight-app-info.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) $(ASC_KEY_PATH) $(BUNDLE_ID) \
		docs/AppStore/testflight-description.md moritz@wltr.digital

## Fills the App Store listing (texts, categories, age rating, review notes) from docs/AppStore. Never submits.
listing:
	@test -n "$(ASC_KEY_ID)" || { echo "listing: no API key (Config/AppStoreConnect.local.mk)"; exit 1; }
	VERSION=$(LISTING_VERSION) REVIEW_CONTACT="$(REVIEW_CONTACT)" swift scripts/appstore-metadata.swift $(ASC_KEY_ID) $(ASC_ISSUER_ID) \
		$(ASC_KEY_PATH) $(BUNDLE_ID) docs/AppStore
