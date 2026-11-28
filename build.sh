#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DERIVED_DIR="$BUILD_DIR/DerivedData"
APP_BUNDLE="$BUILD_DIR/Nevikey.app"
DMG_STAGING="$BUILD_DIR/dmg_staging"
RW_DMG="$BUILD_DIR/Nevikey-rw.dmg"
DMG_PATH="$ROOT_DIR/Nevikey.dmg"

if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"

    if [ ! -d "$ROOT_DIR/Nevikey.xcodeproj" ] || [ "$ROOT_DIR/project.yml" -nt "$ROOT_DIR/Nevikey.xcodeproj/project.pbxproj" ]; then
        if command -v xcodegen >/dev/null 2>&1; then
            echo "==> Generating Nevikey.xcodeproj via XcodeGen..."
            (cd "$ROOT_DIR" && xcodegen generate)
        elif [ ! -d "$ROOT_DIR/Nevikey.xcodeproj" ]; then
            echo "ERROR: Missing $ROOT_DIR/Nevikey.xcodeproj and 'xcodegen' was not found in PATH." >&2
            exit 1
        fi
    fi

    echo "==> Building Nevikey (Release)..."
    xcodebuild \
        -project "$ROOT_DIR/Nevikey.xcodeproj" \
        -scheme Nevikey \
        -configuration Release \
        -derivedDataPath "$DERIVED_DIR" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGN_IDENTITY="" \
        clean build

    BUILT_APP="$DERIVED_DIR/Build/Products/Release/Nevikey.app"
    if [ ! -d "$BUILT_APP" ]; then
        echo "ERROR: Missing Release app at $BUILT_APP" >&2
        exit 1
    fi

    rm -rf "$APP_BUNDLE"
    ditto "$BUILT_APP" "$APP_BUNDLE"
else
    echo "==> Xcode.app not found; building Nevikey (Release) with Command Line Tools..."
    if [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk" ]; then
        CLT_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
    else
        CLT_SDK="$(xcrun --sdk macosx --show-sdk-path)"
    fi
    if [ ! -d "$CLT_SDK" ]; then
        echo "ERROR: Missing macOS SDK at $CLT_SDK" >&2
        exit 1
    fi

    OBJ_DIR="$BUILD_DIR/clt_objs"
    rm -rf "$OBJ_DIR" "$APP_BUNDLE"
    mkdir -p "$OBJ_DIR" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

    CLT_COMMON_FLAGS=(
        -std=c++17
        -stdlib=libc++
        -Os
        -DNDEBUG
        -DNS_BLOCK_ASSERTIONS=1
        -target arm64-apple-macos26.0
        -isysroot "$CLT_SDK"
        "-I$ROOT_DIR/Engine"
        "-I$ROOT_DIR/Engine/platforms"
        "-I$ROOT_DIR/App/Core"
    )

    for cpp_src in \
        "$ROOT_DIR/Engine/Engine.cpp" \
        "$ROOT_DIR/Engine/Vietnamese.cpp" \
        "$ROOT_DIR/Engine/SmartSwitchKey.cpp"
    do
        obj_name="$(basename "${cpp_src%.cpp}").o"
        xcrun clang++ "${CLT_COMMON_FLAGS[@]}" -c "$cpp_src" -o "$OBJ_DIR/$obj_name"
    done

    for mm_src in \
        "$ROOT_DIR/App/Core/AppContext.mm" \
        "$ROOT_DIR/App/Core/LayoutCompat.mm" \
        "$ROOT_DIR/App/Core/EventTapCore.mm"
    do
        obj_name="$(basename "${mm_src%.mm}").o"
        xcrun clang++ "${CLT_COMMON_FLAGS[@]}" -ObjC++ -fobjc-arc -fobjc-weak -c "$mm_src" -o "$OBJ_DIR/$obj_name"
    done

    SWIFT_FILES=(
        "$ROOT_DIR/App/NevikeyApp.swift"
        "$ROOT_DIR/App/AppDelegate.swift"
        "$ROOT_DIR"/App/Model/*.swift
        "$ROOT_DIR"/App/Views/*.swift
    )
    xcrun swiftc \
        -O \
        -whole-module-optimization \
        -parse-as-library \
        -swift-version 5 \
        -target arm64-apple-macos26.0 \
        -sdk "$CLT_SDK" \
        -import-objc-header "$ROOT_DIR/App/Core/Nevikey-Bridging-Header.h" \
        -I "$ROOT_DIR/App/Core" \
        -I "$ROOT_DIR/Engine" \
        -I "$ROOT_DIR/Engine/platforms" \
        -module-name Nevikey \
        -c "${SWIFT_FILES[@]}" \
        -o "$OBJ_DIR/NevikeySwift.o"

    xcrun clang++ \
        -target arm64-apple-macos26.0 \
        -isysroot "$CLT_SDK" \
        -Os \
        -stdlib=libc++ \
        -fobjc-arc \
        -fobjc-link-runtime \
        -L/Library/Developer/CommandLineTools/usr/lib/swift/macosx \
        -L/usr/lib/swift \
        -Xlinker -rpath -Xlinker /usr/lib/swift \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        "$OBJ_DIR"/*.o \
        -framework Cocoa \
        -framework Carbon \
        -framework ApplicationServices \
        -framework IOKit \
        -framework ServiceManagement \
        -framework AudioToolbox \
        -o "$APP_BUNDLE/Contents/MacOS/Nevikey"

    rm -rf "$OBJ_DIR"

    python3 - "$ROOT_DIR/App/Info.plist" "$APP_BUNDLE/Contents/Info.plist" "$APP_BUNDLE/Contents/PkgInfo" <<'PY'
import plistlib, sys

src_plist, dst_plist, dst_pkginfo = sys.argv[1], sys.argv[2], sys.argv[3]
subs = {
    "$(EXECUTABLE_NAME)": "Nevikey",
    "$(PRODUCT_BUNDLE_IDENTIFIER)": "thevi.keyneteko",
    "$(PRODUCT_NAME)": "Nevikey",
    "$(MARKETING_VERSION)": "1.0.0",
    "$(CURRENT_PROJECT_VERSION)": "1",
    "$(MACOSX_DEPLOYMENT_TARGET)": "26.0",
}

def replace_strings(obj):
    if isinstance(obj, str):
        for k, v in subs.items():
            obj = obj.replace(k, v)
        return obj
    if isinstance(obj, list):
        return [replace_strings(x) for x in obj]
    if isinstance(obj, dict):
        return {k: replace_strings(v) for k, v in obj.items()}
    return obj

with open(src_plist, "rb") as f:
    plist = replace_strings(plistlib.load(f))

plist["CFBundleIconFile"] = "AppIcon"
plist["CFBundleIconName"] = "AppIcon"
plist["CFBundleSupportedPlatforms"] = ["MacOSX"]

with open(dst_plist, "wb") as f:
    plistlib.dump(plist, f, fmt=plistlib.FMT_XML, sort_keys=True)

with open(dst_pkginfo, "wb") as f:
    f.write(b"APPL????")
PY

    cp "$ROOT_DIR/App/Resources/Sounds/SwitchToEnglish.caf" "$APP_BUNDLE/Contents/Resources/"
    cp "$ROOT_DIR/App/Resources/Sounds/SwitchToVietnamese.caf" "$APP_BUNDLE/Contents/Resources/"

    if /usr/bin/actool --version >/dev/null 2>&1; then
        /usr/bin/actool \
            --output-format human-readable-text \
            --notices --warnings \
            --platform macosx \
            --minimum-deployment-target 26.0 \
            --app-icon AppIcon \
            --output-partial-info-plist "$BUILD_DIR/assetcatalog_info.plist" \
            --compile "$APP_BUNDLE/Contents/Resources" \
            "$ROOT_DIR/App/Resources/Assets.xcassets"
        rm -f "$BUILD_DIR/assetcatalog_info.plist"
    else
        for res_cache in \
            "$DERIVED_DIR/Build/Intermediates.noindex/Nevikey.build/Release/Nevikey.build/assetcatalog_output/thinned" \
            "$DERIVED_DIR/Build/Products/Release/Nevikey.app/Contents/Resources" \
            "/Applications/Nevikey.app/Contents/Resources"
        do
            if [ -f "$res_cache/Assets.car" ] && [ -f "$res_cache/AppIcon.icns" ]; then
                cp "$res_cache/Assets.car" "$APP_BUNDLE/Contents/Resources/"
                cp "$res_cache/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
                break
            fi
        done
    fi

    if [ ! -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ] && [ -d "$ROOT_DIR/App/Resources/Assets.xcassets/AppIcon.appiconset" ]; then
        ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
        SRC_1024="$ROOT_DIR/App/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
        rm -rf "$ICONSET_DIR"
        mkdir -p "$ICONSET_DIR"
        if [ -f "$SRC_1024" ]; then
            for entry in \
                "icon_16x16.png:16" \
                "icon_16x16@2x.png:32" \
                "icon_32x32.png:32" \
                "icon_32x32@2x.png:64" \
                "icon_128x128.png:128" \
                "icon_128x128@2x.png:256" \
                "icon_256x256.png:256" \
                "icon_256x256@2x.png:512" \
                "icon_512x512.png:512" \
                "icon_512x512@2x.png:1024"
            do
                name="${entry%%:*}"
                px="${entry##*:}"
                if [ "$px" -eq 1024 ]; then
                    cp "$SRC_1024" "$ICONSET_DIR/$name"
                else
                    /usr/bin/sips -z "$px" "$px" "$SRC_1024" --out "$ICONSET_DIR/$name" >/dev/null
                fi
            done
        else
            python3 - "$ROOT_DIR/App/Resources/Assets.xcassets/AppIcon.appiconset" "$ICONSET_DIR" <<'PY'
import json, os, shutil, sys
src_dir, dst_dir = sys.argv[1], sys.argv[2]
with open(os.path.join(src_dir, "Contents.json")) as f:
    data = json.load(f)
for img in data.get("images", []):
    fn = img.get("filename")
    sz = img.get("size", "")
    sc = img.get("scale", "1x")
    if not fn or "x" not in sz:
        continue
    dim = sz.split("x")[0]
    suffix = "@2x" if sc == "2x" else ""
    shutil.copy2(os.path.join(src_dir, fn), os.path.join(dst_dir, f"icon_{dim}x{dim}{suffix}.png"))
PY
        fi
        iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
        rm -rf "$ICONSET_DIR"
    fi

    for req_res in AppIcon.icns SwitchToEnglish.caf SwitchToVietnamese.caf; do
        if [ ! -f "$APP_BUNDLE/Contents/Resources/$req_res" ]; then
            echo "ERROR: Missing required resource in $APP_BUNDLE/Contents/Resources/$req_res" >&2
            exit 1
        fi
    done
fi

if [ -z "${CODESIGN_IDENTITY:-}" ]; then
    CODESIGN_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    CODESIGN_IDENTITY="$(printf '%s\n' "$CODESIGN_IDENTITIES" | grep '"Apple Development' | head -n 1 | sed -n 's/.*"\([^"]*\)".*/\1/p' || true)"
    if [ -z "$CODESIGN_IDENTITY" ]; then
        CODESIGN_IDENTITY="-"
    fi
fi

if [ "$CODESIGN_IDENTITY" = "-" ]; then
    echo "==> Note: No Apple Development certificate selected; using ad-hoc signing (-)."
fi
echo "==> Code signing bundle (identity: ${CODESIGN_IDENTITY}, hardened runtime)..."
codesign --force --sign "$CODESIGN_IDENTITY" --options runtime --entitlements "$ROOT_DIR/App/Nevikey.entitlements" "$APP_BUNDLE"

echo "==> Verifying code signature..."
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

echo "==> Detaching any mounted Nevikey disk images..."
python3 - "$DMG_PATH" "$RW_DMG" <<'PY' || true
import plistlib, subprocess, sys
targets = {sys.argv[1], sys.argv[2]}
out = subprocess.check_output(["hdiutil", "info", "-plist"])
info = plistlib.loads(out)
for img in info.get("images", []):
    img_paths = {img.get("image-path"), img.get("image-alias")}
    mps = [ent.get("mount-point") for ent in img.get("system-entities", []) if ent.get("mount-point")]
    has_nevikey_vol = any(mp == "/Volumes/Nevikey" or mp.startswith("/Volumes/Nevikey ") for mp in mps)
    if (img_paths & targets) or has_nevikey_vol:
        for mp in mps:
            subprocess.run(["hdiutil", "detach", mp, "-quiet"], check=False)
PY

echo "==> Creating Nevikey.dmg..."
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING/.background"
ditto "$APP_BUNDLE" "$DMG_STAGING/Nevikey.app"
ln -s /Applications "$DMG_STAGING/Applications"

DMG_W=580
DMG_H=380
BG_WORK="$BUILD_DIR/dmg_bg_work"
rm -rf "$BG_WORK"
mkdir -p "$BG_WORK"

xcrun --sdk macosx swift - "$BG_WORK" "$DMG_W" "$DMG_H" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let W = CGFloat(Int(CommandLine.arguments[2])!)
let H = CGFloat(Int(CommandLine.arguments[3])!)

func yFromTop(_ top: CGFloat, _ height: CGFloat = 0) -> CGFloat {
    H - top - height
}

func render(scale: Int, to path: String) {
    let pxW = Int(W) * scale
    let pxH = Int(H) * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW, pixelsHigh: pxH,
        bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ) else { exit(1) }
    rep.size = NSSize(width: W, height: H)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high

    // Full-bleed cool lavender-white gradient background
    let topBg = NSColor(calibratedRed: 0.969, green: 0.973, blue: 0.996, alpha: 1.0)
    let botBg = NSColor(calibratedRed: 0.933, green: 0.941, blue: 0.980, alpha: 1.0)
    NSGradient(starting: botBg, ending: topBg)?.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 90)

    // Header title + subtitle
    let para = NSMutableParagraphStyle()
    para.alignment = .center

    let titleAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 23, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.067, green: 0.094, blue: 0.153, alpha: 1.0),
        .paragraphStyle: para
    ]
    let titleStr = NSAttributedString(string: "Nevikey", attributes: titleAttr)
    titleStr.draw(in: NSRect(x: 20, y: yFromTop(18, 28), width: W - 40, height: 28))

    let subAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.420, green: 0.447, blue: 0.502, alpha: 1.0),
        .paragraphStyle: para
    ]
    let subStr = NSAttributedString(string: "Bộ gõ tiếng Việt song ngữ thông minh cho macOS", attributes: subAttr)
    subStr.draw(in: NSRect(x: 20, y: yFromTop(46, 18), width: W - 40, height: 18))

    // Left solid card under Nevikey.app
    let cardW: CGFloat = 158
    let cardH: CGFloat = 154
    let cardTop: CGFloat = 74
    let leftRect = NSRect(x: 92, y: yFromTop(cardTop, cardH), width: cardW, height: cardH)
    let leftPath = NSBezierPath(roundedRect: leftRect, xRadius: 18, yRadius: 18)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(calibratedRed: 0.067, green: 0.094, blue: 0.153, alpha: 0.06)
    shadow.shadowBlurRadius = 12
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    shadow.set()
    NSColor.white.setFill()
    leftPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSColor(calibratedRed: 0.890, green: 0.902, blue: 0.949, alpha: 1.0).setStroke()
    leftPath.lineWidth = 1
    leftPath.stroke()

    // Right dashed card under Applications
    let rightRect = NSRect(x: W - 92 - cardW, y: yFromTop(cardTop, cardH), width: cardW, height: cardH)
    let rightPath = NSBezierPath(roundedRect: rightRect, xRadius: 18, yRadius: 18)
    NSColor.white.withAlphaComponent(0.56).setFill()
    rightPath.fill()
    NSColor(calibratedRed: 0.776, green: 0.796, blue: 0.890, alpha: 1.0).setStroke()
    rightPath.lineWidth = 1.5
    let pattern: [CGFloat] = [5, 4]
    rightPath.setLineDash(pattern, count: 2, phase: 0)
    rightPath.stroke()

    // Center arrow circle
    let arrowD: CGFloat = 40
    let arrowRect = NSRect(x: W / 2 - arrowD / 2, y: leftRect.midY - arrowD / 2, width: arrowD, height: arrowD)
    NSColor(calibratedRed: 0.886, green: 0.902, blue: 0.984, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: arrowRect).fill()

    let cx = arrowRect.midX
    let cy = arrowRect.midY
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: cx - 7, y: cy))
    arrow.line(to: NSPoint(x: cx + 7, y: cy))
    arrow.move(to: NSPoint(x: cx + 2, y: cy + 5))
    arrow.line(to: NSPoint(x: cx + 7, y: cy))
    arrow.line(to: NSPoint(x: cx + 2, y: cy - 5))
    arrow.lineWidth = 2.1
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor(calibratedRed: 0.310, green: 0.275, blue: 0.898, alpha: 1.0).setStroke()
    arrow.stroke()

    // Special feature highlight card
    let featW: CGFloat = 432
    let featH: CGFloat = 46
    let featRect = NSRect(x: (W - featW) / 2, y: yFromTop(242, featH), width: featW, height: featH)
    let featPath = NSBezierPath(roundedRect: featRect, xRadius: 12, yRadius: 12)
    NSColor(calibratedRed: 0.933, green: 0.941, blue: 0.996, alpha: 0.92).setFill()
    featPath.fill()
    NSColor(calibratedRed: 0.776, green: 0.796, blue: 0.949, alpha: 1.0).setStroke()
    featPath.lineWidth = 1
    featPath.stroke()

    let featTitleAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor(calibratedRed: 0.310, green: 0.275, blue: 0.898, alpha: 1.0),
        .paragraphStyle: para
    ]
    let featTitle = NSAttributedString(string: "Tính năng đặc biệt: Hỗ trợ Spotlight & Siri AI thông minh", attributes: featTitleAttr)
    featTitle.draw(in: NSRect(x: featRect.minX + 10, y: featRect.minY + 23, width: featRect.width - 20, height: 17))

    let featSubAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.278, green: 0.318, blue: 0.392, alpha: 1.0),
        .paragraphStyle: para
    ]
    let featSub = NSAttributedString(string: "Tự đồng bộ Anh/Việt riêng cho Spotlight  ·  Song ngữ tự trả tiếng Anh  ·  Giữ w, [ ]", attributes: featSubAttr)
    featSub.draw(in: NSRect(x: featRect.minX + 10, y: featRect.minY + 6, width: featRect.width - 20, height: 15))

    // Bottom instruction pill
    let pillW: CGFloat = 374
    let pillH: CGFloat = 32
    let pillRect = NSRect(x: (W - pillW) / 2, y: yFromTop(300, pillH), width: pillW, height: pillH)
    let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2)

    NSGraphicsContext.saveGraphicsState()
    let pillShadow = NSShadow()
    pillShadow.shadowColor = NSColor(calibratedRed: 0.067, green: 0.094, blue: 0.153, alpha: 0.05)
    pillShadow.shadowBlurRadius = 8
    pillShadow.shadowOffset = NSSize(width: 0, height: -1)
    pillShadow.set()
    NSColor.white.setFill()
    pillPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSColor(calibratedRed: 0.886, green: 0.898, blue: 0.945, alpha: 1.0).setStroke()
    pillPath.lineWidth = 1
    pillPath.stroke()

    let pillAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.216, green: 0.255, blue: 0.318, alpha: 1.0),
        .paragraphStyle: para
    ]
    let pillText = NSAttributedString(string: "Kéo Nevikey vào thư mục Applications để cài đặt", attributes: pillAttr)
    pillText.draw(in: NSRect(x: pillRect.minX + 12, y: pillRect.minY + 8, width: pillRect.width - 24, height: 18))

    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try! png.write(to: URL(fileURLWithPath: path))
}

render(scale: 1, to: "\(outDir)/bg_1x.png")
render(scale: 2, to: "\(outDir)/bg_2x.png")
SWIFT

tiffutil -cathidpicheck "$BG_WORK/bg_1x.png" "$BG_WORK/bg_2x.png" -out "$DMG_STAGING/.background/background.tiff"
SetFile -a V "$DMG_STAGING/.background" 2>/dev/null || true
chflags hidden "$DMG_STAGING/.background"
rm -rf "$BG_WORK"

rm -f "$RW_DMG" "$DMG_PATH"
hdiutil create -volname "Nevikey" -srcfolder "$DMG_STAGING" -fs HFS+ -ov -format UDRW -size 64m "$RW_DMG"

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEV_DISK="$(printf '%s\n' "$ATTACH_OUT" | grep -E '^/dev/' | head -n 1 | awk '{print $1}')"
MOUNT_DIR="$(printf '%s\n' "$ATTACH_OUT" | grep -E '/Volumes/' | sed -n 's/.*\(\/Volumes\/.*\)$/\1/p' | head -n 1)"
VOL_NAME="$(basename "$MOUNT_DIR")"

SetFile -a V "$MOUNT_DIR/.background" 2>/dev/null || true
chflags hidden "$MOUNT_DIR/.background" 2>/dev/null || true

osascript - "$VOL_NAME" "$MOUNT_DIR/.background/background.tiff" "$DMG_W" "$DMG_H" <<'APPLESCRIPT'
on run argv
    set volName to item 1 of argv
    set bgPosix to item 2 of argv
    set dmgW to (item 3 of argv) as integer
    set dmgH to (item 4 of argv) as integer

    tell application "Finder"
        tell disk volName
            open
            delay 0.5
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set pathbar visible of container window to false
            set sidebar width of container window to 0
            set bounds of container window to {220, 140, 220 + dmgW, 140 + dmgH + 38}
            set opts to the icon view options of container window
            set arrangement of opts to not arranged
            set icon size of opts to 82
            set text size of opts to 12
            set background picture of opts to (POSIX file bgPosix)
            set position of item "Nevikey.app" of container window to {171, 144}
            set position of item "Applications" of container window to {409, 144}
            close
            open
            delay 0.5
            set bounds of container window to {220, 140, 220 + dmgW, 140 + dmgH + 38}
            update without registering applications
            delay 1.0
            close
        end tell
    end tell
end run
APPLESCRIPT

sync
hdiutil detach "$DEV_DISK" -quiet || hdiutil detach "$DEV_DISK" -force
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH"
rm -rf "$RW_DMG" "$DMG_STAGING"

echo "==> Verifying Nevikey.dmg..."
hdiutil verify "$DMG_PATH"

echo "==> Build complete: $APP_BUNDLE"
echo "==> DMG ready: $DMG_PATH"
