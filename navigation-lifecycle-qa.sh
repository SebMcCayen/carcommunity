#!/usr/bin/env bash
set -euo pipefail

app=com.kungsbackacarcommunity.app
test_class=$app.navigation.turnbyturn.NavigationLifecycleDeviceTest
runner=$app.test/androidx.test.runner.AndroidJUnitRunner
mkdir -p navigation-evidence
adb shell cmd location set-location-enabled true
adb shell locksettings set-disabled false
adb shell appops set com.android.shell android:mock_location allow
adb install apps/android/app/build/outputs/apk/debug/app-debug.apk
adb install apps/android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell appops set "$app" android:mock_location allow
status=0
for method in initialStartWaitsForResumedOwner guidanceContinuesAtHomeAndWithScreenLocked quickHomeDuringStartupCanResumeGuidance; do
  adb logcat -c
  adb shell input keyevent KEYCODE_WAKEUP
  adb shell wm dismiss-keyguard
  adb shell am instrument -w -r -e class "$test_class#$method" "$runner" |
    tee "navigation-evidence/$method.txt"
  adb logcat -b crash -d -s AndroidRuntime > "navigation-evidence/$method-crash.txt"
  adb logcat -d -s KccNavigationQA > "navigation-evidence/$method-progress.txt"
  grep -q 'OK (1 test)' "navigation-evidence/$method.txt" || status=1
done
adb pull "/sdcard/Android/data/$app/files/navigation-qa/" navigation-evidence || true
exit "$status"
