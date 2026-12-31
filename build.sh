#!/bin/bash
# Builds Room Follow. Run it in the Terminal:
#
#   ./build.sh            the Mac app, into the folder build
#   ./build.sh install    the same, then puts it into Applications
#   ./build.sh iphone     the iPhone app, onto your iPhone
#
# The first time, it gets the voice model from Hugging Face (29 MB). With --without-voices it doesn't, and the app can't
# tell people apart.
set -euo pipefail
cd "$(dirname "$0")"

app="build/Room Follow.app"
model=wespeaker.mlmodelc
model_url=${VOICE_MODEL_URL:-https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/7eab74f3463c736418d0eb10296261ae581146c9}

stop() {
  echo "$1" >&2
  exit 1
}

# A setting from Local.xcconfig, or else from Config.xcconfig.
setting() {
  cat Config.xcconfig Local.xcconfig 2>/dev/null |
    sed -nE "s|^$1 *= *([^/]*[^/ ]) *(//.*)?$|\1|p" | tail -1
}

# The certificate that Xcode makes for anyone who signs in with an Apple ID.
certificate() {
  local mine
  mine=$(setting SIGN_AS)
  echo "${mine:-$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')}"
}

has_voice_model() {
  local sums=$PWD/Resources/voice-model.sha256
  (cd voice-model 2> /dev/null && shasum -a 256 --check --status "$sums")
}
get_voice_model() {
  has_voice_model && return
  echo "Getting the voice model from Hugging Face (29 MB)"
  local file
  while read -r _ file; do
    mkdir -p "voice-model/$(dirname "$file")"
    curl --fail --silent --show-error --location --retry 3 --output "voice-model/$file" "$model_url/$file" || return 1
  done < Resources/voice-model.sha256
  has_voice_model
}

build_mac() {
  local voices=yes identity
  if [ "${without_voices:-}" ]; then
    voices=
  elif ! get_voice_model; then
    voices=
    echo "Couldn't get the voice model, so this build can't tell people apart. Run this again to add it."
  fi

  swift build --configuration release --product RoomFollow
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$(swift build --configuration release --show-bin-path)/RoomFollow" "$app/Contents/MacOS/"
  cp Resources/Info.plist "$app/Contents/"
  plutil -insert CFBundleIdentifier -string "$(setting MAC_APP_ID)" "$app/Contents/Info.plist"
  plutil -insert CFBundleShortVersionString -string "$(setting MARKETING_VERSION)" "$app/Contents/Info.plist"
  plutil -insert CFBundleVersion -string "$(git rev-list --count HEAD 2>/dev/null || echo 1)" "$app/Contents/Info.plist"
  cp Resources/AppIcon.icns Resources/Credits.txt THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
  if [ "$voices" ]; then cp -R "voice-model/$model" "$app/Contents/Resources/"; fi

  identity=$(certificate)
  codesign --force --options runtime --entitlements Resources/app.entitlements --sign "${identity:--}" "$app"
  if [ -z "$identity" ]; then
    echo "Built without a certificate. macOS will ask for its permissions again after every build. To avoid that, sign in"
    echo "with your Apple ID in Xcode (Settings, Apple Accounts), which is free, and build again."
  fi
  echo "Built $app"
}

# What is open quits the way it does from the Dock.
quit_old() {
  osascript -l JavaScript -e "ObjC.import('AppKit')
    \$.NSRunningApplication.runningApplicationsWithBundleIdentifier('$1').js.forEach(app => app.terminate)" > /dev/null
  for _ in $(seq 50); do
    pgrep -xq RoomFollow || return 0
    sleep 0.2
  done
  stop "Room Follow is still open. Quit it, then run this again."
}
install_mac() {
  local folder=/Applications
  [ -w "$folder" ] || folder=~/Applications
  mkdir -p "$folder"
  quit_old "$(setting MAC_APP_ID)"
  rm -rf "$folder/Room Follow.app"
  ditto "$app" "$folder/Room Follow.app"
  echo "Installed into $folder. Open it whenever you want to use it."
}

# A team is part of the certificate's name.
team() {
  local mine
  mine=$(setting DEVELOPMENT_TEAM)
  echo "${mine:-$(security find-certificate -c "Apple Development" -p 2>/dev/null |
    openssl x509 -noout -subject 2>/dev/null | sed -nE 's|.*OU ?= ?([A-Z0-9]{10}).*|\1|p')}"
}
install_iphone() {
  local team list phone
  team=$(team)
  [ "$team" ] || stop "First sign in with your Apple ID in Xcode (Settings, Apple Accounts). A free one is enough."
  mkdir -p build
  list=build/devices.json
  xcrun devicectl list devices --json-output $list > /dev/null
  phone=$(jq -r '[.result.devices[] | select(.hardwareProperties.deviceType == "iPhone")
    | select(.connectionProperties.pairingState == "paired")][0].identifier // ""' $list)
  rm $list
  [ "$phone" ] || stop "No iPhone found. Connect it to this Mac with a cable, unlock it and tap Trust."
  xcodebuild -project Phone/RoomFollowPhone.xcodeproj -scheme RoomFollowPhone -configuration Release \
    -destination generic/platform=iOS -derivedDataPath build/iphone -allowProvisioningUpdates -quiet \
    DEVELOPMENT_TEAM="$team" build
  xcrun devicectl device install app --device "$phone" build/iphone/Build/Products/Release-iphoneos/RoomFollowPhone.app \
    > /dev/null || stop "Your iPhone didn't answer. Unlock it, and run this again."
  echo "Installed on your iPhone"
}

for option in "$@"; do
  case $option in
    --without-voices) without_voices=yes ;;
    install | iphone) what=$option ;;
    *) stop "I don't know \"$option\". $(sed -n '2,9s/^# \{0,1\}//p' "$0")" ;;
  esac
done
case ${what:-} in
  iphone) install_iphone ;;
  install) build_mac && install_mac ;;
  *) build_mac ;;
esac
