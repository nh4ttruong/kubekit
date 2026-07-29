#!/bin/bash

GREEN=$(tput setaf 2)
BLUE=$(tput setaf 4)
RED=$(tput setaf 1)
RESET=$(tput sgr0)

usage() {
    echo "Usage: kc [context-name]"
    echo "       kc -l"
    echo "       kc -m <kubeconfig> [-n <name>] [--set-current]"
    echo "       kc -e <context> -n <name>"
    echo "       kc -h"
    echo
    echo "Options:"
    echo "  context-name   Switch to the specified context"
    echo "  -m, --merge    Merge clusters, contexts and users from a kubeconfig into ~/.kube/config"
    echo "  -e, --edit     Rename an existing context (with its cluster and user) in ~/.kube/config"
    echo "  -n, --name     Rename the imported/edited cluster, context and user to <name>"
    echo "  --set-current  Set current context to the merged kubeconfig's current context"
    echo "  -l, --list     List all available contexts"
    echo "  -h, --help     Show this help message"
}

option_help() {
    case "$1" in
        -m|--merge|--merge=*)
            echo "Usage: kc -m <kubeconfig> [-n <name>] [--set-current]"
            echo "  <kubeconfig>  Path to the kubeconfig file to import"
            echo "  Example: kc -m ~/Downloads/prod.yaml -n prod --set-current"
            ;;
        -e|--edit|--edit=*)
            echo "Usage: kc -e <context> -n <name>"
            echo "  <context>     Existing context to rename, run 'kc -l' to list them"
            echo "  Example: kc -e arn:aws:eks:ap-southeast-1:123456789012:cluster/prod -n prod"
            ;;
        -n|--name|--name=*)
            echo "Usage: kc -m <kubeconfig> -n <name>"
            echo "       kc -e <context> -n <name>"
            echo "  <name>        New name for the cluster, context and user (no spaces)"
            echo "  Example: kc -e old-ugly-context -n prod"
            ;;
        --set-current)
            echo "Usage: kc -m <kubeconfig> --set-current"
            echo "  --set-current only applies when merging a kubeconfig"
            ;;
    esac
}

die() {
    echo "${RED}ERROR: ${RESET}$1" >&2
    exit 1
}

# Same as die, but follows the error with the usage block for the given option.
die_option() {
    echo "${RED}ERROR: ${RESET}$2" >&2
    option_help "$1" >&2
    exit 1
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

get_context_ref() {
    local kubeconfig="$1"
    local context="$2"
    local field="$3"

    kubectl config view --kubeconfig "$kubeconfig" --raw \
        -o "jsonpath={range .contexts[*]}{.name}{\"\\t\"}{.context.${field}}{\"\\n\"}{end}" |
        awk -F'\t' -v ctx="$context" '$1 == ctx { print $2 }'
}

validate_name() {
    local name="$1"

    [[ "$name" =~ [[:space:]] ]] && die_option "-n" "--name must not contain whitespace: ${name}"
    return 0
}

# Escape a name for use as a sed pattern / replacement.
sed_lhs() { printf '%s' "$1" | sed 's#[][\.*^$/&]#\\&#g'; }
sed_rhs() { printf '%s' "$1" | sed 's#[\/&]#\\&#g'; }

# Rewrite cluster/context/user names on stdin. Input must be canonical kubeconfig
# YAML (`kubectl config view --raw`), so every name line is fully anchored.
rename_entries() {
    local new_name="$1"
    local old_context="$2"
    local old_cluster="$3"
    local old_user="$4"
    local replacement script

    # Entry names appear either as "  name: x" (clusters, contexts) or
    # "- name: x" (users), depending on field order in the serialized YAML.
    replacement=$(sed_rhs "$new_name")
    script="s/^\\([- ] \\)name: $(sed_lhs "$old_context")\$/\\1name: ${replacement}/"
    script="${script};s/^\\([- ] \\)name: $(sed_lhs "$old_cluster")\$/\\1name: ${replacement}/"
    script="${script};s/^\\([- ] \\)name: $(sed_lhs "$old_user")\$/\\1name: ${replacement}/"
    script="${script};s/^    cluster: $(sed_lhs "$old_cluster")\$/    cluster: ${replacement}/"
    script="${script};s/^    user: $(sed_lhs "$old_user")\$/    user: ${replacement}/"
    script="${script};s/^current-context: $(sed_lhs "$old_context")\$/current-context: ${replacement}/"

    sed "$script"
}

# Backup the target, then move tmp_file into place with 600 permissions.
install_kubeconfig() {
    local tmp_file="$1"
    local target="$2"
    local backup_file=""

    if [ -f "$target" ]; then
        backup_file="${target}.bak.$(date +%Y%m%d%H%M%S)"
        if ! cp "$target" "$backup_file" || ! chmod 600 "$backup_file"; then
            rm -f "$tmp_file"
            die "Failed to create backup: ${backup_file}"
        fi
    fi

    if ! chmod 600 "$tmp_file" || ! mv "$tmp_file" "$target"; then
        rm -f "$tmp_file"
        die "Failed to write kubeconfig: ${target}"
    fi

    if [ -n "$backup_file" ]; then
        echo "[+] Backup created: ${BLUE}${backup_file}${RESET}"
    fi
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

# One "old -> new" line per renamed entry, ready for print_list.
rename_mapping() {
    local new_name="$1"
    local old_context="$2"
    local old_cluster="$3"
    local old_user="$4"

    [ -n "$old_cluster" ] && printf '%-8s %s -> %s\n' "cluster:" "$old_cluster" "${GREEN}${new_name}${RESET}"
    [ -n "$old_context" ] && printf '%-8s %s -> %s\n' "context:" "$old_context" "${GREEN}${new_name}${RESET}"
    [ -n "$old_user" ] && printf '%-8s %s -> %s\n' "user:" "$old_user" "${GREEN}${new_name}${RESET}"
    return 0
}

# Writes a renamed copy of the source kubeconfig to the global RENAME_TMP,
# and its "old -> new" summary to RENAME_SUMMARY.
rename_source() {
    local source="$1"
    local new_name="$2"
    local old_context old_cluster old_user

    old_context=$(get_config_names "$source" "contexts")
    if [ "$(printf '%s\n' "$old_context" | grep -c .)" -ne 1 ]; then
        die_option "-n" "--name requires the source kubeconfig to contain exactly one context."
    fi

    old_cluster=$(get_context_ref "$source" "$old_context" "cluster")
    old_user=$(get_context_ref "$source" "$old_context" "user")

    RENAME_TMP=$(mktemp)
    trap 'rm -f "$RENAME_TMP"' EXIT

    if ! kubectl config view --kubeconfig "$source" --raw --flatten |
        rename_entries "$new_name" "$old_context" "$old_cluster" "$old_user" > "$RENAME_TMP"; then
        die "Failed to rename entries in ${source}."
    fi

    validate_kubeconfig "$RENAME_TMP" "Renamed kubeconfig" || exit 1
    RENAME_SUMMARY=$(rename_mapping "$new_name" "$old_context" "$old_cluster" "$old_user")
}

merge_kubeconfig() {
    local source="$1"
    local set_current="${2:-false}"
    local new_name="${3:-}"
    local target="${HOME}/.kube/config"
    local target_dir source_clusters source_contexts source_users source_current tmp_file

    if [ -z "$source" ]; then
        die_option "-m" "Missing kubeconfig path for --merge."
    fi

    if [ ! -f "$source" ]; then
        die_option "-m" "Kubeconfig file not found: ${source}"
    fi

    validate_kubeconfig "$source" "Source kubeconfig" || exit 1

    if [ -n "$new_name" ]; then
        rename_source "$source" "$new_name"
        source="$RENAME_TMP"
    fi

    source_clusters=$(get_config_names "$source" "clusters")
    source_contexts=$(get_config_names "$source" "contexts")
    source_users=$(get_config_names "$source" "users")
    source_current=$(kubectl config view --kubeconfig "$source" -o 'jsonpath={.current-context}')

    if [ -z "$source_clusters" ] || [ -z "$source_contexts" ]; then
        die "Source kubeconfig must contain at least one cluster and one context."
    fi

    if [ "$set_current" = true ] && [ -z "$source_current" ]; then
        die_option "--set-current" "--set-current requires the source kubeconfig to have a current-context."
    fi

    target_dir=$(dirname "$target")
    if ! mkdir -p "$target_dir"; then
        die "Failed to create kubeconfig directory: ${target_dir}"
    fi

    validate_kubeconfig "$target" "Target kubeconfig" || exit 1

    check_duplicate_entries "$source" "$target" "clusters" "clusters" || exit 1
    check_duplicate_entries "$source" "$target" "contexts" "contexts" || exit 1
    check_duplicate_entries "$source" "$target" "users" "users" || exit 1

    tmp_file=$(mktemp "${target_dir}/config.merge.XXXXXX")

    if ! KUBECONFIG="${target}:${source}" kubectl config view --raw --flatten > "$tmp_file"; then
        rm -f "$tmp_file"
        die "Failed to merge kubeconfig files."
    fi

    if [ "$set_current" = true ]; then
        if ! kubectl --kubeconfig "$tmp_file" config use-context "$source_current" >/dev/null 2>&1; then
            rm -f "$tmp_file"
            die "Failed to set current context to ${source_current}."
        fi
    fi

    validate_kubeconfig "$tmp_file" "Merged kubeconfig" || {
        rm -f "$tmp_file"
        exit 1
    }

    install_kubeconfig "$tmp_file" "$target"

    echo "[+] Merged kubeconfig into ${GREEN}${target}${RESET}"
    if [ -n "${RENAME_SUMMARY:-}" ]; then
        print_list "Renamed on import" "$RENAME_SUMMARY"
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

rename_existing_context() {
    local old_context="$1"
    local new_name="$2"
    local target="${HOME}/.kube/config"
    local old_cluster old_user tmp_file section current

    [ -f "$target" ] || die "Kubeconfig not found: ${target}"
    validate_kubeconfig "$target" "Kubeconfig" || exit 1

    if ! get_config_names "$target" "contexts" | grep -qxF "$old_context"; then
        die_option "-e" "Context not found in ${target}: ${old_context}"
    fi

    if [ "$old_context" = "$new_name" ]; then
        echo "${BLUE}INFO: ${RESET}Context is already named ${new_name}. Nothing to do."
        return 0
    fi

    for section in clusters contexts users; do
        if get_config_names "$target" "$section" | grep -qxF "$new_name"; then
            die_option "-n" "Name already used by an existing entry in ${target}: ${new_name}"
        fi
    done

    old_cluster=$(get_context_ref "$target" "$old_context" "cluster")
    old_user=$(get_context_ref "$target" "$old_context" "user")

    tmp_file=$(mktemp "$(dirname "$target")/config.edit.XXXXXX")
    if ! kubectl config view --kubeconfig "$target" --raw |
        rename_entries "$new_name" "$old_context" "$old_cluster" "$old_user" > "$tmp_file"; then
        rm -f "$tmp_file"
        die "Failed to rename ${old_context}."
    fi

    validate_kubeconfig "$tmp_file" "Renamed kubeconfig" || {
        rm -f "$tmp_file"
        exit 1
    }

    install_kubeconfig "$tmp_file" "$target"

    echo "[+] Updated kubeconfig: ${GREEN}${target}${RESET}"
    print_list "Renamed entries" "$(rename_mapping "$new_name" "$old_context" "$old_cluster" "$old_user")"

    current=$(kubectl config view --kubeconfig "$target" -o 'jsonpath={.current-context}')
    if [ "$current" = "$new_name" ]; then
        echo "[+] Current context: ${GREEN}${new_name}${RESET}"
    elif [ -n "$current" ]; then
        echo "${BLUE}INFO: ${RESET}Current context was preserved. Use 'kc ${new_name}' to switch when ready."
    else
        echo "${BLUE}INFO: ${RESET}Current context is not set. Set using 'kc ${new_name}'."
    fi
    return 0
}

require_value() {
    if [ -z "$2" ] || [[ "$2" == -* ]]; then
        die_option "$1" "$1 requires ${3}."
    fi
}

main() {
    local mode="" merge_file="" edit_context="" new_name="" context="" set_current=false

    check_kubectl

    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage; return 0 ;;
            -l|--list) mode="list"; shift ;;
            -m|--merge) require_value "$1" "${2:-}" "a kubeconfig path"; merge_file="$2"; mode="merge"; shift 2 ;;
            --merge=*) merge_file="${1#*=}"; require_value "--merge" "$merge_file" "a kubeconfig path"; mode="merge"; shift ;;
            -e|--edit) require_value "$1" "${2:-}" "a context name"; edit_context="$2"; mode="edit"; shift 2 ;;
            --edit=*) edit_context="${1#*=}"; require_value "--edit" "$edit_context" "a context name"; mode="edit"; shift ;;
            -n|--name) require_value "$1" "${2:-}" "a new name"; new_name="$2"; shift 2 ;;
            --name=*) new_name="${1#*=}"; require_value "--name" "$new_name" "a new name"; shift ;;
            --set-current) set_current=true; shift ;;
            -*)
                echo "${RED}ERROR: ${RESET}Unknown option: $1" >&2
                usage >&2
                exit 1
                ;;
            *)
                [ -z "$context" ] || die "Too many arguments: '${context}' and '$1'."
                context="$1"
                shift
                ;;
        esac
    done

    [ -n "$new_name" ] && validate_name "$new_name"

    case "$mode" in
        list)
            list_contexts
            ;;
        merge)
            [ -z "$context" ] || die_option "-m" "Unexpected argument: ${context}"
            merge_kubeconfig "$merge_file" "$set_current" "$new_name"
            ;;
        edit)
            [ -z "$context" ] || die_option "-e" "Unexpected argument: ${context}"
            [ -n "$new_name" ] || die_option "-e" "--edit requires --name <new-name> to rename to."
            [ "$set_current" = false ] || die_option "--set-current" "--set-current cannot be combined with --edit."
            rename_existing_context "$edit_context" "$new_name"
            ;;
        *)
            [ "$set_current" = false ] || die_option "--set-current" "--set-current can only be used with --merge."
            [ -z "$new_name" ] || die_option "-n" "--name can only be used with --merge or --edit."
            if [ -z "$context" ]; then
                list_contexts
            else
                switch_context "$context"
            fi
            ;;
    esac
}

main "$@"
