#!/bin/bash
# =============================================================================
# platform_android.sh — Android emulator management and test runner
# =============================================================================

# ---------------------------------------------------------------------------
# Android SDK utilities
# ---------------------------------------------------------------------------

# Detect ANDROID_SDK_ROOT from common locations
android_detect_sdk() {
    if [[ -n "${ANDROID_SDK_ROOT:-}" ]] && [[ -d "$ANDROID_SDK_ROOT" ]]; then
        return 0
    fi
    if [[ -n "${ANDROID_HOME:-}" ]] && [[ -d "$ANDROID_HOME" ]]; then
        ANDROID_SDK_ROOT="$ANDROID_HOME"
        return 0
    fi

    local candidates=(
        "$HOME/Library/Android/sdk"
        "$HOME/Android/Sdk"
        "/opt/android-sdk"
    )
    for c in "${candidates[@]}"; do
        if [[ -d "$c" ]]; then
            ANDROID_SDK_ROOT="$c"
            ANDROID_HOME="$c"
            return 0
        fi
    done
    return 1
}

# Add Android SDK tools to PATH
android_setup_path() {
    [[ -z "${ANDROID_SDK_ROOT:-}" ]] && return 1

    for subdir in platform-tools emulator "cmdline-tools/latest/bin"; do
        local p="$ANDROID_SDK_ROOT/$subdir"
        [[ -d "$p" ]] && export PATH="$p:$PATH"
    done
}

# ---------------------------------------------------------------------------
# Emulator lifecycle
# ---------------------------------------------------------------------------

ANDROID_EMULATOR_PID=""
ANDROID_DEVICE_ID="emulator-5554"
ANDROID_AVD_NAME="${ANDROID_AVD_NAME:-android_test}"
# Set to true when we started the emulator ourselves (not pre-started by CI runner)
ANDROID_EMULATOR_OWNED=false

# Start the Android emulator in headless mode
android_start_emulator() {
    local avd_name="$1"
    if [[ -z "$avd_name" ]]; then
        log_error "No AVD name specified"
        return 1
    fi

    log_info "Starting Android emulator: $avd_name"

    local accel_args=()
    # Note: KVM is Linux-specific, so we skip this check on macOS
    if [[ -x /usr/bin/kvm ]] || [[ -c /dev/kvm ]]; then
        log_info "KVM available — using hardware acceleration"
        accel_args=("-accel" "on" "-qemu" "-enable-kvm")
    fi

    # Kill any existing emulator (only if we are the ones starting it)
    pkill -f emulator 2>/dev/null || true
    sleep 1

    # Verify AVD exists
    local avds
    avds=$(emulator -list-avds 2>/dev/null | tr -d '\r')
    if [[ -z "$avds" ]]; then
        log_error "No AVDs found. Create one in Android Studio or with avdmanager."
        log_info "Environment: ANDROID_AVD_HOME=$ANDROID_AVD_HOME"
        log_info "Home directory contents:"
        ls -a "$HOME" | sed 's/^/  /'
        
        # Record failure so it shows in summary
        record_target_result "android" 0 1 0 0
        return 1
    fi
    if ! echo "$avds" | grep -q "^${avd_name}$"; then
        local fallback
        fallback=$(echo "$avds" | head -1)
        log_warn "AVD '$avd_name' not found; using '$fallback'"
        avd_name="$fallback"
    fi

    log_info "Starting emulator: $avd_name"

    local accel_args=("-accel" "off")
    if [[ -x /usr/bin/kvm ]] || [[ -c /dev/kvm ]]; then
        log_info "KVM available — using hardware acceleration"
        accel_args=("-accel" "on" "-qemu" "-enable-kvm")
    fi

    emulator -avd "$avd_name" \
        -no-window -no-audio \
        "${accel_args[@]}" \
        -prop persist.sys.usb.config=adb \
        -prop persist.sys.dalvik.vm.heapsize=512m \
        &>/tmp/emulator.log &
    ANDROID_EMULATOR_PID=$!

    sleep 3
    if ! kill -0 "$ANDROID_EMULATOR_PID" 2>/dev/null; then
        log_error "Emulator failed to start"
        cat /tmp/emulator.log >&2
        return 1
    fi

    log_success "Emulator started (PID $ANDROID_EMULATOR_PID)"
}

# Wait for the emulator to finish booting
android_wait_for_boot() {
    local boot_timeout="${ANDROID_BOOT_TIMEOUT:-900}"

    log_info "Waiting for emulator boot (timeout: ${boot_timeout}s)..."
    adb start-server 2>/dev/null

    # Wait for device to appear
    local start_time elapsed
    start_time=$(date +%s)

    while true; do
        adb devices 2>/dev/null | grep -q emulator && break
        elapsed=$(( $(date +%s) - start_time ))
        if [[ $elapsed -ge $boot_timeout ]]; then
            log_error "Timed out waiting for emulator device"
            adb devices
            return 1
        fi
        sleep 5
    done

    # Wait for boot_completed
    while true; do
        local completed
        completed=$(adb shell getprop sys.boot_completed 2>/dev/null || echo "0")
        [[ "$completed" == "1" ]] && break

        elapsed=$(( $(date +%s) - start_time ))
        if [[ $elapsed -ge $boot_timeout ]]; then
            log_error "Timed out waiting for boot completion"
            log_info "Last 20 lines of logcat:"
            adb logcat -d | tail -20 || true
            return 1
        fi
        sleep 5
    done

    sleep 3
    log_success "Emulator is ready"
}

# Stop the Android emulator
android_stop_emulator() {
    if [[ -n "${ANDROID_EMULATOR_PID:-}" ]]; then
        adb -s "$ANDROID_DEVICE_ID" emu kill 2>/dev/null || true
        sleep 1
        kill "$ANDROID_EMULATOR_PID" 2>/dev/null || true
        ANDROID_EMULATOR_PID=""
    fi
    # Only pkill the emulator process if we started it ourselves.
    # If CI pre-started the emulator (android-emulator-runner), leave it running.
    if [[ "${ANDROID_EMULATOR_OWNED:-false}" == "true" ]]; then
        pkill -f emulator 2>/dev/null || true
        adb kill-server 2>/dev/null || true
    fi
}

# ---------------------------------------------------------------------------
# Runtime permissions
#
# Nobody is around to tap "Allow" on an emulator, and a pending permission dialog
# stalls the flow that raised it: since Android 16 the host page waits for
# ACCESS_LOCAL_NETWORK before it will contact a homeserver on the LAN, which is
# exactly where the test homeserver lives (10.0.2.2). Granting up front keeps the
# app on the same code path a consenting user takes. Permissions that the running
# API level does not know about just fail here, so every grant is best effort.
# ---------------------------------------------------------------------------
ANDROID_RUNTIME_PERMISSIONS=(
    android.permission.ACCESS_LOCAL_NETWORK
    android.permission.POST_NOTIFICATIONS
    android.permission.ACCESS_FINE_LOCATION
    android.permission.ACCESS_COARSE_LOCATION
)

android_grant_permissions() {
    local app_id="art.substitution.substitution"
    local command=""
    local permission
    for permission in "${ANDROID_RUNTIME_PERMISSIONS[@]}"; do
        command="${command}pm grant ${app_id} ${permission}; "
    done
    # One shell round trip rather than one per permission: the adb server that
    # answers here is the one the running flutter test is talking to, and a
    # permission the API level does not know about just fails inside the device
    # shell without stopping the rest.
    adb -s "$ANDROID_DEVICE_ID" shell "$command" >/dev/null 2>&1 || true
}

# Report what the platform actually believes, so a silently failed grant cannot be
# mistaken for an app bug.
android_report_permissions() {
    local app_id="art.substitution.substitution"
    local granted
    granted=$(adb -s "$ANDROID_DEVICE_ID" shell dumpsys package "$app_id" 2>/dev/null \
        | tr -d '\r' | grep -c "granted=true" || true)
    if [[ "${granted:-0}" -gt 0 ]]; then
        log_debug "Runtime permissions on $app_id: ${granted} granted"
    else
        log_warn "No runtime permissions granted to $app_id - permission dialogs will block the app"
    fi
}

# ---------------------------------------------------------------------------
# Keeping the grants alive while a test file runs
#
# `flutter test` installs the APK itself, so a grant applied before the call can
# land on a package that is about to be replaced. The install is followed by
# several seconds of onboarding before anything asks for a permission, which is
# more than enough time for this watcher to close the gap. It is a safety net:
# the primary defence is `--no-uninstall` plus an explicit grant before the run.
# ---------------------------------------------------------------------------
ANDROID_PERMISSION_WATCH_PID=""

android_permission_watch_start() {
    [[ -n "$ANDROID_PERMISSION_WATCH_PID" ]] && return 0
    (
        while :; do
            android_grant_permissions
            sleep 3
        done
    ) &
    ANDROID_PERMISSION_WATCH_PID=$!
}

android_permission_watch_stop() {
    if [[ -n "$ANDROID_PERMISSION_WATCH_PID" ]]; then
        kill "$ANDROID_PERMISSION_WATCH_PID" 2>/dev/null || true
        wait "$ANDROID_PERMISSION_WATCH_PID" 2>/dev/null || true
        ANDROID_PERMISSION_WATCH_PID=""
    fi
}

# ---------------------------------------------------------------------------
# Per-file starting point
#
# Integration tests assert the first-launch experience, so every file needs an
# empty app. Clearing the data directory delivers that without uninstalling,
# which is what keeps the runtime grants (and therefore the dialog-free login
# flow) alive across the whole shard.
# ---------------------------------------------------------------------------
android_reset_app_state() {
    local app_id="art.substitution.substitution"
    adb -s "$ANDROID_DEVICE_ID" shell am force-stop "$app_id" 2>/dev/null || true
    if ! adb -s "$ANDROID_DEVICE_ID" shell pm clear "$app_id" >/dev/null 2>&1; then
        # Either the package is gone or the app was never started; both are fine,
        # the watcher grants as soon as the APK is installed.
        log_debug "pm clear reported a problem for $app_id (not installed yet?)"
    fi
    android_grant_permissions
}

# ---------------------------------------------------------------------------
# Post-mortem for a hung test file
#
# A permission dialog nobody tapped looks exactly like a stuck app from the
# outside, so record who owns the screen and what the platform thinks of the
# runtime permissions. Cheap, and it separates app bugs from harness bugs.
# ---------------------------------------------------------------------------
android_capture_diagnostics() {
    local label="$1"
    local app_id="art.substitution.substitution"
    {
        echo "--- diagnostics ($label) $(date -u +%H:%M:%S) ---"
        adb -s "$ANDROID_DEVICE_ID" shell dumpsys window 2>/dev/null \
            | grep -E "mCurrentFocus|mFocusedApp" || true
        adb -s "$ANDROID_DEVICE_ID" shell dumpsys package "$app_id" 2>/dev/null \
            | sed -n "/runtime permissions/,+9p" || true
        adb -s "$ANDROID_DEVICE_ID" logcat -d -t 400 2>/dev/null \
            | grep -iE "permissioncontroller|GrantPermissions|ActivityManager.*(START|Displayed|ANR|died)|substitution" \
            | tail -25 || true
        echo "--- end diagnostics ($label) ---"
    } 2>&1
}

# ---------------------------------------------------------------------------
# Test runner
# ---------------------------------------------------------------------------

run_android_tests() {
    log_header "Android Tests (Emulator)"

    # Set up Android environment for macOS
    export ANDROID_HOME="${ANDROID_HOME:-/Users/florian/Library/Android/sdk}"
    export PATH="$PATH:$ANDROID_HOME/emulator"
    
    # Auto-detect available AVD if not specified
    if [[ -z "${ANDROID_AVD_NAME:-}" ]]; then
        local available_avds
        if command -v emulator &>/dev/null; then
            available_avds=$(emulator -list-avds 2>/dev/null | head -1)
            if [[ -n "$available_avds" ]]; then
                export ANDROID_AVD_NAME="$available_avds"
                log_info "Auto-detected Android AVD: $ANDROID_AVD_NAME"
            fi
        fi
    fi
    
    # Validate environment
    if ! android_detect_sdk; then
        log_error "Android SDK not found. Set ANDROID_SDK_ROOT or ANDROID_HOME."
        return 1
    fi
    android_setup_path
    log_debug "ANDROID_SDK_ROOT=$ANDROID_SDK_ROOT"

    for tool in emulator adb; do
        if ! command -v "$tool" &>/dev/null; then
            log_error "$tool not found in PATH"
            return 1
        fi
    done

    validate_flutter || return 1

    # Virtual display (Linux headless)
    start_virtual_display || true

    # Check if an emulator is already running (e.g., started by android-emulator-runner in CI).
    # If adb already sees a connected emulator device, skip our own emulator start/wait.
    local already_running=false
    if adb devices 2>/dev/null | grep -q "emulator"; then
        log_info "Emulator already connected (detected via adb devices) — skipping emulator start"
        already_running=true
        # Identify the device id from adb devices
        local detected_device
        detected_device=$(adb devices 2>/dev/null | grep "emulator" | awk '{print $1}' | head -1)
        if [[ -n "$detected_device" ]]; then
            ANDROID_DEVICE_ID="$detected_device"
            log_info "Using device: $ANDROID_DEVICE_ID"
        fi
    fi

    if [[ "$already_running" == "false" ]]; then
        # Start emulator ourselves
        android_start_emulator "${ANDROID_AVD_NAME:-Medium_Phone_API_36.1}" || return 1
        android_wait_for_boot  || return 1
        ANDROID_EMULATOR_OWNED=true
    fi

    # Run tests
    local log_file="${RESULTS_DIR}/android-tests.log"
    local timeout="${ANDROID_TEST_TIMEOUT:-600}"
    mkdir -p "$RESULTS_DIR"

    export MATRIX_SERVER="${MATRIX_SERVER:-http://localhost:8008}"

    local dart_defines=(
        "--dart-define=INTEGRATION_TEST=true"
        "--dart-define=is_integration_test=true"
        "--dart-define=MATRIX_SERVER=${MATRIX_SERVER}"
        "--dart-define=MATRIX_TEST_USER=${MATRIX_TEST_USER:-testuser1}"
        "--dart-define=MATRIX_TEST_PASSWORD=${MATRIX_TEST_PASSWORD:-testpass123}"
    )

    local common_args=(
        "test"
        "--device-id=$ANDROID_DEVICE_ID"
        "--reporter=expanded"
        "--concurrency=1"
        # Uninstalling between files revokes the runtime grants, and the next file
        # then waits forever on a permission dialog nobody can tap.
        "--no-uninstall"
        "${dart_defines[@]}"
    )

    local start_time
    start_time=$(date +%s)
    local overall_exit=0

    # -----------------------------------------------------------------
    # Pre-build the APK once to warm up Gradle / download SDKs.
    # Without this, the first `flutter test` invocation triggers a
    # full Gradle build that downloads NDK + CMake + SDK Platform,
    # which takes ~13 min and exceeds the 12-minute heartbeat timer,
    # causing every subsequent test file to fail with "No application
    # found for TargetPlatform.android_x64".
    # After a successful pre-build, subsequent flutter test calls do
    # fast incremental builds (seconds, not minutes).
    # -----------------------------------------------------------------
    log_info "Pre-building Android APK (warms Gradle/NDK/CMake caches)..."
    local prebuild_exit=1
    local prebuild_attempt
    if [[ -n "${CI:-}" ]] && [[ -n "${SHARD_INDEX:-}" ]] && [[ -n "${TOTAL_SHARDS:-}" ]]; then
        # Every shard starts its first Gradle run in roughly the same second and a fleet of
        # GitHub runners shares a handful of egress IPs, which is how a repository starts
        # answering 429. Spread the first request over a minute; retries stay cheap because
        # Gradle keeps whatever it already fetched.
        local stagger=$(( (SHARD_INDEX * 11) % 75 ))
        log_info "Staggering the pre-build by ${stagger}s (shard ${SHARD_INDEX}/${TOTAL_SHARDS})..."
        sleep "$stagger"
    fi
    # A transient plugin-portal hiccup ("Could not resolve org.jetbrains.kotlin:...")
    # otherwise takes down the whole 90-minute shard, because the same resolution is
    # retried from inside the test run with the emulator already burning its budget.
    # Five attempts with a growing pause: the usual failure is a repository host that
    # answers slowly or not at all from this runner's IP, and that clears up more often
    # than not. Every attempt has to be cheap for the ones that resolve, which they are
    # once Gradle has cached what it fetched.
    local prebuild_backoff=15
    for prebuild_attempt in 1 2 3 4 5; do
        run_with_timeout 1500 flutter build apk --debug --no-pub "${dart_defines[@]}" \
                2>&1 | tee "${RESULTS_DIR}/android-prebuild.log"
        prebuild_exit=${PIPESTATUS[0]}
        if [[ $prebuild_exit -eq 0 ]]; then
            break
        fi
        log_warn "Pre-build attempt ${prebuild_attempt} failed (exit ${prebuild_exit}) - retrying in ${prebuild_backoff}s..."
        sleep "$prebuild_backoff"
        prebuild_backoff=$((prebuild_backoff * 2))
    done
    if [[ $prebuild_exit -ne 0 ]]; then
        log_warn "Pre-build failed or timed out (exit $prebuild_exit) — tests will likely fail due to build errors"
    else
        log_success "Pre-build complete — subsequent flutter test calls will use incremental build"
        # Install the freshly built APK so runtime permissions can be granted before
        # the first test file runs; `flutter test` then reuses this installation.
        if adb -s "$ANDROID_DEVICE_ID" install -r \
            "build/app/outputs/flutter-apk/app-debug.apk" \
            >"${RESULTS_DIR}/android-install.log" 2>&1; then
            android_grant_permissions
            log_info "Granted runtime permissions ahead of the first test file"
            android_report_permissions
        else
            log_warn "Pre-install failed — tests will install the APK themselves"
        fi
    fi

    # -----------------------------------------------------------------
    # Collect test files
    # -----------------------------------------------------------------
    local all_files=()
    while IFS= read -r -d '' f; do
        all_files+=("$f")
    done < <(find integration_test -maxdepth 1 -name '*_test.dart' ! -name 'screenshot_test.dart' -print0 | sort -z)

    local test_files=()

    if [[ -n "${TEST_FILTER:-}" ]]; then
        filter_test_files test_files "$TEST_FILTER" "${all_files[@]}"
    else
        test_files=("${all_files[@]}")
    fi

    # Apply sharding: select only files belonging to this shard
    if [[ -n "${SHARD_INDEX:-}" ]] && [[ -n "${TOTAL_SHARDS:-}" ]]; then
        local total_files=${#test_files[@]}
        local shard_files=()
        local idx=0
        for f in "${test_files[@]}"; do
            if (( idx % TOTAL_SHARDS == SHARD_INDEX )); then
                shard_files+=("$f")
            fi
            idx=$((idx + 1))
        done
        log_info "Shard ${SHARD_INDEX}/${TOTAL_SHARDS}: running ${#shard_files[@]} of $total_files files"
        log_info "Files in this shard: ${shard_files[*]}"
        test_files=("${shard_files[@]}")
    fi

    if [[ ${#test_files[@]} -eq 0 ]]; then
        log_warn "No Android integration test files found for this shard."
        record_target_result "android" 0 0 0 0
        return 0
    fi

    # -----------------------------------------------------------------
    # Run each test file individually (per-file mode).
    # Running in bulk passes all files to one flutter test invocation,
    # which means a single file's build or runtime failure cascades to
    # ALL files in the same invocation.
    # -----------------------------------------------------------------
    log_info "Running ${#test_files[@]} Android integration test(s) individually (timeout: ${timeout}s each)..."
    : > "$log_file"
    local acc_passed=0 acc_failed=0 acc_skipped=0

    for test_file in "${test_files[@]}"; do
        log_info "  Running: $test_file"
        # Use a per-file log for accurate stat parsing, plus append to the
        # aggregate log for debugging.  parse_flutter_output uses tail -1
        # across the whole file, so mixing multiple test runs in one file
        # causes it to return stats from the wrong (last) run.
        local file_log="${RESULTS_DIR}/android-$(basename "$test_file" .dart).log"
        : > "$file_log"
        # `flutter test` reinstalls the APK before every file, and a lost runtime
        # grant shows up as the app waiting forever on a dialog nobody can tap.
        # Empty app data plus granted permissions: the starting state file #1 of a
        # shard gets, and every following file gets from here on out.
        android_reset_app_state
        android_permission_watch_start
        run_with_timeout "$timeout" flutter "${common_args[@]}" --no-pub "$test_file" 2>&1 | tee -a "$file_log" | tee -a "$log_file"
        local exit_code=${PIPESTATUS[0]}
        android_permission_watch_stop
        parse_flutter_output "$file_log"
        local test_passed=$_PARSED_PASSED
        local test_failed=$_PARSED_FAILED
        local test_skipped=$_PARSED_SKIPPED

        if [[ $exit_code -ne 0 ]]; then
            android_capture_diagnostics "after $(basename "$test_file")" \
                | tee -a "$file_log" | tee -a "$log_file"
        fi

        # -----------------------------------------------------------------
        # Retry logic: if the test timed out OR exited non-zero AND produced
        # no parseable output (i.e. the app never started — "loading" phase
        # hang due to a transient emulator startup failure), retry once after
        # giving the emulator time to recover.  This handles the flaky 2/19
        # shard pattern where the app process silently fails to connect to
        # the test driver after APK install.
        # -----------------------------------------------------------------
        if [[ $exit_code -ne 0 ]] && [[ ${test_passed:-0} -eq 0 ]] && [[ ${test_failed:-0} -eq 0 ]]; then
            log_warn "  Exit $exit_code with no test output for $test_file — likely emulator startup failure. Retrying once..."
            # Give the emulator time to settle before the retry
            adb -s "$ANDROID_DEVICE_ID" shell am force-stop art.substitution.substitution 2>/dev/null || true
            adb -s "$ANDROID_DEVICE_ID" shell am kill art.substitution.substitution 2>/dev/null || true
            android_reset_app_state
            sleep 10

            : > "$file_log"
            android_permission_watch_start
            run_with_timeout "$timeout" flutter "${common_args[@]}" --no-pub "$test_file" 2>&1 | tee -a "$file_log" | tee -a "$log_file"
            exit_code=${PIPESTATUS[0]}
            android_permission_watch_stop
            parse_flutter_output "$file_log"
            test_passed=$_PARSED_PASSED
            test_failed=$_PARSED_FAILED
            test_skipped=$_PARSED_SKIPPED
        fi

        acc_passed=$((acc_passed + test_passed))
        acc_failed=$((acc_failed + test_failed))
        acc_skipped=$((acc_skipped + test_skipped))

        if [[ $exit_code -eq 124 ]]; then
            log_error "Timed out after ${timeout}s: $test_file"
            # If still no test output after retry, count this as 1 failure so
            # the summary correctly reflects the timeout rather than showing
            # "0 failed" with a non-zero exit code.
            if [[ ${test_passed:-0} -eq 0 ]] && [[ ${test_failed:-0} -eq 0 ]]; then
                acc_failed=$((acc_failed + 1))
            fi
            overall_exit=1
        elif [[ $exit_code -ne 0 ]]; then
            if [[ ${test_failed:-0} -gt 0 ]]; then
                log_warn "FAILED: $test_file"
                overall_exit=1
            elif [[ ${test_passed:-0} -gt 0 ]]; then
                log_warn "flutter test exited $exit_code for $test_file after ${test_passed} passed tests"
                overall_exit=1
            else
                log_warn "FAILED (no test output parsed): $test_file"
                acc_failed=$((acc_failed + 1))
                overall_exit=1
            fi
        fi

        # Recovery pause between test files: kill the app process and allow the
        # emulator a few seconds to reclaim memory/CPU before the next install.
        # Without this, a resource-exhausted emulator causes the next flutter
        # test to hang in the "loading" phase and trigger the 12-min heartbeat
        # timeout.
        log_info "  Recovery: terminating app and pausing before next test..."
        adb -s "$ANDROID_DEVICE_ID" shell am force-stop art.substitution.substitution 2>/dev/null || true
        adb -s "$ANDROID_DEVICE_ID" shell am kill art.substitution.substitution 2>/dev/null || true
        sleep 5
    done

    android_permission_watch_stop

    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - start_time))

    adb -s "$ANDROID_DEVICE_ID" logcat -d > "$RESULTS_DIR/android-device.log" 2>/dev/null || true
    record_target_result "android" "$acc_passed" "$acc_failed" "$acc_skipped" "$duration"

    if [[ $overall_exit -eq 0 ]]; then
        log_success "Android tests passed"
    else
        log_error "Android tests had failures"
        return 1
    fi
}
