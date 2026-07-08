#!/bin/bash

GREEN=$(tput setaf 2)
BLUE=$(tput setaf 4)
RED=$(tput setaf 1)
RESET=$(tput sgr0)

usage() {
    echo "Usage: kc [context-name]"
    echo "       kc -l"
    echo "       kc -m <kubeconfig> [--set-current]"
    echo "       kc --merge <kubeconfig> [--set-current]"
    echo "       kc -h"
    echo
    echo "Options:"
    echo "  context-name   Switch to the specified context"
    echo "  -m, --merge    Merge clusters, contexts and users from a kubeconfig into ~/.kube/config"
    echo "  --set-current  Set current context to the merged kubeconfig's current context"
    echo "  -l, --list     List all available contexts"
    echo "  -h, --help     Show this help message"
}

check_kubectl() {
    if ! command -v kubectl &> /dev/null; then
        echo "${RED}ERROR: ${RESET}kubectl is not installed." >&2
        exit 1
    fi
}

list_contexts() {
    all_contexts=$(kubectl config get-contexts -o name)
    current_context=$(kubectl config current-context)

    if [ -z "$current_context" ]; then
        echo "${BLUE}INFO: ${RESET}Current context is not set. Set using 'kc <context>'."
        echo "$all_contexts"
    else
        current_context_line_number=$(echo "$all_contexts" | grep -n -w "$current_context" | cut -d':' -f1)
        if [ -n "$current_context_line_number" ]; then
            echo "$all_contexts" | sed "$current_context_line_number s/.*/${GREEN}&${RESET}/"
            echo "[+] Current context: ${GREEN}${current_context}${RESET}"
        else
            echo "$all_contexts"
            echo "${RED}ERROR: ${RESET}Current context '$current_context' is not in the list of contexts."
        fi
    fi
}

switch_context() {
    if kubectl config use-context "$1" &> /dev/null; then
        echo "[+] Switched to context: ${GREEN}${1}${RESET}"
    else
        echo "${RED}ERROR: ${RESET}Failed to switch context to ${RED}$1${RESET}" >&2
    fi
}

get_config_names() {
    local kubeconfig="$1"
    local section="$2"

    kubectl config view --kubeconfig "$kubeconfig" --raw -o "jsonpath={range .${section}[*]}{.name}{\"\\n\"}{end}"
}

print_list() {
    local label="$1"
    local values="$2"

    echo "[+] ${label}:"
    if [ -n "$values" ]; then
        printf '%s\n' "$values" | sed 's/^/    - /'
    else
        echo "    - (none)"
    fi
}

check_duplicate_entries() {
    local source="$1"
    local target="$2"
    local section="$3"
    local label="$4"
    local source_names target_names duplicates

    source_names=$(mktemp)
    target_names=$(mktemp)

    get_config_names "$source" "$section" | sort -u > "$source_names"
    get_config_names "$target" "$section" | sort -u > "$target_names"
    duplicates=$(comm -12 "$source_names" "$target_names")

    rm -f "$source_names" "$target_names"

    if [ -n "$duplicates" ]; then
        echo "${RED}ERROR: ${RESET}Duplicate ${label} already exist in ~/.kube/config:" >&2
        printf '%s\n' "$duplicates" | sed 's/^/  - /' >&2
        return 1
    fi

    return 0
}

validate_kubeconfig() {
    local kubeconfig="$1"
    local description="$2"

    if ! kubectl config view --kubeconfig "$kubeconfig" >/dev/null 2>&1; then
        echo "${RED}ERROR: ${RESET}${description} is not a valid kubeconfig: ${kubeconfig}" >&2
        return 1
    fi

    return 0
}

merge_kubeconfig() {
    local source="$1"
    local set_current="${2:-false}"
    local target="${HOME}/.kube/config"
    local target_dir source_clusters source_contexts source_users source_current tmp_file backup_file

    if [ -z "$source" ]; then
        echo "${RED}ERROR: ${RESET}Missing kubeconfig path for --merge." >&2
        exit 1
    fi

    if [ ! -f "$source" ]; then
        echo "${RED}ERROR: ${RESET}Kubeconfig file not found: ${source}" >&2
        exit 1
    fi

    validate_kubeconfig "$source" "Source kubeconfig" || exit 1

    source_clusters=$(get_config_names "$source" "clusters")
    source_contexts=$(get_config_names "$source" "contexts")
    source_users=$(get_config_names "$source" "users")
    source_current=$(kubectl config view --kubeconfig "$source" -o 'jsonpath={.current-context}')

    if [ -z "$source_clusters" ] || [ -z "$source_contexts" ]; then
        echo "${RED}ERROR: ${RESET}Source kubeconfig must contain at least one cluster and one context." >&2
        exit 1
    fi

    if [ "$set_current" = true ] && [ -z "$source_current" ]; then
        echo "${RED}ERROR: ${RESET}--set-current requires the source kubeconfig to have a current-context." >&2
        exit 1
    fi

    target_dir=$(dirname "$target")
    if ! mkdir -p "$target_dir"; then
        echo "${RED}ERROR: ${RESET}Failed to create kubeconfig directory: ${target_dir}" >&2
        exit 1
    fi

    validate_kubeconfig "$target" "Target kubeconfig" || exit 1

    check_duplicate_entries "$source" "$target" "clusters" "clusters" || exit 1
    check_duplicate_entries "$source" "$target" "contexts" "contexts" || exit 1
    check_duplicate_entries "$source" "$target" "users" "users" || exit 1

    tmp_file=$(mktemp "${target_dir}/config.merge.XXXXXX")
    backup_file=""

    if ! KUBECONFIG="${target}:${source}" kubectl config view --raw --flatten > "$tmp_file"; then
        rm -f "$tmp_file"
        echo "${RED}ERROR: ${RESET}Failed to merge kubeconfig files." >&2
        exit 1
    fi

    if [ "$set_current" = true ]; then
        if ! kubectl --kubeconfig "$tmp_file" config use-context "$source_current" >/dev/null 2>&1; then
            rm -f "$tmp_file"
            echo "${RED}ERROR: ${RESET}Failed to set current context to ${source_current}." >&2
            exit 1
        fi
    fi

    validate_kubeconfig "$tmp_file" "Merged kubeconfig" || {
        rm -f "$tmp_file"
        exit 1
    }

    if [ -f "$target" ]; then
        backup_file="${target}.bak.$(date +%Y%m%d%H%M%S)"
        if ! cp "$target" "$backup_file"; then
            rm -f "$tmp_file"
            echo "${RED}ERROR: ${RESET}Failed to create backup: ${backup_file}" >&2
            exit 1
        fi
        if ! chmod 600 "$backup_file"; then
            rm -f "$tmp_file"
            echo "${RED}ERROR: ${RESET}Failed to secure backup permissions: ${backup_file}" >&2
            exit 1
        fi
    fi

    if ! chmod 600 "$tmp_file"; then
        rm -f "$tmp_file"
        echo "${RED}ERROR: ${RESET}Failed to secure merged kubeconfig permissions." >&2
        exit 1
    fi

    if ! mv "$tmp_file" "$target"; then
        rm -f "$tmp_file"
        echo "${RED}ERROR: ${RESET}Failed to write merged kubeconfig: ${target}" >&2
        exit 1
    fi

    echo "[+] Merged kubeconfig into ${GREEN}${target}${RESET}"
    if [ -n "$backup_file" ]; then
        echo "[+] Backup created: ${BLUE}${backup_file}${RESET}"
    fi
    print_list "Imported clusters" "$source_clusters"
    print_list "Imported contexts" "$source_contexts"
    print_list "Imported users" "$source_users"
    if [ "$set_current" = true ]; then
        echo "[+] Current context: ${GREEN}${source_current}${RESET}"
    elif [ -n "$source_current" ]; then
        echo "${BLUE}INFO: ${RESET}Current context was preserved. Use 'kc ${source_current}' to switch when ready."
    else
        echo "${BLUE}INFO: ${RESET}Current context was preserved."
    fi
}

main() {
    local merge_file set_current

    check_kubectl

    if [ "$1" == "-h" ] || [ "$1" == "--help" ]; then
        usage
    elif [ "$1" == "-l" ] || [ "$1" == "--list" ]; then
        list_contexts
    elif [ "$1" == "-m" ] || [ "$1" == "--merge" ]; then
        merge_file="$2"
        set_current=false

        if [ -z "$merge_file" ] || [[ "$merge_file" == -* ]]; then
            echo "${RED}ERROR: ${RESET}--merge requires a kubeconfig path." >&2
            exit 1
        fi

        shift 2
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --set-current)
                    set_current=true
                    shift
                    ;;
                *)
                    echo "${RED}ERROR: ${RESET}Unknown merge option: $1" >&2
                    usage
                    exit 1
                    ;;
            esac
        done

        merge_kubeconfig "$merge_file" "$set_current"
    elif [[ "$1" == --merge=* ]]; then
        merge_file="${1#*=}"
        set_current=false
        shift

        while [[ $# -gt 0 ]]; do
            case "$1" in
                --set-current)
                    set_current=true
                    shift
                    ;;
                *)
                    echo "${RED}ERROR: ${RESET}Unknown merge option: $1" >&2
                    usage
                    exit 1
                    ;;
            esac
        done

        merge_kubeconfig "$merge_file" "$set_current"
    elif [ "$1" == "--set-current" ]; then
        echo "${RED}ERROR: ${RESET}--set-current can only be used with --merge." >&2
        exit 1
    elif [ -z "$1" ]; then
        list_contexts
    elif [ -n "$2" ]; then
        echo "${RED}ERROR: ${RESET}Too many arguments." >&2
        usage
        exit 1
    else
        switch_context "$1"
    fi
}

main "$@"
