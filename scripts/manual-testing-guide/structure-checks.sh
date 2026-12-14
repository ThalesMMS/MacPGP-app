# assert_current_test_block_structure validates a test-case block's Steps/Expected counts, increments TEST_BLOCK_COUNT/STEPS_COUNT/EXPECTED_COUNT, and emits a pass when counts are both at least 1 and equal or a fail reporting the header and counts otherwise.

assert_current_test_block_structure() {
    local header="$1"
    local steps_count="$2"
    local expected_count="$3"

    [[ -z "$header" ]] && return

    TEST_BLOCK_COUNT=$((TEST_BLOCK_COUNT + 1))
    STEPS_COUNT=$((STEPS_COUNT + steps_count))
    EXPECTED_COUNT=$((EXPECTED_COUNT + expected_count))

    if [[ "$steps_count" -ge 1 && "$expected_count" -ge 1 && "$steps_count" -eq "$expected_count" ]]; then
        pass "Test block has paired Steps/Expected sections: $header"
    else
        fail "Test block has unpaired Steps/Expected sections: $header (Steps=$steps_count, Expected=$expected_count)"
    fi
}

# run_structure_checks validates the structure and checklist formatting of the manual testing guide referenced by $GUIDE.
#
# It verifies there are no pre-checked checklist items (`- [x]`/`- [X]`, including indented items), asserts the guide contains at least 50 unchecked checklist entries (`- [ ]`), parses test-case blocks identified by headers matching `^#{3,4}[[:space:]][^:]*[0-9][^:]*:`, and ensures each block contains matching counts of `**Steps:**` and `**Expected:**` sections as well as overall totals matching across the file; results are reported via the script's pass/fail helpers.
run_structure_checks() {
    # Section 16: Checklist format integrity
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Checklist Format Integrity ==="

    # All checklist items must use unchecked "- [ ]" format since this is a
    # template guide; no items should be pre-checked with "- [x]",
    # including nested checklist items with leading whitespace.
    local CHECKED_COUNT
    CHECKED_COUNT=$(grep -cE '^[[:space:]]*- \[[xX]\]' "$GUIDE" 2>/dev/null || true)
    if [[ "$CHECKED_COUNT" -eq 0 ]]; then
        pass "No checklist items are pre-checked (all use '- [ ]' unchecked format)"
    else
        fail "Found $CHECKED_COUNT pre-checked checklist items ('- [x]') in guide template"
    fi

    # Document should have a substantial number of unchecked checklist items
    assert_count_gte \
        "Guide contains at least 50 unchecked checklist items" \
        "- [ ]" \
        50

    # ---------------------------------------------------------------------------
    # Section 17: Steps and Expected headers format
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Test Case Structure ==="

    # Every test case block must have matching Steps and Expected sections.
    local TEST_HEADER_RE='^#{3,4}[[:space:]][^:]*[0-9][^:]*:'
    local TEST_BLOCK_COUNT=0
    local STEPS_COUNT=0
    local EXPECTED_COUNT=0
    local CURRENT_TEST_HEADER=""
    local CURRENT_STEPS_COUNT=0
    local CURRENT_EXPECTED_COUNT=0
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ $TEST_HEADER_RE ]]; then
            assert_current_test_block_structure "$CURRENT_TEST_HEADER" "$CURRENT_STEPS_COUNT" "$CURRENT_EXPECTED_COUNT"
            CURRENT_TEST_HEADER="$line"
            CURRENT_STEPS_COUNT=0
            CURRENT_EXPECTED_COUNT=0
            continue
        fi

        if [[ -n "$CURRENT_TEST_HEADER" ]]; then
            case "$line" in
                "**Steps:**")
                    CURRENT_STEPS_COUNT=$((CURRENT_STEPS_COUNT + 1))
                    ;;
                "**Expected:**")
                    CURRENT_EXPECTED_COUNT=$((CURRENT_EXPECTED_COUNT + 1))
                    ;;
            esac
        fi
    done < "$GUIDE"

    assert_current_test_block_structure "$CURRENT_TEST_HEADER" "$CURRENT_STEPS_COUNT" "$CURRENT_EXPECTED_COUNT"

    if [[ "$TEST_BLOCK_COUNT" -ge 1 ]]; then
        pass "Guide contains test-case blocks (found $TEST_BLOCK_COUNT)"
    else
        fail "Guide contains no test-case blocks"
    fi

    if [[ "$STEPS_COUNT" -eq "$EXPECTED_COUNT" ]]; then
        pass "Total Steps and Expected section counts match (Steps=$STEPS_COUNT, Expected=$EXPECTED_COUNT)"
    else
        fail "Total Steps and Expected section counts differ (Steps=$STEPS_COUNT, Expected=$EXPECTED_COUNT)"
    fi
}
