#!/bin/bash

GREEN=$(tput setaf 2)
BLUE=$(tput setaf 4)
RED=$(tput setaf 1)
RESET=$(tput sgr0)

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    SUDO="sudo"
fi

info() {
    echo "${BLUE}INFO: ${RESET}$1"
}

error() {
    echo "${RED}ERROR: ${RESET}$1" >&2
}

append_if_missing() {
    local line="$1"
    local file="$2"

    touch "$file"
    if ! grep -Fqx "$line" "$file"; then
        printf '%s\n' "$line" >> "$file"
    fi

    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        chown "$SUDO_USER" "$file" 2>/dev/null || true
    fi
}

detect_os() {
    case "$(uname -s)" in
        Linux*)
            echo "linux"
            ;;
        Darwin*)
            echo "darwin"
            ;;
        *)
            error "Unsupported OS: $(uname -s)"
            exit 1
            ;;
    esac
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)
            echo "amd64"
            ;;
        aarch64|arm64)
            echo "arm64"
            ;;
        *)
            error "Unsupported architecture: $(uname -m)"
            exit 1
            ;;
    esac
}

install_bash_completion() {
    if command -v apt-get &> /dev/null; then
        if ! dpkg -l | grep -q bash-completion; then
            $SUDO apt-get update
            $SUDO apt-get install -y bash-completion
        fi
    elif command -v yum &> /dev/null; then
        if ! rpm -q bash-completion &> /dev/null; then
            $SUDO yum install -y bash-completion
        fi
    elif command -v dnf &> /dev/null; then
        if ! rpm -q bash-completion &> /dev/null; then
            $SUDO dnf install -y bash-completion
        fi
    elif command -v brew &> /dev/null; then
        if ! brew list bash-completion &> /dev/null; then
            brew install bash-completion
        fi
    else
        error "Unsupported package manager. Please install bash-completion manually."
        exit 1
    fi
}

check_tool_installed() {
    if command -v "$1" &>/dev/null; then
        info "$1 is already installed."
        return 0
    fi

    return 1
}

install_binary() {
    local binary_path="$1"
    local binary_name="$2"

    $SUDO install -m 0755 "$binary_path" "/usr/local/bin/$binary_name"
}

lookup_user_field() {
    local user="$1"
    local field="$2"
    local value=""

    if [ -z "$user" ]; then
        return 1
    fi

    if command -v getent >/dev/null 2>&1; then
        value=$(getent passwd "$user" | awk -F: -v field="$field" '{print $field}')
    elif command -v dscl >/dev/null 2>&1; then
        case "$field" in
            6)
                value=$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
                ;;
            7)
                value=$(dscl . -read "/Users/$user" UserShell 2>/dev/null | awk '{print $2}')
                ;;
        esac
    fi

    if [ -n "$value" ]; then
        printf '%s\n' "$value"
        return 0
    fi

    return 1
}

resolve_target_home() {
    local home_dir=""

    if [ -n "${KUBEKIT_HOME:-}" ]; then
        printf '%s\n' "$KUBEKIT_HOME"
        return
    fi

    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        home_dir=$(lookup_user_field "$SUDO_USER" 6 || true)
    fi

    if [ -z "$home_dir" ]; then
        home_dir="$HOME"
    fi

    printf '%s\n' "$home_dir"
}

resolve_target_shell() {
    local shell_path=""

    if [ -n "${KUBEKIT_SHELL:-}" ]; then
        printf '%s\n' "$KUBEKIT_SHELL"
        return
    fi

    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        shell_path=$(lookup_user_field "$SUDO_USER" 7 || true)
    fi

    if [ -z "$shell_path" ] && { [[ "${SHELL:-}" == *"zsh"* ]] || [[ "${SHELL:-}" == *"bash"* ]]; }; then
        shell_path="$SHELL"
    fi

    if [ -z "$shell_path" ]; then
        shell_path="${SHELL:-}"
    fi

    printf '%s\n' "$shell_path"
}

detect_shell_type() {
    local shell_path="$1"

    case "$shell_path" in
        *zsh*)
            echo "zsh"
            ;;
        *bash*)
            echo "bash"
            ;;
        *)
            return 1
            ;;
    esac
}

shell_rc_path() {
    local shell_type="$1"
    local home_dir="$2"

    case "$shell_type" in
        zsh)
            printf '%s\n' "${home_dir}/.zshrc"
            ;;
        bash)
            printf '%s\n' "${home_dir}/.bashrc"
            ;;
        *)
            return 1
            ;;
    esac
}

extract_json_tag_name() {
    local url="$1"
    local raw

    raw=$(curl -fsSL "$url")
    if command -v jq >/dev/null 2>&1; then
        printf '%s\n' "$raw" | jq -r '.tag_name // empty'
    else
        printf '%s\n' "$raw" | grep -m1 '"tag_name":' | sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/'
    fi
}

validate_version() {
    local version="$1"
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]]; then
        return 1
    fi
    return 0
}

normalize_version() {
    local version="$1"
    version="${version#v}"
    echo "$version"
}

install_kubectl() {
    local force_update="${1:-false}"
    local requested_version="${2:-}"
    if [ "$force_update" != true ] && check_tool_installed kubectl; then
        return
    fi

    local os arch
    os=$(detect_os)
    arch=$(detect_arch)

    local stable_version
    if [ -n "$requested_version" ]; then
        stable_version="$requested_version"
    else
        stable_version=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
    fi
    if [ -z "$stable_version" ]; then
        error "Failed to determine latest kubectl version."
        exit 1
    fi
    if [[ "$stable_version" != v* ]]; then
        stable_version="v${stable_version}"
    fi

    info "Installing kubectl ${stable_version}..."
    curl -fsSLO "https://dl.k8s.io/release/${stable_version}/bin/${os}/${arch}/kubectl"
    chmod +x kubectl
    install_binary "./kubectl" "kubectl"
    rm -f kubectl
}

install_helm() {
    local force_update="${1:-false}"
    local requested_version="${2:-}"
    if [ "$force_update" != true ] && check_tool_installed helm; then
        return
    fi

    local os arch version tmp_dir
    os=$(detect_os)
    arch=$(detect_arch)

    if [ -n "$requested_version" ]; then
        version="$requested_version"
    else
        version=$(extract_json_tag_name "https://api.github.com/repos/helm/helm/releases/latest")
        version=$(normalize_version "$version")
    fi
    if [ -z "$version" ] || ! validate_version "$version"; then
        error "Failed to determine latest Helm version."
        exit 1
    fi

    info "Installing helm v${version}..."
    tmp_dir=$(mktemp -d)
    curl -fsSL "https://get.helm.sh/helm-v${version}-${os}-${arch}.tar.gz" -o "${tmp_dir}/helm.tar.gz"
    tar -xzf "${tmp_dir}/helm.tar.gz" -C "$tmp_dir"
    install_binary "${tmp_dir}/${os}-${arch}/helm" "helm"
    rm -rf "$tmp_dir"
}

install_kustomize() {
    local force_update="${1:-false}"
    local requested_version="${2:-}"
    if [ "$force_update" != true ] && check_tool_installed kustomize; then
        return
    fi

    local os arch version kustomize_tag_prefix kustomize_tag kustomize_archive tmp_dir
    os=$(detect_os)
    arch=$(detect_arch)

    if [ -n "$requested_version" ]; then
        version="$requested_version"
    else
        version=$(extract_json_tag_name "https://api.github.com/repos/kubernetes-sigs/kustomize/releases/latest")
        version=${version#kustomize/}
        version=$(normalize_version "$version")
    fi
    if [ -z "$version" ] || ! validate_version "$version"; then
        error "Failed to determine latest Kustomize version."
        exit 1
    fi

    # Kustomize release tags are formatted as "kustomize/vX.Y.Z"; the slash must be URL-encoded.
    kustomize_tag_prefix="kustomize%2Fv"
    kustomize_tag="${kustomize_tag_prefix}${version}"
    kustomize_archive="kustomize_v${version}_${os}_${arch}.tar.gz"

    info "Installing kustomize ${version}..."
    tmp_dir=$(mktemp -d)
    curl -fsSL "https://github.com/kubernetes-sigs/kustomize/releases/download/${kustomize_tag}/${kustomize_archive}" -o "${tmp_dir}/kustomize.tar.gz"
    tar -xzf "${tmp_dir}/kustomize.tar.gz" -C "$tmp_dir"
    install_binary "${tmp_dir}/kustomize" "kustomize"
    rm -rf "$tmp_dir"
}

configure_tool_completion() {
    local shell_rc="$1"
    local shell_type="$2"
    local tool="$3"

    if ! command -v "$tool" >/dev/null 2>&1; then
        return
    fi

    if [ "$shell_type" = "zsh" ]; then
        append_if_missing "source <($tool completion zsh)" "$shell_rc"
    elif [ "$shell_type" = "bash" ]; then
        append_if_missing "source <($tool completion bash)" "$shell_rc"
    fi
}

configure_kubectl_short_alias_completion() {
    local shell_rc="$1"
    local shell_type="$2"

    if [ "$shell_type" = "zsh" ]; then
        append_if_missing "alias k=kubectl" "$shell_rc"
        append_if_missing "compdef __start_kubectl k" "$shell_rc"
    elif [ "$shell_type" = "bash" ]; then
        append_if_missing "alias k=kubectl" "$shell_rc"
        append_if_missing "complete -o default -F __start_kubectl k" "$shell_rc"
    fi
}

enable_cli_autocompletion() {
    local shell_path shell_rc shell_type target_home install_k_short_alias="${1:-true}"

    shell_path=$(resolve_target_shell)
    target_home=$(resolve_target_home)

    if ! shell_type=$(detect_shell_type "$shell_path"); then
        error "Unsupported shell (${shell_path:-unknown}). Please configure autocompletion manually."
        return
    fi

    shell_rc=$(shell_rc_path "$shell_type" "$target_home")

    if [ "$shell_type" = "zsh" ]; then
        append_if_missing "autoload -Uz compinit" "$shell_rc"
        append_if_missing "compinit" "$shell_rc"
    elif [ "$shell_type" = "bash" ]; then
        install_bash_completion
    fi

    info "Configuring kubectl, helm and kustomize autocompletion for ${shell_type}..."
    configure_tool_completion "$shell_rc" "$shell_type" kubectl
    configure_tool_completion "$shell_rc" "$shell_type" helm
    configure_tool_completion "$shell_rc" "$shell_type" kustomize
    if [ "$install_k_short_alias" = true ]; then
        configure_kubectl_short_alias_completion "$shell_rc" "$shell_type"
    fi

    info "Reload your shell config to use completion: source ${shell_rc}"
}

install_kc_kn() {
    local script_dir
    script_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"

    if [ -f "${script_dir}/kc.sh" ] && [ -f "${script_dir}/kn.sh" ]; then
        $SUDO rm -f /usr/local/bin/kn /usr/local/bin/kc
        chmod +x "${script_dir}/kc.sh" "${script_dir}/kn.sh"
        $SUDO cp -f "${script_dir}/kc.sh" /usr/local/bin/kc
        $SUDO cp -f "${script_dir}/kn.sh" /usr/local/bin/kn

        info "kc and kn aliases are installed."
    else
        info "Downloading kc.sh and kn.sh from repository..."
        curl -fsSL "https://github.com/nh4ttruong/kubekit/raw/main/bin/kc.sh" -o kc.sh
        curl -fsSL "https://github.com/nh4ttruong/kubekit/raw/main/bin/kn.sh" -o kn.sh
        chmod +x kc.sh kn.sh
        $SUDO mv kc.sh /usr/local/bin/kc
        $SUDO mv kn.sh /usr/local/bin/kn
    fi
}

enable_kc_kn_autocompletion() {
    local shell_path shell_rc shell_type script_dir completion_dir target_home
    script_dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
    completion_dir="$( cd "${script_dir}/../completion" > /dev/null 2>&1 && pwd )"
    shell_path=$(resolve_target_shell)
    target_home=$(resolve_target_home)

    if ! shell_type=$(detect_shell_type "$shell_path"); then
        error "Unsupported shell (${shell_path:-unknown}). Please configure autocompletion manually."
        return
    fi

    shell_rc=$(shell_rc_path "$shell_type" "$target_home")

    if [ "$shell_type" = "bash" ]; then
        info "Configuring kc & kn autocompletion for bash..."
        if [ -n "$completion_dir" ] && [ -f "${completion_dir}/_bash_kn" ] && [ -f "${completion_dir}/_bash_kc" ]; then
            $SUDO cp -f "${completion_dir}/_bash_kn" /etc/bash_completion.d/_kn
            $SUDO cp -f "${completion_dir}/_bash_kc" /etc/bash_completion.d/_kc
        else
            $SUDO curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/completion/_bash_kn -o /etc/bash_completion.d/_kn
            $SUDO curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/completion/_bash_kc -o /etc/bash_completion.d/_kc
        fi

        append_if_missing "source /etc/bash_completion" "$shell_rc"
        info "Reload your shell config to use completion: source ${shell_rc}"
    elif [ "$shell_type" = "zsh" ]; then
        info "Configuring kc & kn autocompletion for zsh..."
        $SUDO mkdir -p /usr/local/share/zsh/site-functions

        if [ -n "$completion_dir" ] && [ -f "${completion_dir}/_zsh_kn" ] && [ -f "${completion_dir}/_zsh_kc" ]; then
            $SUDO cp -f "${completion_dir}/_zsh_kn" /usr/local/share/zsh/site-functions/_kn
            $SUDO cp -f "${completion_dir}/_zsh_kc" /usr/local/share/zsh/site-functions/_kc
        else
            $SUDO curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/completion/_zsh_kn -o /usr/local/share/zsh/site-functions/_kn
            $SUDO curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/completion/_zsh_kc -o /usr/local/share/zsh/site-functions/_kc
        fi

        append_if_missing 'fpath=($fpath /usr/local/share/zsh/site-functions)' "$shell_rc"
        info "Reload your shell config to use completion: source ${shell_rc}"
    fi
}

get_tool_version() {
    local tool="$1"
    local version=""
    local raw=""

    case "$tool" in
        kubectl)
            version=$(kubectl version --client -o yaml 2>/dev/null | awk '/gitVersion:/ {print $2; exit}')
            if [ -z "$version" ]; then
                raw=$(kubectl version --client=true 2>/dev/null)
                version=$(echo "$raw" | sed -n 's/.*GitVersion:"\([^"]*\)".*/\1/p' | head -n1)
            fi
            if [ -z "$version" ]; then
                version=$(kubectl version --client --short 2>/dev/null | awk '{print $3}' | head -n1)
            fi
            ;;
        helm)
            version=$(helm version --template='{{.Version}}' 2>/dev/null)
            if [ -z "$version" ]; then
                raw=$(helm version 2>/dev/null)
                version=$(echo "$raw" | sed -n 's/.*Version:"\([^"]*\)".*/\1/p' | head -n1)
            fi
            if [ -z "$version" ]; then
                version=$(helm version --short 2>/dev/null | head -n1)
            fi
            ;;
        kustomize)
            version=$(kustomize version --short 2>/dev/null | head -n1)
            if [ -z "$version" ]; then
                raw=$(kustomize version 2>/dev/null | tr -d '{}')
                version=$(echo "$raw" | sed -n 's/.*\(v[0-9][0-9A-Za-z.\-]*\).*/\1/p' | head -n1)
            fi
            if [ -z "$version" ]; then
                version=$(kustomize version 2>/dev/null | awk '{print $1}' | head -n1)
            fi
            ;;
        *)
            version="-"
            ;;
    esac

    if [ -z "$version" ]; then
        version="unknown"
    fi

    echo "$version"
}

print_tools_summary() {
    local tool installed version
    local tools=("kubectl" "helm" "kustomize" "kc" "kn")

    info "Installed tools summary:"
    printf "%-12s %-10s %s\n" "Tool" "Installed" "Version"
    printf "%-12s %-10s %s\n" "------------" "----------" "------------------------------"

    for tool in "${tools[@]}"; do
        if command -v "$tool" >/dev/null 2>&1; then
            installed="yes"
            version=$(get_tool_version "$tool")
        else
            installed="no"
            version="-"
        fi
        printf "%-12s %-10s %s\n" "$tool" "$installed" "$version"
    done
}

usage() {
    cat <<'USAGE'
Usage: ./bin/install.sh [options]

Options:
  -a, --alias      Install aliases (default behavior; flag retained for compatibility)
  -u, --update TOOL Update one tool: kubectl|helm|kustomize|all
      --version VERSION Version for --update (single tool only, accepts 1.2.3 or v1.2.3)
      --no-aliases Skip alias setup for kc/kn and kubectl short alias k
      --no-kubectl Skip kubectl installation
      --no-helm    Skip helm installation
      --no-kustomize Skip kustomize installation
  -h, --help       Show this help message

Environment:
  KUBEKIT_SHELL    Override detected shell path, for example /bin/zsh
  KUBEKIT_HOME     Override target home directory for shell rc updates
USAGE
}

main() {
    local install_aliases=true
    local install_kubectl_tool=true
    local install_helm_tool=true
    local install_kustomize_tool=true
    local update_tool=""
    local requested_version=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -a|--alias)
                install_aliases=true
                shift
                ;;
            -u|--update)
                if [ -z "${2:-}" ] || [[ "${2:-}" == -* ]]; then
                    error "--update requires a tool name: kubectl|helm|kustomize|all"
                    exit 1
                fi
                update_tool="$2"
                shift 2
                ;;
            --update=*)
                update_tool="${1#*=}"
                shift
                ;;
            --version)
                if [ -z "${2:-}" ] || [[ "${2:-}" == -* ]]; then
                    error "--version requires a value (for example: 3.16.4)"
                    exit 1
                fi
                requested_version="$2"
                shift 2
                ;;
            --version=*)
                requested_version="${1#*=}"
                shift
                ;;
            --no-aliases)
                install_aliases=false
                shift
                ;;
            --no-kubectl)
                install_kubectl_tool=false
                shift
                ;;
            --no-helm)
                install_helm_tool=false
                shift
                ;;
            --no-kustomize)
                install_kustomize_tool=false
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    if [ -n "$requested_version" ]; then
        requested_version=$(normalize_version "$requested_version")
        if ! validate_version "$requested_version"; then
            error "Invalid version format: ${requested_version}. Expected semantic version like 1.2.3"
            exit 1
        fi
    fi

    if [ -n "$update_tool" ]; then
        case "$update_tool" in
            kubectl)
                install_kubectl true "$requested_version"
                ;;
            helm)
                install_helm true "$requested_version"
                ;;
            kustomize)
                install_kustomize true "$requested_version"
                ;;
            all)
                if [ -n "$requested_version" ]; then
                    error "--version cannot be used with --update all. Specify a single tool (kubectl, helm, or kustomize)."
                    exit 1
                fi
                install_kubectl true
                install_helm true
                install_kustomize true
                ;;
            *)
                error "Unknown tool for --update: ${update_tool}. Use kubectl|helm|kustomize|all."
                exit 1
                ;;
        esac
        print_tools_summary
        exit 0
    fi

    if [ "$install_kubectl_tool" = true ]; then
        install_kubectl
    fi
    if [ "$install_helm_tool" = true ]; then
        install_helm
    fi
    if [ "$install_kustomize_tool" = true ]; then
        install_kustomize
    fi
    if [ "$install_aliases" = true ]; then
        enable_cli_autocompletion
    else
        enable_cli_autocompletion false
    fi

    if [ "$install_aliases" = true ]; then
        install_kc_kn
        enable_kc_kn_autocompletion
    fi

    print_tools_summary
}

main "$@"
