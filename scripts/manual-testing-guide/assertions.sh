# pgp_begin_marker prints a PGP begin marker line in the form "-----BEGIN PGP <label>-----" where <label> is the provided argument.

pgp_begin_marker() {
    printf -- '%s%s %s%s' '-----' 'BEGIN PGP' "$1" '-----'
}

# pass increments the global PASS counter and echoes a formatted "PASS" message with the provided description.
pass() {
    PASS=$((PASS + 1))
    echo "  PASS  $1"
}

# should_fail_fast checks whether the FAIL_FAST environment variable is set to a common truthy value (1, true, TRUE, yes, YES, on, ON) and returns success (exit code 0) when it is, failure (exit code 1) otherwise.
should_fail_fast() {
    case "${FAIL_FAST:-false}" in
        1|true|TRUE|yes|YES|on|ON)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# fail records a test failure: increments the global FAIL counter, appends the provided message to the FAILURES array, echoes a formatted FAIL line, and exits with status 1 when FAIL_FAST is enabled.
fail() {
    FAIL=$((FAIL + 1))
    FAILURES+=("$1")
    echo "  FAIL  $1"
    if should_fail_fast; then
        exit 1
    fi
}

# _grep_guide runs grep with the given arguments against ASSERT_GUIDE_CONTENT (when set) or the file at $GUIDE.
_grep_guide() {
    if [[ -n "${ASSERT_GUIDE_CONTENT+x}" ]]; then
        grep "$@" <<< "$ASSERT_GUIDE_CONTENT"
    else
        grep "$@" "$GUIDE"
    fi
}

# assert_contains checks whether the guide content (from ASSERT_GUIDE_CONTENT if set, otherwise the file at $GUIDE) contains the given fixed-string pattern and records a pass or fail using the provided description.
assert_contains() {
    local description="$1"
    local pattern="$2"
    if _grep_guide -qF -- "$pattern"; then
        pass "$description"
    else
        fail "$description (pattern not found: $pattern)"
    fi
}

# assert_contains_re searches for an extended-regular-expression `pattern` in `ASSERT_GUIDE_CONTENT` when that variable is set, otherwise in the file pointed to by `GUIDE`, and records a passing or failing test.
# On match it calls `pass` with the provided description; on failure it calls `fail` with the description followed by ` (regex not found: <pattern>)`.
assert_contains_re() {
    local description="$1"
    local pattern="$2"
    if _grep_guide -qE -- "$pattern"; then
        pass "$description"
    else
        fail "$description (regex not found: $pattern)"
    fi
}

# assert_not_contains verifies that a fixed-string pattern is absent from ASSERT_GUIDE_CONTENT (if set) or from the GUIDE file and records a PASS when absent or a FAIL (with message) when present.
assert_not_contains() {
    local description="$1"
    local pattern="$2"
    if _grep_guide -qF -- "$pattern"; then
        fail "$description (unexpected pattern found: $pattern)"
    else
        pass "$description"
    fi
}

# assert_count_gte checks that a fixed-string pattern appears at least a given minimum number of times in the GUIDE file and records a pass or fail.
assert_count_gte() {
    local description="$1"
    local pattern="$2"
    local min="$3"
    local count
    count=$(_grep_guide -cF -- "$pattern" 2>/dev/null || true)
    if [[ "$count" -ge "$min" ]]; then
        pass "$description (found $count, required >= $min)"
    else
        fail "$description (found $count, required >= $min for pattern: $pattern)"
    fi
}
