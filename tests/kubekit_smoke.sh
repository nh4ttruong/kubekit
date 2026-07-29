#!/usr/bin/env bash
set -euo pipefail

export TERM="${TERM:-xterm}"

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
KC="${REPO_ROOT}/bin/kc.sh"
KN="${REPO_ROOT}/bin/kn.sh"
INSTALLER="${REPO_ROOT}/bin/install.sh"
REAL_KUBECTL="$(command -v kubectl)"
unset KUBECONFIG

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

assert_eq() {
    local expected="$1"
    local actual="$2"
    local message="$3"

    if [ "$actual" != "$expected" ]; then
        fail "${message}: expected '${expected}', got '${actual}'"
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="$3"

    if [[ "$haystack" != *"$needle"* ]]; then
        fail "${message}: missing '${needle}'"
    fi
}

assert_file_exists() {
    local path="$1"
    local message="$2"

    if [ ! -f "$path" ]; then
        fail "${message}: ${path}"
    fi
}

file_mode() {
    local path="$1"

    stat -c '%a' "$path" 2>/dev/null || stat -f '%Lp' "$path"
}

file_hash() {
    local path="$1"

    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$path" | awk '{print $1}'
    else
        shasum -a 256 "$path" | awk '{print $1}'
    fi
}

make_kubeconfig() {
    local file="$1"
    local cluster="$2"
    local user="$3"
    local context="$4"
    local namespace="${5:-}"
    local set_context_args=(--cluster="$cluster" --user="$user")

    if [ -n "$namespace" ]; then
        set_context_args+=(--namespace="$namespace")
    fi

    kubectl --kubeconfig "$file" config set-cluster "$cluster" --server="https://${cluster}.example.com" --insecure-skip-tls-verify=true >/dev/null
    kubectl --kubeconfig "$file" config set-credentials "$user" --token="${user}-token" >/dev/null
    kubectl --kubeconfig "$file" config set-context "$context" "${set_context_args[@]}" >/dev/null
    kubectl --kubeconfig "$file" config use-context "$context" >/dev/null
}

backup_count() {
    local kube_dir="$1"

    find "$kube_dir" -name 'config.bak.*' -type f | wc -l | tr -d ' '
}

current_context() {
    local kubeconfig="$1"

    kubectl --kubeconfig "$kubeconfig" config current-context 2>/dev/null || true
}

current_namespace() {
    local kubeconfig="$1"

    kubectl --kubeconfig "$kubeconfig" config view --minify --output 'jsonpath={..namespace}'
}

test_installer_help() {
    local output

    output="$(bash "$INSTALLER" --help)"
    assert_contains "$output" "Usage: ./bin/install.sh" "installer help should mention bin path"
}

test_kc_context_list_and_switch() {
    local tmp home target output current

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    mkdir -p "${home}/.kube"
    make_kubeconfig "$target" "old-cluster" "old-user" "old-context"
    make_kubeconfig "$target" "new-cluster" "new-user" "new-context"
    kubectl --kubeconfig "$target" config use-context old-context >/dev/null

    output="$(HOME="$home" "$KC" --list)"
    assert_contains "$output" "old-context" "kc list should include existing context"
    assert_contains "$output" "new-context" "kc list should include second context"

    HOME="$home" "$KC" new-context >/dev/null
    current="$(current_context "$target")"
    assert_eq "new-context" "$current" "kc should switch context"

    rm -rf "$tmp"
}

test_kc_merge_into_empty_home() {
    local tmp home target source mode current

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    source="${tmp}/source.yaml"
    mkdir -p "$home"
    make_kubeconfig "$source" "new-cluster" "new-user" "new-context"

    HOME="$home" "$KC" --merge "$source" >/dev/null
    assert_file_exists "$target" "kc merge should create target kubeconfig"

    current="$(current_context "$target")"
    mode="$(file_mode "$target")"
    assert_eq "new-context" "$current" "kc merge should preserve source current context when target is empty"
    assert_eq "600" "$mode" "kc merge should secure target kubeconfig permissions"

    rm -rf "$tmp"
}

test_kc_merge_preserves_current_and_rejects_duplicates() {
    local tmp home target source current before_hash after_hash backups duplicate_rc

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    source="${tmp}/source.yaml"
    mkdir -p "${home}/.kube"
    make_kubeconfig "$target" "old-cluster" "old-user" "old-context"
    make_kubeconfig "$source" "new-cluster" "new-user" "new-context"

    HOME="$home" "$KC" --merge "$source" >/dev/null
    current="$(current_context "$target")"
    backups="$(backup_count "${home}/.kube")"
    assert_eq "old-context" "$current" "kc merge should preserve existing current context"
    assert_eq "1" "$backups" "kc merge should create one backup"

    before_hash="$(file_hash "$target")"
    set +e
    HOME="$home" "$KC" --merge "$source" >/tmp/kubekit-duplicate.out 2>/tmp/kubekit-duplicate.err
    duplicate_rc="$?"
    set -e
    after_hash="$(file_hash "$target")"

    if [ "$duplicate_rc" -eq 0 ]; then
        fail "kc merge should reject duplicate kubeconfig entries"
    fi
    assert_eq "$before_hash" "$after_hash" "duplicate merge should not modify target kubeconfig"
    assert_contains "$(cat /tmp/kubekit-duplicate.err)" "Duplicate clusters" "duplicate merge should explain the conflict"
    rm -f /tmp/kubekit-duplicate.out /tmp/kubekit-duplicate.err

    rm -rf "$tmp"
}

test_kc_merge_set_current_and_invalid_source() {
    local tmp home target source bad current before_hash after_hash invalid_rc

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    source="${tmp}/source.yaml"
    bad="${tmp}/bad.yaml"
    mkdir -p "${home}/.kube"
    make_kubeconfig "$target" "old-cluster" "old-user" "old-context"
    make_kubeconfig "$source" "new-cluster" "new-user" "new-context"

    HOME="$home" "$KC" --merge "$source" --set-current >/dev/null
    current="$(current_context "$target")"
    assert_eq "new-context" "$current" "kc merge --set-current should switch to source current context"

    before_hash="$(file_hash "$target")"
    printf 'not: [valid' > "$bad"
    set +e
    HOME="$home" "$KC" --merge "$bad" >/tmp/kubekit-invalid.out 2>/tmp/kubekit-invalid.err
    invalid_rc="$?"
    set -e
    after_hash="$(file_hash "$target")"

    if [ "$invalid_rc" -eq 0 ]; then
        fail "kc merge should reject invalid source kubeconfig"
    fi
    assert_eq "$before_hash" "$after_hash" "invalid source should not modify target kubeconfig"
    assert_contains "$(cat /tmp/kubekit-invalid.err)" "not a valid kubeconfig" "invalid source should explain validation failure"
    rm -f /tmp/kubekit-invalid.out /tmp/kubekit-invalid.err

    rm -rf "$tmp"
}

config_names() {
    local kubeconfig="$1"
    local section="$2"

    kubectl config view --kubeconfig "$kubeconfig" --raw \
        -o "jsonpath={range .${section}[*]}{.name}{\"\\n\"}{end}" | sort | tr '\n' ' '
}

test_kc_merge_with_name_renames_entries() {
    local tmp home target source ugly rc

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    source="${tmp}/source.yaml"
    ugly="arn:aws:eks:ap-1:123:cluster/auto.generated"
    mkdir -p "$home"
    make_kubeconfig "$source" "$ugly" "$ugly" "$ugly"

    HOME="$home" "$KC" --merge "$source" --name prod-sg --set-current >/dev/null
    assert_eq "prod-sg " "$(config_names "$target" clusters)" "merge --name should rename the cluster"
    assert_eq "prod-sg " "$(config_names "$target" contexts)" "merge --name should rename the context"
    assert_eq "prod-sg " "$(config_names "$target" users)" "merge --name should rename the user"
    assert_eq "prod-sg" "$(current_context "$target")" "merge --name --set-current should use the new name"

    make_kubeconfig "$source" "second-cluster" "second-user" "second-context"
    set +e
    HOME="$home" "$KC" --merge "$source" --name multi >/dev/null 2>/tmp/kubekit-multi.err
    rc="$?"
    set -e
    if [ "$rc" -eq 0 ]; then
        fail "merge --name should reject sources with multiple contexts"
    fi
    assert_contains "$(cat /tmp/kubekit-multi.err)" "exactly one context" "multi-context rename should explain the limit"
    rm -f /tmp/kubekit-multi.err

    rm -rf "$tmp"
}

test_kc_edit_renames_existing_context() {
    local tmp home target rc

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    mkdir -p "${home}/.kube"
    make_kubeconfig "$target" "keep-cluster" "keep-user" "keep-context"
    make_kubeconfig "$target" "ugly-cluster" "ugly-user" "ugly-context"
    kubectl --kubeconfig "$target" config use-context ugly-context >/dev/null

    HOME="$home" "$KC" --edit ugly-context --name nice >/dev/null
    assert_eq "keep-cluster nice " "$(config_names "$target" clusters)" "edit should rename only the target cluster"
    assert_eq "keep-context nice " "$(config_names "$target" contexts)" "edit should rename only the target context"
    assert_eq "keep-user nice " "$(config_names "$target" users)" "edit should rename only the target user"
    assert_eq "nice" "$(current_context "$target")" "edit should follow the renamed current context"
    assert_eq "1" "$(backup_count "${home}/.kube")" "edit should create one backup"

    set +e
    HOME="$home" "$KC" --edit nice --name keep-context >/dev/null 2>/tmp/kubekit-edit.err
    rc="$?"
    set -e
    if [ "$rc" -eq 0 ]; then
        fail "edit should reject a name that already exists"
    fi
    assert_contains "$(cat /tmp/kubekit-edit.err)" "already used" "edit collision should explain the conflict"
    rm -f /tmp/kubekit-edit.err

    rm -rf "$tmp"
}

test_kn_list_and_switch_with_mocked_namespaces() {
    local tmp home target mock_bin real_kubectl_quoted output namespace

    tmp="$(mktemp -d)"
    home="${tmp}/home"
    target="${home}/.kube/config"
    mock_bin="${tmp}/bin"
    mkdir -p "${home}/.kube" "$mock_bin"
    make_kubeconfig "$target" "mock-cluster" "mock-user" "mock-context" "dev"

    printf -v real_kubectl_quoted '%q' "$REAL_KUBECTL"
    cat > "${mock_bin}/kubectl" <<MOCK
#!/usr/bin/env bash
REAL_KUBECTL=${real_kubectl_quoted}

if [ "\${1:-}" = "get" ] && [ "\${2:-}" = "ns" ]; then
    if [ -z "\${3:-}" ]; then
        printf 'NAME STATUS AGE\\n'
        printf 'default Active 10d\\n'
        printf 'dev Active 10d\\n'
        printf 'prod Active 10d\\n'
        exit 0
    fi

    case "\$3" in
        default|dev|prod)
            printf 'NAME STATUS AGE\\n'
            printf '%s Active 10d\\n' "\$3"
            exit 0
            ;;
        *)
            exit 1
            ;;
    esac
fi

exec "\$REAL_KUBECTL" "\$@"
MOCK
    chmod +x "${mock_bin}/kubectl"

    output="$(PATH="${mock_bin}:$PATH" HOME="$home" "$KN" --list)"
    assert_contains "$output" "default" "kn list should include default namespace"
    assert_contains "$output" "dev" "kn list should include current namespace"
    assert_contains "$output" "prod" "kn list should include prod namespace"

    PATH="${mock_bin}:$PATH" HOME="$home" "$KN" prod >/dev/null
    namespace="$(current_namespace "$target")"
    assert_eq "prod" "$namespace" "kn should switch namespace on current context"

    rm -rf "$tmp"
}

main() {
    [ -x "$KC" ] || fail "kc script should be executable"
    [ -x "$KN" ] || fail "kn script should be executable"

    test_installer_help
    test_kc_context_list_and_switch
    test_kc_merge_into_empty_home
    test_kc_merge_preserves_current_and_rejects_duplicates
    test_kc_merge_set_current_and_invalid_source
    test_kc_merge_with_name_renames_entries
    test_kc_edit_renames_existing_context
    test_kn_list_and_switch_with_mocked_namespaces

    echo "All KubeKit smoke tests passed."
}

main "$@"
