set -euo pipefail
app=Payload/RazSwipe.app
mkdir -p "$app"
plutil -lint Info.plist
cp Info.plist "$app/"
swift Icon.swift
icons=Assets.xcassets/AppIcon.appiconset
mkdir -p "$icons"
cp RS.png RS-dark.png "$icons/"
echo '{"info":{"author":"xcode","version":1}}' > Assets.xcassets/Contents.json
cat > "$icons/Contents.json" <<'JSON'
{"images":[
{"filename":"RS.png","idiom":"universal","platform":"ios","size":"1024x1024"},
{"filename":"RS-dark.png","idiom":"universal","platform":"ios","size":"1024x1024","appearances":[{"appearance":"luminosity","value":"dark"}]}
],"info":{"author":"xcode","version":1}}
JSON
xcrun actool Assets.xcassets --compile "$app" --app-icon AppIcon --platform iphoneos --minimum-deployment-target 16.0 --target-device iphone --output-partial-info-plist "$PWD/icons.plist" --warnings --errors
/usr/libexec/PlistBuddy -c "Merge icons.plist" "$app/Info.plist"
test -s "$app/Assets.car"
plutil -convert xml1 "$app/Info.plist"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -sdk "$sdk" -target arm64-apple-ios16.0 -O RazSwipe.swift -o "$app/RazSwipe"
codesign --force --sign - "$app"
codesign --verify "$app"
zip -qr RazSwipe.ipa Payload
unzip -t RazSwipe.ipa
