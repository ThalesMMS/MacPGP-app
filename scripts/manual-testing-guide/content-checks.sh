# run_document_metadata_checks verifies the manual-testing guide contains required metadata fields and formats: title, release target, document version label, a `Last updated: YYYY-MM-DD` line, and a scope reference pointing to `docs/V1_SCOPE.md`.

run_document_metadata_checks() {
    # ---------------------------------------------------------------------------
    # Section 1: Document metadata
    # ---------------------------------------------------------------------------

    echo "=== Document Metadata ==="

    assert_contains \
        "Document title is MacPGP Release QA Matrix" \
        "# MacPGP Release QA Matrix"

    assert_contains \
        "Release target line present" \
        "Release target: MacPGP v1.0 App Store build"

    assert_contains \
        "Document version line present" \
        "Document version:"

    assert_contains_re \
        "Last updated line present with YYYY-MM-DD date" \
        "^Last updated: [0-9]{4}-[0-9]{2}-[0-9]{2}$"

    assert_contains \
        "Scope reference line present" \
        "Scope reference:"

    assert_contains \
        "Scope reference points to V1_SCOPE.md" \
        "docs/V1_SCOPE.md"
}

# run_qa_signoff_checks verifies the QA Sign-Off section exists and asserts the presence of required checklist items and fields such as QA lead, Date, and Release build/archive.
run_qa_signoff_checks() {
    # Section 2: QA Sign-Off section
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== QA Sign-Off ==="

    assert_contains \
        "QA Sign-Off section exists" \
        "## QA Sign-Off"

    assert_contains \
        "QA lead reviewed scope checkbox" \
        "QA lead reviewed the release scope before testing"

    assert_contains \
        "QA lead confirmed install states checkbox" \
        "QA lead confirmed all required install states were tested"

    assert_contains \
        "QA lead confirmed keyring states checkbox" \
        "QA lead confirmed all required keyring states were tested"

    assert_contains \
        "QA lead confirmed critical findings linked checkbox" \
        "QA lead confirmed critical findings are linked as GitHub issues"

    assert_contains \
        "QA lead approved run checkbox" \
        "QA lead approved this run for release consideration"

    assert_contains \
        "QA lead field present" \
        "QA lead:"

    assert_contains \
        "Date field present in QA Sign-Off" \
        "Date:"

    assert_contains \
        "Release build/archive field present" \
        "Release build/archive:"
}

# run_content_checks_before_structure validates the manual-testing guide contains required pre-structure sections and constants (legend and bug-linking, part and prerequisite headers, technical constants and PGP markers, install/core/extension test sections, individual test-case headings, expected error messages, ShareExtension requirements, known-issue references for CROSS-KNOWN-1.2, and the Bug Tracking and Sign-Off layout).
run_content_checks_before_structure() {
    # Section 4: Legend section
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Legend and Bug Linking ==="

    assert_contains \
        "Legend section exists" \
        "## Legend and Bug Linking"

    assert_contains \
        "Legend defines Pass status" \
        "Pass: mark"

    assert_contains \
        "Legend defines Fail status" \
        "Fail: mark"

    assert_contains \
        "Legend defines Blocked status" \
        "Blocked: mark"

    assert_contains \
        "Legend defines Not run status" \
        "Not run: mark"

    assert_contains \
        "Legend defines Linked Issues format" \
        "Linked Issues:"

    assert_contains \
        "Legend defines Retests behavior" \
        "Retests:"

    # ---------------------------------------------------------------------------
    # Section 5: Required part headers
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Document Part Headers ==="

    local PART_HEADERS=(
        "## Part 1: Prerequisites"
        "## Part 2: Install State Tests"
        "## Part 3: Core App Features"
        "## Part 4: Extensions"
        "## Part 5: Cross-Cutting Scenarios"
    )
    local part_header
    for part_header in "${PART_HEADERS[@]}"; do
        assert_contains \
            "Part ${part_header#'## Part '} header exists" \
            "$part_header"
    done

    # ---------------------------------------------------------------------------
    # Section 6: Prerequisites subsections
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Prerequisites Subsections ==="

    local SUBSECTIONS=(
        "1.1 Environment"
        "1.2 Build Instructions"
        "1.3 Services Setup"
        "1.4 State Setup Checklist"
        "1.5 Keyring Reset Procedure"
        "1.6 Empty Keyring Definition"
        "1.7 Populated Keyring Definition"
    )
    local subsection
    for subsection in "${SUBSECTIONS[@]}"; do
        assert_contains \
            "Section $subsection exists" \
            "### $subsection"
    done

    # ---------------------------------------------------------------------------
    # Section 7: Critical technical constants
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Technical Constants ==="

    assert_contains \
        "App Group identifier is correct" \
        "group.com.macpgp.shared"

    assert_contains \
        "Primary keyring path is correct" \
        "~/Library/Application Support/MacPGP/Keyring/"

    assert_contains \
        "Extension-visible keyring projection path is correct" \
        "~/Library/Group Containers/group.com.macpgp.shared/keys.pgp"

    assert_contains \
        "Reset keyring launch argument documented" \
        "--reset-keyring"

    assert_contains \
        "Destructive reset warning documented" \
        "Destructive reset warning:"

    assert_contains \
        "Release app bundle variable documented" \
        'APP_BUNDLE="${APP_BUNDLE:-./build/Release/MacPGP.app}"'

    assert_contains \
        "Services flush command documented" \
        "/System/Library/CoreServices/pbs -flush"

    assert_contains \
        "PGP MESSAGE example marker documented for encryption output" \
        "BEGIN PGP MESSAGE (example marker)"

    assert_contains \
        "PGP SIGNED MESSAGE example marker documented for sign output" \
        "BEGIN PGP SIGNED MESSAGE (example marker)"

    assert_contains \
        "PGP PUBLIC KEY BLOCK example marker documented" \
        "BEGIN PGP PUBLIC KEY BLOCK (example marker)"

    assert_contains \
        "PGP PRIVATE KEY BLOCK example marker documented" \
        "BEGIN PGP PRIVATE KEY BLOCK (example marker)"

    assert_contains \
        "PGP SIGNATURE example marker documented" \
        "BEGIN PGP SIGNATURE (example marker)"

    local pgp_label
    for pgp_label in "MESSAGE" "SIGNED MESSAGE" "SIGNATURE" "PUBLIC KEY BLOCK" "PRIVATE KEY BLOCK"; do
        assert_not_contains \
            "Guide does not contain exact PGP $pgp_label delimiter" \
            "$(pgp_begin_marker "$pgp_label")"
    done

    assert_not_contains \
        "Guide does not hard-code Debug app bundle path" \
        "./build/""Debug/MacPGP.app"

    assert_contains \
        "Encrypted backup file header format documented" \
        "MACPGP-ENC-V1"

    # ---------------------------------------------------------------------------
    # Section 8: Install State test sections present
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Install State Test Sections ==="

    local INSTALL_SECTIONS=(
        "IS-FRESH:Fresh Install"
        "IS-UPGRADE:Upgrade Install"
    )
    local section
    for section in "${INSTALL_SECTIONS[@]}"; do
        local id="${section%%:*}" title="${section#*:}"
        assert_contains "$id section header present" "### $id: $title"
    done

    # ---------------------------------------------------------------------------
    # Section 9: Core feature test sections present
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Core Feature Test Sections ==="

    local CORE_SECTIONS=(
        "CORE-KEY:Key Management"
        "CORE-ENCDEC:Encryption and Decryption"
        "CORE-SIGNVERIFY:Sign and Verify Screens"
        "CORE-KEYSERVER:Keyserver Operations"
        "CORE-SETTINGS:Settings and Preferences"
        "CORE-SVC-DEC:Decrypt Services"
        "CORE-SVC-SIGN:Sign Services"
        "CORE-BACKUP:Key Backup and Recovery"
    )
    for section in "${CORE_SECTIONS[@]}"; do
        local id="${section%%:*}" title="${section#*:}"
        assert_contains "$id section header present" "### $id: $title"
    done

    assert_contains \
        "General settings localization check covers main-window strings" \
        "Primary main-window strings display in the selected language after relaunch."

    assert_contains \
        "General settings localization check covers menu text" \
        "Menu item text displays in the selected language after relaunch."

    assert_contains \
        "General settings localization check covers Services labels" \
        "Services menu labels display in the selected language"

    assert_contains \
        "General settings localization check covers extension-facing strings" \
        "Extension-facing strings display in the selected language"

    # ---------------------------------------------------------------------------
    # Section 10: Extension test sections present
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Extension Test Sections ==="

    local EXT_SECTIONS=(
        "EXT-FINDER:FinderSyncExtension"
        "EXT-QL:QuickLookExtension"
        "EXT-THUMB:ThumbnailExtension"
        "EXT-SHARE:ShareExtension"
        "EXT-CROSS:Cross-Extension Integration"
    )
    for section in "${EXT_SECTIONS[@]}"; do
        local id="${section%%:*}" title="${section#*:}"
        assert_contains "$id section header present" "### $id: $title"
    done

    # ---------------------------------------------------------------------------
    # Section 11: Key individual test case headers
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Individual Test Case Headers ==="

    assert_contains \
        "CORE-KEY-1.1 through 1.3 grouped RSA generation test present" \
        "#### CORE-KEY-1.1 through 1.3: Generate RSA Key (2048, 3072, and 4096 Bits)"

    assert_contains \
        "CORE-KEY RSA 2048-bit size documented" \
        "2048 bits"

    assert_contains \
        "CORE-KEY RSA 3072-bit size documented" \
        "3072 bits"

    assert_contains \
        "CORE-KEY RSA 4096-bit size documented" \
        "4096 bits"

    local test_case prefix num label
    for test_case in \
        "CORE-SVC-DEC:1.1:Basic Decryption" \
        "CORE-SVC-DEC:1.2:Wrong Passphrase" \
        "CORE-SVC-DEC:1.3:Invalid PGP Message" \
        "CORE-SVC-DEC:1.4:No Secret Keys" \
        "CORE-SVC-DEC:1.5:No Text Selected" \
        "CORE-SVC-DEC:1.6:Cancel Operation" \
        "CORE-SVC-SIGN:1.1:Basic Signing" \
        "CORE-SVC-SIGN:1.2:Wrong Passphrase" \
        "CORE-SVC-SIGN:1.3:No Secret Keys" \
        "CORE-SVC-SIGN:1.4:No Text Selected" \
        "CORE-SVC-SIGN:1.5:Cancel Operation" \
        "CORE-BACKUP:5.1:Create Unencrypted Backup" \
        "CORE-BACKUP:5.2:Create Encrypted Backup" \
        "CORE-BACKUP:6.1:Restore Unencrypted Backup" \
        "CORE-BACKUP:6.2:Restore Encrypted Backup" \
        "CORE-BACKUP:7.1:Generate Paper Backup" \
        "CORE-BACKUP:7.2:Paper Backup for Large Key" \
        "CORE-BACKUP:8.1:Backup Reminder Settings" \
        "CORE-BACKUP:8.2:Backup Reminder Logic" \
        "CORE-BACKUP:9.2:Invalid Backup File Handling" \
        "CORE-BACKUP:9.3:Corrupted Encrypted Backup"
    do
        prefix="${test_case%%:*}"
        num="${test_case#*:}"; num="${num%%:*}"
        label="${test_case##*:}"
        assert_contains \
            "$prefix-$num $label present" \
            "#### $prefix-$num: $label"
    done

    assert_contains \
        "EXT-SHARE-1.1 Release Bundle Embeds ShareExtension present" \
        "#### EXT-SHARE-1.1: Release Bundle Embeds ShareExtension"

    assert_contains \
        "EXT-SHARE-1.2 Share-Sheet Encryption Flow present" \
        "#### EXT-SHARE-1.2: Share-Sheet Encryption Flow"

    assert_contains \
        "EXT-SHARE-1.3 Release Guardrail Script present" \
        "#### EXT-SHARE-1.3: Release Guardrail Script"

    assert_contains \
        "CROSS-E2E-1.1 Full Two-Key Round Trip present" \
        "### CROSS-E2E-1.1: Full Two-Key Round Trip"

    assert_contains \
        "CROSS-BACKUP-1.1 Backup Delete Restore Revalidate present" \
        "### CROSS-BACKUP-1.1: Backup, Delete, Restore, and Revalidate"

    assert_contains \
        "CROSS-KNOWN-1.2 Existing Issue Verification Checklist present" \
        "### CROSS-KNOWN-1.2: Existing Issue Verification Checklist"

    # ---------------------------------------------------------------------------
    # Section 12: Expected error message strings referenced in test cases
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Expected Error Messages ==="

    assert_contains \
        "Decryption failed error message documented" \
        "Decryption failed"

    assert_contains \
        "No secret keys available error message documented" \
        "No secret keys available"

    assert_contains \
        "No text selected error message documented" \
        "No text selected"

    assert_contains \
        "Invalid PGP message error message documented" \
        "Invalid PGP message"

    assert_contains \
        "Signing failed error message documented" \
        "Signing failed"

    assert_contains \
        "Invalid backup file format error message documented" \
        "Invalid backup file format"

    # ---------------------------------------------------------------------------
    # Section 13: ShareExtension requirements
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== ShareExtension Requirements ==="

    assert_contains \
        "FinderSyncExtension.appex expected present in bundle" \
        "FinderSyncExtension.appex"

    assert_contains \
        "QuickLookExtension.appex expected present in bundle" \
        "QuickLookExtension.appex"

    assert_contains \
        "ThumbnailExtension.appex expected present in bundle" \
        "ThumbnailExtension.appex"

    assert_contains \
        "ShareExtension.appex expected present in bundle" \
        "\`ShareExtension.appex\` is present."

    assert_contains \
        "ShareExtension share-sheet flow expected" \
        "The share sheet presents the MacPGP encryption UI."

    assert_contains \
        "Guardrail script reference present" \
        "scripts/check-shareextension-in-release.sh"

    assert_contains \
        "ShareExtension v1.0 scope issue #49 referenced" \
        "#49"

    # ---------------------------------------------------------------------------
    # Section 14: Known issue references in CROSS-KNOWN-1.2 table
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Known Issue References ==="

    local known_issues_section
    known_issues_section=$(awk '
        /^### CROSS-KNOWN-1.2: Existing Issue Verification Checklist$/ { in_section = 1; print; next }
        in_section && /^#{1,3} / { exit }
        in_section { print }
    ' "$GUIDE")

    local ASSERT_GUIDE_CONTENT="$known_issues_section"
    local KNOWN_ISSUES=("#4" "#5" "#9" "#10" "#16" "#43" "#48" "#49")
    local issue
    for issue in "${KNOWN_ISSUES[@]}"; do
        assert_contains \
            "Known issue $issue is referenced in the guide" \
            "| \`$issue\` |"
    done
    unset ASSERT_GUIDE_CONTENT

    # ---------------------------------------------------------------------------
    # Section 15: Bug Tracking and Sign-Off sections
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Bug Tracking and Sign-Off ==="

    assert_contains \
        "Bug Tracking and Sign-Off section exists" \
        "## Bug Tracking and Sign-Off"

    assert_contains \
        "Bugs Found subsection exists" \
        "### Bugs Found"

    assert_contains \
        "Bugs Found table header present" \
        "| Issue Number | Test ID | Description | Severity | Linked GitHub Issue |"

    assert_contains \
        "Known Issues Verification subsection exists" \
        "### Known Issues Verification"

    assert_contains \
        "Known Issues Verification table header present" \
        "| Known Issue Ref | Test ID | Expected Current Behavior or Workaround | Result | Follow-Up |"

    assert_contains \
        "Filing New Bugs subsection exists" \
        "### Filing New Bugs"

    assert_contains \
        "Bug filing template Summary field present" \
        "**Summary**"

    assert_contains \
        "Bug filing template Current repo evidence field present" \
        "**Current repo evidence**"

    assert_contains \
        "Bug filing template What needs to happen field present" \
        "**What needs to happen**"

    assert_contains \
        "Bug filing template Acceptance criteria field present" \
        "**Acceptance criteria**"

    assert_contains \
        "Final Release QA Sign-Off section exists" \
        "### Final Release QA Sign-Off"

    assert_contains \
        "Final sign-off: All critical paths pass checkbox" \
        "All critical paths pass."

    assert_contains \
        "Final sign-off: ShareExtension release flow verified checkbox" \
        "ShareExtension release flow verified."

    assert_contains \
        "Final sign-off: QA lead approval checkbox" \
        "QA lead approval recorded with date."
}

# run_content_checks_after_structure verifies services checklists, the Services troubleshooting cross-reference, and required bug-filing and final sign-off notes are present in the guide.
run_content_checks_after_structure() {
    # Section 18: Services verification checklist completeness
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Services Verification Checklists ==="

    assert_contains \
        "Decrypt Service verification checklist header present" \
        "#### Decrypt Service"

    assert_contains \
        "Sign Service verification checklist header present" \
        "#### Sign Service"

    assert_contains \
        "System Integration checklist header present" \
        "#### System Integration"

    # ---------------------------------------------------------------------------
    # Section 19: Services troubleshooting reference
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Services Troubleshooting Reference ==="

    assert_contains \
        "Services troubleshooting points to Services Setup" \
        "For Services troubleshooting, see Section 1.3 (Services Setup)."

    # ---------------------------------------------------------------------------
    # Section 20: Bug filing rules and final sign-off notes
    # ---------------------------------------------------------------------------

    echo ""
    echo "=== Bug Filing Rules and Final Sign-Off Notes ==="

    assert_contains \
        "Bug filing rules section exists" \
        "Bug filing rules:"

    assert_contains \
        "Final sign-off requires empty and populated keyring states" \
        "Empty Keyring and Populated Keyring states tested."
}
