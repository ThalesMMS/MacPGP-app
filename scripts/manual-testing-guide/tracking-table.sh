# tracking_feature_area maps a tracking ID to a human-readable Feature Area label and echoes the label.
# If the ID is unknown, it produces no output and returns exit status 1.

tracking_feature_area() {
    case "$1" in
        IS-FRESH) echo "Fresh install verification" ;;
        IS-UPGRADE) echo "Upgrade install verification" ;;
        KS-EMPTY) echo "Keyring state: empty" ;;
        KS-POPULATED) echo "Keyring state: populated" ;;
        CORE-KEY) echo "Key management" ;;
        CORE-ENCDEC) echo "Encryption and decryption" ;;
        CORE-SIGNVERIFY) echo "Sign and verify screens" ;;
        CORE-KEYSERVER) echo "Keyserver operations" ;;
        CORE-SETTINGS) echo "Settings and preferences" ;;
        CORE-SVC-DEC) echo "Services: decrypt" ;;
        CORE-SVC-SIGN) echo "Services: sign" ;;
        CORE-BACKUP) echo "Backup and restore" ;;
        EXT-FINDER) echo "FinderSyncExtension" ;;
        EXT-QL) echo "QuickLookExtension" ;;
        EXT-THUMB) echo "ThumbnailExtension" ;;
        EXT-SHARE) echo "ShareExtension" ;;
        EXT-CROSS) echo "Cross-extension data flow" ;;
        CROSS-E2E) echo "Full encrypt/decrypt/sign workflow" ;;
        CROSS-BACKUP) echo "Backup/restore integration" ;;
        CROSS-KNOWN) echo "Known issue verification" ;;
        CROSS-SVC) echo "Cross-app Services and shortcuts" ;;
        QA-BUGS) echo "Bugs found and sign-off" ;;
        *) return 1 ;;
    esac
}

# assert_tracking_row verifies that the tracking table contains a row for the given Test ID with its resolved Feature Area and the specified install and keyring states; it calls `fail` if the Test ID is unknown.
assert_tracking_row() {
    local id="$1"
    local install_state="$2"
    local keyring_state="$3"
    local feature_area

    if ! feature_area=$(tracking_feature_area "$id"); then
        fail "Unknown tracking ID in validator: $id"
        return
    fi

    assert_contains \
        "Tracking table contains state row: $id / $install_state / $keyring_state" \
        "| $id | $feature_area | $install_state | $keyring_state |"
}

# run_tracking_table_checks validates the "Test Execution Tracking" section of the guide.
#
# It prints a section title, extracts the "## Test Execution Tracking" section from $GUIDE
# into ASSERT_GUIDE_CONTENT, verifies the exact table header is present, rejects an
# obsolete "Pass/Fail" label, ensures every required Test ID appears, and asserts
# specific install-state and keyring-state combinations (including special-case rows
# such as EXT-SHARE and QA-BUGS). It also verifies that aggregate-state label rows
# are not present. Failures are reported via the test assertion helpers.
run_tracking_table_checks() {
    # Section 3: Test Execution Tracking table
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Test Execution Tracking Table ==="

    assert_contains \
        "Test Execution Tracking section exists" \
        "## Test Execution Tracking"

    local TRACKING_SECTION
    TRACKING_SECTION=$(awk '
        /^## Test Execution Tracking$/ { in_section = 1; print; next }
        in_section && /^## / { exit }
        in_section { print }
    ' "$GUIDE")
    local ASSERT_GUIDE_CONTENT="$TRACKING_SECTION"

    assert_contains \
        "Tracking table header row present" \
        "| Test ID | Feature Area | Install State | Keyring State | Result | Tester | Date | Linked Issues |"

    assert_not_contains \
        "Tracking table does not use obsolete slash-separated result label" \
        "Pass""/Fail"

    # Verify every required test ID row is in the tracking table
    local TRACKING_IDS=(
        "IS-FRESH"
        "IS-UPGRADE"
        "KS-EMPTY"
        "KS-POPULATED"
        "CORE-KEY"
        "CORE-ENCDEC"
        "CORE-SIGNVERIFY"
        "CORE-KEYSERVER"
        "CORE-SETTINGS"
        "CORE-SVC-DEC"
        "CORE-SVC-SIGN"
        "CORE-BACKUP"
        "EXT-FINDER"
        "EXT-QL"
        "EXT-THUMB"
        "EXT-SHARE"
        "EXT-CROSS"
        "CROSS-E2E"
        "CROSS-BACKUP"
        "CROSS-KNOWN"
        "CROSS-SVC"
        "QA-BUGS"
    )

    local id
    for id in "${TRACKING_IDS[@]}"; do
        assert_contains \
            "Tracking table contains Test ID: $id" \
            "| $id |"
    done

    assert_tracking_row "IS-FRESH" "Fresh" "Empty"
    assert_tracking_row "IS-UPGRADE" "Upgrade" "Populated"
    assert_tracking_row "KS-EMPTY" "Fresh" "Empty"
    assert_tracking_row "KS-EMPTY" "Upgrade" "Empty"
    assert_tracking_row "KS-POPULATED" "Fresh" "Populated"
    assert_tracking_row "KS-POPULATED" "Upgrade" "Populated"

    local install_state
    local keyring_state
    for id in CORE-KEY CORE-ENCDEC CORE-SIGNVERIFY CORE-SETTINGS CORE-SVC-DEC CORE-SVC-SIGN EXT-FINDER EXT-QL EXT-THUMB EXT-CROSS CROSS-KNOWN; do
        for install_state in Fresh Upgrade; do
            for keyring_state in Empty Populated; do
                assert_tracking_row "$id" "$install_state" "$keyring_state"
            done
        done
    done

    for id in CORE-KEYSERVER CORE-BACKUP CROSS-E2E CROSS-SVC; do
        for install_state in Fresh Upgrade; do
            assert_tracking_row "$id" "$install_state" "Populated"
        done
    done

    for install_state in Fresh Upgrade; do
        for keyring_state in Populated Restored; do
            assert_tracking_row "CROSS-BACKUP" "$install_state" "$keyring_state"
        done
    done

    assert_tracking_row "EXT-SHARE" "Release candidate" "N/A"

    for keyring_state in Empty Populated Restored; do
        assert_tracking_row "QA-BUGS" "Release candidate" "$keyring_state"
    done

    local AGGREGATE_STATE_LABELS=(
        "Fresh and Upgrade"
        "Empty and Populated"
        "Fresh/Upgrade"
        "Empty/Populated"
        "Fresh & Upgrade"
        "Empty & Populated"
        "Fresh + Upgrade"
        "Empty + Populated"
        "Any required"
        "All tested states"
        "Relevant state"
        "Populated and Restored"
    )

    local label
    for label in "${AGGREGATE_STATE_LABELS[@]}"; do
        assert_not_contains \
            "Tracking table rejects aggregate state label: $label" \
            "| $label |"
    done
    unset ASSERT_GUIDE_CONTENT
}
