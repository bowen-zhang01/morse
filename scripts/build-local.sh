#!/bin/bash
# Builds the app with the Command Line Tools alone: no Xcode, no XcodeGen.
#
#   scripts/build-local.sh            debug build into build/Morse.app
#   scripts/build-local.sh release    optimised build
#
# Remote desktops need two engines, linked against C libraries that are built
# once by scripts/build-rdp-deps.sh and then scripts/build-vnc-deps.sh. Without
# them the app is packaged all the same, and says at the end what is missing.
#
# What it leaves out, against the Xcode project: Sparkle, which this fork has no
# use for until it publishes updates of its own (see Sources/AppUpdater.swift).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

configuration="${1:-debug}"
out="${TERMSTEAD_OUT:-$root/build}"
app_name="$(sed -n 's/^ *APP_NAME: &name //p' project.yml)"
app="$out/$app_name.app"
bundle_id="${TERMSTEAD_BUNDLE_ID:-com.pavelkhorenyan.Termstead}"

# From macOS 27 on SwiftUI's @State is a macro whose plugin ships with Xcode
# only; the 26 SDK still has it as a property wrapper, and Liquid Glass too.
sdk="${TERMSTEAD_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}"
if [ ! -d "$sdk" ]; then
  echo "error: no macOS 26 SDK at $sdk (set TERMSTEAD_SDK to another one)" >&2
  exit 1
fi

sign() { codesign --force --sign - "$1" 2> >(grep -v "replacing existing signature" >&2); }

mkdir -p "$root/build"
swift build -c "$configuration" --sdk "$sdk" --product Termstead
bin="$(swift build -c "$configuration" --sdk "$sdk" --show-bin-path)"

version="$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml | head -1)"
build="$(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\(.*\)"/\1/p' project.yml | head -1)"
target="$(sed -n 's/^ *macOS: "\(.*\)"/\1/p' project.yml | head -1)"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# SwiftPM writes the deployment target into the executable as its SDK version
# too, and macOS draws an app "built for 14" the old way, without Liquid Glass.
sdk_version="$(/usr/libexec/PlistBuddy -c "Print :Version" "$sdk/SDKSettings.plist")"
vtool -set-build-version macos "$target" "$sdk_version" -replace \
      -output "$app/Contents/MacOS/$app_name" "$bin/Termstead" 2>/dev/null

flags=(-swift-version 6 -enable-upcoming-feature ExistentialAny -O
       -sdk "$sdk" -target "$(uname -m)-apple-macos$target")
# What SwiftPM does not build is kept beside what it does, and built again only
# when something it is made of is newer.
parts="$root/.build/parts/$configuration"
mkdir -p "$parts"
is_older() { # <result> <what it is made of…>
  local result="$1"; shift
  [ ! -x "$result" ] || [ -n "$(find "$@" "$root/scripts/build-local.sh" -newer "$result" -print -quit)" ]
}

# The two command-line helpers sit next to the executable, where the app looks.
helper() { # <name> <sources…>
  local name="$1"; shift
  if is_older "$parts/$name" "$@"; then swiftc "${flags[@]}" -o "$parts/$name" "$@"; fi
  cp "$parts/$name" "$app/Contents/MacOS/$name"
  sign "$app/Contents/MacOS/$name"
}
helper termstead-askpass Helpers/Askpass/main.swift Shared/*.swift &
helper termstead-telnet Helpers/Telnet/main.swift Shared/TelnetProtocol.swift &
wait %1
wait %2

# Info.plist's placeholders are Xcode's to fill in.
fill_plist() { # <template> <name> <bundle id> <result>
  sed -e "s/\$(EXECUTABLE_NAME)/$2/" \
      -e "s/\$(PRODUCT_NAME)/$2/" \
      -e "s/\$(APP_NAME)/$app_name/" \
      -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$3/" \
      -e "s/\$(MARKETING_VERSION)/$version/" \
      -e "s/\$(CURRENT_PROJECT_VERSION)/$build/" \
      -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/$target/" \
      "$1" > "$4"
}

# The engines are processes of their own in Contents/XPCServices, which the app
# finds by their bundle id.
engine() { # <RDP|VNC> <folder in Vendor> <header folders> <link flags…>
  local kind="$1" libraries="Vendor/$2" name="Termstead$1" headers=() folder
  for folder in $3; do headers+=(-I "$folder"); done
  shift 3
  if [ ! -f "$libraries/.versions" ]; then
    echo "note: no $kind desktops in this build: run scripts/build-$(basename "$libraries")-deps.sh" >&2
    return 0
  fi
  local objects="$parts/$name"
  if is_older "$objects/$name" "Helpers/$kind" "Shared$kind" "$libraries"; then
    rm -rf "$objects"
    mkdir -p "$objects"
    for source in "Helpers/$kind"/*.c; do
      clang -c -O2 -target "$(uname -m)-apple-macos$target" -isysroot "$sdk" "${headers[@]}" \
            -o "$objects/$(basename "$source" .c).o" "$source"
    done
    local bridge="Helpers/$kind/$(echo "$kind" | tr '[:upper:]' '[:lower:]')_bridge.h"
    swiftc "${flags[@]}" -module-name "$name" -import-objc-header "$bridge" "${headers[@]}" \
           -o "$objects/$name" "Helpers/$kind"/*.swift "Shared$kind"/*.swift "$objects"/*.o "$@"
  fi
  local service="$app/Contents/XPCServices/$name.xpc"
  mkdir -p "$service/Contents/MacOS"
  cp "$objects/$name" "$service/Contents/MacOS/"
  fill_plist "Helpers/$kind/Info.plist" "$name" \
             "com.pavelkhorenyan.Termstead.$(basename "$libraries")" "$service/Contents/Info.plist"
  sign "$service"
}
engine RDP rdp "Vendor/rdp/include Vendor/rdp/include/freerdp3 Vendor/rdp/include/winpr3" \
       -LVendor/rdp/lib -lfreerdp-client3 -lrdpsnd-common -lfreerdp3 -lwinpr3 -lssl -lcrypto -lz \
       -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
       -framework Carbon -framework IOKit -framework Security &
engine VNC vnc "Vendor/vnc/include Vendor/rdp/include" \
       -LVendor/vnc/lib -LVendor/rdp/lib -lvncclient -lssl -lcrypto -lz &
wait %1
wait %2

cp -R Resources/Fonts Resources/Licenses "$app/Contents/Resources/"
cp Resources/VNC/linux-clipboard.py "$app/Contents/Resources/"

# actool comes with Xcode; iconutil comes with macOS.
iconset="$parts/AppIcon.iconset"
mkdir -p "$iconset"
icons="Resources/Assets.xcassets/AppIcon.appiconset"
for size in 16 32 128 256 512; do
  cp "$icons/icon_$size.png" "$iconset/icon_${size}x${size}.png"
  cp "$icons/icon_$((size * 2)).png" "$iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$iconset"

plist="$app/Contents/Info.plist"
fill_plist Resources/Info.plist "$app_name" "$bundle_id" "$plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$plist"

sign "$app"
echo "$app"
