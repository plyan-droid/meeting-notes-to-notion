#!/bin/zsh
# Builds "Meeting Recorder.app" in this folder. Run with:  ./build.sh
set -e
cd "$(dirname "$0")"

swift build -c release

APP="Meeting Recorder.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/MeetingRecorder "$APP/Contents/MacOS/MeetingRecorder"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Meeting Recorder</string>
    <key>CFBundleDisplayName</key><string>Meeting Recorder</string>
    <key>CFBundleIdentifier</key><string>local.meetingrecorder</string>
    <key>CFBundleExecutable</key><string>MeetingRecorder</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Meeting Recorder records the other participants' voices that your Mac plays during meetings you choose to record.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Meeting Recorder records your voice during meetings you choose to record.</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "Built: $PWD/$APP"
