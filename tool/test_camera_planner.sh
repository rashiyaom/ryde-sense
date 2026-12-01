#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${KOTLIN_COMPILER_LIB:?Set KOTLIN_COMPILER_LIB to a directory containing Kotlin compiler and stdlib jars (for example a Gradle lib directory)}"
java_bin="${JAVA_HOME:+$JAVA_HOME/bin/}java"
stdlib_files=("$KOTLIN_COMPILER_LIB"/kotlin-stdlib-[0-9]*.jar)
stdlib="${stdlib_files[0]}"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/ride-camera-planner.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
"$java_bin" -cp "$KOTLIN_COMPILER_LIB/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -classpath "$stdlib" -d "$test_dir/planner.jar" \
  android/app/src/main/kotlin/com/example/ride_sensor_capture/HazardPhotoPlanner.kt \
  android/camera-tests/HazardPhotoPlannerTest.kt
"$java_bin" -cp "$test_dir/planner.jar:$stdlib" com.example.ride_sensor_capture.HazardPhotoPlannerTestKt
