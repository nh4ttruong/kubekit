# KubeKit - Fast Kubernetes Tools Installation & Operation

Managing Kubernetes clusters, contexts, and namespaces can be time-consuming. But fear not! I’ve got you covered with KubeKit smart tools: `kubectl` (with `k` alias), `helm`, `kustomize`, `kc`, and `kn`. These tools will streamline your workflow and make your life easier.

## Motivation

There are many awesome Kubernetes tools like [kubectx](https://github.com/ahmetb/kubectx) and [k9s](https://k9scli.io/). I built KubeKit for a simpler path: keep a traditional CLI workflow, reduce setup complexity, and make daily Kubernetes operations fast and efficient.

## Usage

Once installed, you can use KubeKit to enhance your Kubernetes workflow:

- Use `k` as short version of `kubectl`
- Use `helm` for chart/package operations
- Use `kustomize` for manifest customization
- Use `kc` to manage Kubernetes contexts:
  - `kc`: List available contexts
  - `kc <context-name>`: Switch to the specified context
  - `kc --merge <kubeconfig>`: Merge clusters, contexts, and users from another kubeconfig into `~/.kube/config`
  - `kc --merge <kubeconfig> --set-current`: Merge and switch to the source kubeconfig's current context
  - `kc --merge <kubeconfig> --name <name>`: Merge and rename the imported cluster, context and user to `<name>`
  - `kc --edit <context> --name <name>`: Rename an existing context (with its cluster and user) in `~/.kube/config`
- Use `kn` to manage Kubernetes namespaces:
  - `kn`: List available namespaces
  - `kn <namespace-name>`: Switch to the specified namespace

For more information on KubeKit usage, refer to run `kc -h` and `kn -h` for help.

## Installation

Install everything (core CLI tools + aliases `k`, `kc`, `kn`) with auto-completion:
```bash
curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | bash
```

> [!NOTE]
> Run the installer with `bash`, even on macOS where your interactive shell is usually `zsh`.
> The script uses `sudo` internally only for the privileged file copies and configures completion for your login shell automatically.

### Options
- Install only core CLI tools (skip aliases `k`, `kc`, `kn`):
  ```bash
  curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | bash -s -- --no-aliases
  ```

- Skip specific tools when needed:
  ```bash
  curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | bash -s -- --no-kubectl
  curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | bash -s -- --no-helm --no-kustomize
  ```

- Update version for specific tool:
  ```bash
  curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | bash -s -- --update <tool> # kubectl, helm, kustomize
  ```

- Override shell detection when needed:
  ```bash
  curl -fsSL https://github.com/nh4ttruong/kubekit/raw/main/bin/install.sh | KUBEKIT_SHELL=/bin/zsh bash
  ```

### Manual
Manual install from repository:
```bash
git clone https://github.com/nh4ttruong/kubekit.git
cd kubekit
bash ./bin/install.sh
```

> [!NOTE]  
> The installer automatically installs missing `kubectl`, `helm`, and `kustomize` binaries on Linux/macOS and configures shell completion for them.  
> By default, aliases `k`, `kc`, and `kn` are installed with their completion setup.  
> After each install/update run, the installer prints a summary table showing tool installation status and detected versions.  

## Features

- `k` or `kubectl`: The official `kubectl` tool made by [Official Kubernetes](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/), you also could use `k` as its short version. They come with intelligent auto-completion! Just hit <TAB> to see the magic happen.
- `helm`: Kubernetes package manager with shell auto-completion.
- `kustomize`: Native Kubernetes configuration customization tool with shell auto-completion.
- `kc`: Easily switch between cluster contexts with a shorter alias `kc`. Type `kc` instead of the full command to get all contexts with current highlighting context. 
- `kc --merge`: Safely import a downloaded kubeconfig into `~/.kube/config`. KubeKit validates the source, rejects duplicate clusters/contexts/users by default, creates a timestamped backup, and preserves your current context unless `--set-current` is provided.
- `kc --name`: Auto-generated kubeconfigs ship unreadable names like `arn:aws:eks:ap-southeast-1:123456789012:cluster/prod`. Pass `-n <name>` with `--merge` to import them under a short name, or `kc -e <context> -n <name>` to rename one you already have. The cluster, context and user are all renamed together, and a backup is taken first.
- `kn`: Need to get all namespaces or switch between cluster namespaces? No problem! `kn` is your fast lane.

## References
- [Kubernetes: Install and Set Up kubectl](https://kubernetes.io/docs/tasks/tools/)
- [Helm Documentation](https://helm.sh/docs/)
- [Kustomize Documentation](https://kubectl.docs.kubernetes.io/installation/kustomize/)
- [kubectx and kubens](https://github.com/ahmetb/kubectx)

## Contributing

Contributions are welcome! If you have any suggestions, feature requests, or bug reports, please [open an issue](https://github.com/nh4ttruong/kubekit/issues) or submit a pull request.

## License

This project is licensed under the [MIT License](LICENSE).
