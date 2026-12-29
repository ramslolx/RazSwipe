set -euo pipefail
app=Payload/RazSwipe.app
mkdir -p "$app"
plutil -lint Info.plist
cp Info.plist "$app/"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -sdk "$sdk" -target arm64-apple-ios16.0 -O RazSwipe.swift -o "$app/RazSwipe"
codesign --force --sign - "$app"
codesign --verify "$app"
zip -qr RazSwipe.ipa Payload
unzip -t RazSwipe.ipa
