#!/usr/bin/env bash

# macOS Development Environment Setup Script
# Automated setup for development tools, applications, and dotfiles

# Ensure script runs under bash (not sh) since we use bashisms
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

set -euo pipefail  # Exit on error, undefined vars, pipe failures

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" &> /dev/null && pwd)"
readonly SCRIPT_DIR
readonly LOG_FILE="$HOME/install.log"

# Color codes for output
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m' # No Color

# Logging functions
log_info() { printf '%b\n' "${BLUE}[INFO]${NC} $1" | tee -a "$LOG_FILE"; }
log_success() { printf '%b\n' "${GREEN}[SUCCESS]${NC} $1" | tee -a "$LOG_FILE"; }
# Warnings are collected so main can list them instead of reporting success
WARNINGS=()
log_warning() { printf '%b\n' "${YELLOW}[WARNING]${NC} $1" | tee -a "$LOG_FILE"; WARNINGS+=("$1"); }
log_error() { printf '%b\n' "${RED}[ERROR]${NC} $1" | tee -a "$LOG_FILE"; }

# Utility functions
command_exists() { command -v "$1" &> /dev/null; }

ask_yes_no() {
    local prompt="$1"
    local default="${2:-}"

    while true; do
        if [[ "$default" == "y" ]]; then
            read -rp "$prompt [Y/n]: " response
            response=${response:-y}
        elif [[ "$default" == "n" ]]; then
            read -rp "$prompt [y/N]: " response
            response=${response:-n}
        else
            read -rp "$prompt [y/n]: " response
        fi

        case "$(echo "$response" | tr '[:upper:]' '[:lower:]')" in
            y|yes) return 0 ;;
            n|no) return 1 ;;
            *) echo "Please answer yes or no." ;;
        esac
    done
}

# System preparation
prepare_system() {
    log_info "Preparing system..."

    # Close System Preferences
    osascript -e 'tell application "System Preferences" to quit' 2>/dev/null || true

    # Request sudo access
    sudo -v

    # Keep sudo alive
    while true; do
        sudo -n true
        sleep 10
        kill -0 "$$" || exit
    done 2>/dev/null &

    log_success "System prepared"
}

# Xcode Command Line Tools
install_xcode_tools() {
    log_info "Checking Xcode Command Line Tools..."

    if xcode-select -p &>/dev/null; then
        log_success "Command Line Tools already installed"
        return 0
    fi

    if ! command_exists xcode-select; then
        log_warning "xcode-select command not found. Cannot install Command Line Tools automatically."
        return 0
    fi

    log_info "Installing Xcode Command Line Tools..."
    xcode-select --install

    # Wait for installation to complete
    # NOTE: The automated 'Agree' click from the original script is often unreliable/not recommended.
    # We will wait for the tool to be available, or the user to manually agree/install.
    log_info "Please follow the on-screen prompts to install Command Line Tools."
    until xcode-select -p &>/dev/null; do
        sleep 5
    done

    log_success "Xcode Command Line Tools installed"
}

# Homebrew installation and management
install_homebrew() {
    log_info "Checking Homebrew installation..."

    if command_exists brew; then
        log_success "Homebrew already installed"
        # Remove deprecated taps
        if brew tap | grep -q "^homebrew/cask-fonts$"; then
            log_info "Removing deprecated homebrew/cask-fonts tap..."
            brew untap homebrew/cask-fonts || log_warning "Failed to untap homebrew/cask-fonts"
        fi

        log_info "Updating Homebrew..."
        if brew update && brew upgrade && brew upgrade --cask --greedy; then
            log_success "Homebrew updated"
        else
            log_warning "Homebrew update or upgrade failed"
        fi
        return 0
    fi

    log_info "Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

    # Add Homebrew to PATH for Apple Silicon Macs
    if [[ -d "/opt/homebrew" ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    fi

    log_success "Homebrew installed"
}

# Install all Homebrew packages via Brewfile
install_brew_packages() {
    log_info "Installing Homebrew packages from Brewfile..."

    if [[ ! -f "$SCRIPT_DIR/Brewfile" ]]; then
        log_error "Brewfile not found at $SCRIPT_DIR/Brewfile"
        return 1
    fi

    # Ensure Rosetta 2 is installed (required for x86 JDKs like temurin@8 on Apple Silicon)
    if [[ "$(uname -m)" == "arm64" ]] && ! /usr/bin/pgrep -q oahd; then
        softwareupdate --install-rosetta --agree-to-license || log_warning "Failed to install Rosetta 2"
    fi

    sudo -v  # Refresh sudo for casks that need it

    brew bundle --file="$SCRIPT_DIR/Brewfile" || log_warning "Some Brewfile entries failed to install"

    # Post-install: link tools that need it
    brew link libtool 2>/dev/null || true
    brew link --overwrite graphviz 2>/dev/null || true

    # Install fzf shell integration
    local fzf_install
    fzf_install="$(brew --prefix)/opt/fzf/install"
    if [[ -x "$fzf_install" ]]; then
        FZF_DEFAULT_OPTS_FILE="" "$fzf_install" --all --no-bash --no-fish || log_warning "Failed to install fzf shell integration"
    fi

    log_success "Homebrew packages installed"
}

# Install Monaco Nerd Font Mono (thep0y build, with real bold/italic). Monaco is Apple's font,
# so there is no Homebrew cask; download a pinned release and verify its checksum
install_monaco_nerd_font() {
    local version="v1.1.0"
    local sha256="d71fd284122f2626efb5367fb147c2c512bd97f01389aeb358a3bd097515d8de"
    local url="https://github.com/thep0y/monaco-nerd-font/releases/download/$version/MonacoNerdFontMono.zip"
    local fonts_dir="$HOME/Library/Fonts"
    local style

    log_info "Checking Monaco Nerd Font Mono..."

    local missing=false
    for style in Regular Bold Italic BoldItalic; do
        [[ -f "$fonts_dir/MonacoNerdFontMono-$style.ttf" ]] || missing=true
    done
    if [[ "$missing" == false ]]; then
        log_success "Monaco Nerd Font Mono already installed"
        return 0
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d)"

    if curl -fsSL "$url" -o "$tmp_dir/monaco.zip" &&
        echo "$sha256  $tmp_dir/monaco.zip" | shasum -a 256 -c --status &&
        unzip -q -o "$tmp_dir/monaco.zip" 'MonacoNerdFontMono-*.ttf' -d "$tmp_dir/fonts"; then
        mkdir -p "$fonts_dir"
        cp "$tmp_dir"/fonts/MonacoNerdFontMono-*.ttf "$fonts_dir/"
        log_success "Monaco Nerd Font Mono $version installed"
    else
        log_warning "Failed to install Monaco Nerd Font Mono (download or checksum mismatch)"
    fi

    rm -rf "$tmp_dir"
}

# Install language runtimes via mise
install_mise_runtimes() {
    log_info "Installing language runtimes via mise..."

    if ! command_exists mise; then
        log_warning "mise not found. Runtimes cannot be installed automatically."
        return 0
    fi

    # Install LTS Node.js
    log_info "Installing LTS Node.js via mise..."
    mise use --global node@lts || log_warning "Failed to install LTS Node via mise"

    # Install latest Java (LTS)
    log_info "Installing latest Java via mise..."
    mise use --global java@latest || log_warning "Failed to install Java via mise"

    log_success "Language runtimes installed via mise"
}

# Install global npm packages
install_npm_packages() {
    log_info "Installing global npm packages..."

    if ! command_exists mise; then
        log_warning "mise not found. Skipping global npm package installation."
        return 0
    fi

    # mise isn't activated in this script, so run npm from the Node that
    # install_mise_runtimes selected rather than whatever npm is on PATH
    local npm=(mise exec node@lts -- npm)

    if ! "${npm[@]}" --version &>/dev/null; then
        log_warning "npm not available through mise. Skipping global npm package installation."
        return 0
    fi

    local npm_packages=(
        typescript ts-node
        @typescript/native-preview
        aws-cdk
        tldr
        git-open
        pnpm
        yarn
    )

    for package in "${npm_packages[@]}"; do
        if ! "${npm[@]}" list -g "$package" &>/dev/null; then
            "${npm[@]}" install -g "$package" || log_warning "Failed to install $package"
        fi
    done

    log_success "Global npm packages installed"
}

# Install Codex CLI
install_codex() {
    log_info "Checking Codex CLI installation..."

    if command_exists codex; then
        log_success "Codex CLI already installed"
        return 0
    fi

    log_info "Installing Codex CLI..."
    curl -fsSL https://chatgpt.com/codex/install.sh | sh || log_warning "Failed to install Codex CLI"

    if command_exists codex; then
        log_success "Codex CLI installed"
    else
        log_warning "Codex CLI installer completed, but 'codex' is not available on PATH yet."
    fi
}

# Clone everything.fzf next to this repo and link every script into ~/.local/bin (on PATH via .zshenv)
setup_everything_fzf() {
    local repo_dir bin_dir script link
    repo_dir="$(dirname "$SCRIPT_DIR")/everything.fzf"
    bin_dir="$HOME/.local/bin"

    log_info "Setting up everything.fzf..."

    if [[ -d "$repo_dir/.git" ]]; then
        git -C "$repo_dir" pull --ff-only --quiet || log_warning "Could not update $repo_dir (local changes?)"
    elif ! git clone --quiet https://github.com/junegunn/everything.fzf "$repo_dir"; then
        log_warning "Failed to clone everything.fzf"
        return 0
    fi

    mkdir -p "$bin_dir"
    for script in "$repo_dir"/*.fzf; do
        [[ -f "$script" && -x "$script" ]] || continue
        link="$bin_dir/$(basename "$script")"
        if [[ -e "$link" && ! -L "$link" ]]; then
            log_warning "Skipping $link: a regular file already exists"
            continue
        fi
        ln -sfn "$script" "$link"
    done

    # Drop links to scripts that were removed upstream
    for link in "$bin_dir"/*.fzf; do
        if [[ -L "$link" && ! -e "$link" && "$(readlink "$link")" == "$repo_dir"/* ]]; then
            rm "$link"
        fi
    done

    log_success "everything.fzf scripts linked into $bin_dir"
}

# Setup Atuin (shell history)
setup_atuin() {
    log_info "Setting up Atuin shell history..."

    if ! command_exists atuin; then
        log_warning "atuin not found. Skipping Atuin setup."
        return 0
    fi

    # Import existing zsh history into atuin
    if [[ -f "$HOME/.zsh_history" ]]; then
        log_info "Importing existing zsh history into Atuin..."
        atuin import auto || log_warning "Failed to import shell history into Atuin"
    fi

    # Configure atuin for local-only mode (no sync)
    local atuin_config_dir="$HOME/.config/atuin"
    local atuin_config="$atuin_config_dir/config.toml"
    if [[ ! -f "$atuin_config" ]]; then
        mkdir -p "$atuin_config_dir"
        cat > "$atuin_config" << 'ATUIN_EOF'
## Atuin configuration
## See https://docs.atuin.sh/configuration/config/ for all options

# Disable sync (local-only mode)
sync_address = ""
auto_sync = false

# Search settings
search_mode = "fuzzy"
filter_mode = "global"
style = "auto"
inline_height = 0
show_preview = true
ATUIN_EOF
        log_success "Atuin configured for local-only mode"
    else
        log_info "Atuin config already exists. Skipping config generation."
    fi

    log_success "Atuin setup complete"
}

# Setup Antidote and plugins
setup_antidote() {
    log_info "Setting up Antidote plugins..."

    if ! command_exists antidote; then
        log_warning "antidote not found. Skipping plugin setup."
        return 0
    fi

    # Generate the static plugins file
    if [[ -f "$HOME/.zsh_plugins.txt" ]]; then
        antidote bundle < "$HOME/.zsh_plugins.txt" > "$HOME/.zsh_plugins.zsh"
        log_success "Antidote plugins bundled"
    else
        log_warning ".zsh_plugins.txt not found. Cannot bundle plugins."
    fi
}

# Install tmux plugin manager
install_tmux_plugins() {
    log_info "Installing tmux plugins and themes..."

    if [[ ! -d "$HOME/.tmux/plugins/tpm" ]]; then
        git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm || log_warning "Failed to clone tpm"
    fi

    # Install Catppuccin Alacritty theme
    if [[ ! -d "$HOME/.config/alacritty/catppuccin" ]]; then
        mkdir -p "$HOME/.config/alacritty"
        git clone --depth 1 --branch yaml https://github.com/catppuccin/alacritty.git "$HOME/.config/alacritty/catppuccin" || log_warning "Failed to clone Catppuccin theme"
    fi

    log_success "tmux plugins and themes installed"
}

# Setup dotfiles
setup_dotfiles() {
    log_info "Setting up dotfiles symbolic links..."

    link_dotfile() {
        local source_path="$1"
        local target_path="$2"
        local label="$3"

        if [[ ! -e "$source_path" && ! -L "$source_path" ]]; then
            log_warning "$label not found at $source_path. Skipping link."
            return 0
        fi

        if [[ "$(readlink "$target_path" 2>/dev/null)" == "$source_path" ]]; then
            log_info "$label already linked correctly. Skipping."
            return 0
        fi

        mkdir -p "$(dirname "$target_path")"

        if [[ -e "$target_path" || -L "$target_path" ]]; then
            log_info "Backing up existing $label"
            mv "$target_path" "$target_path.backup.$(date +%Y%m%d_%H%M%S)"
        fi

        log_info "Creating symbolic link for $label"
        ln -sf "$source_path" "$target_path"
    }

    local dotfiles=(
        ".aliases"
        ".eslintrc"
        ".functions.zsh"
        ".gitconfig"
        ".gitignore_global"
        ".ideavimrc"
        ".inputrc"
        ".osx"
        ".tmux.conf"
        ".vimrc"
        ".zprofile"
        ".zshenv"
        ".zshrc"
        ".zsh_plugins.txt"
    )

    for file in "${dotfiles[@]}"; do
        link_dotfile "$SCRIPT_DIR/$file" "$HOME/$file" "$file"
    done

    link_dotfile "$SCRIPT_DIR/nvim" "$HOME/.config/nvim" "nvim config"

    local config_dirs=(
        "aerospace"
        "alacritty"
        "bat"
        "ghostty"
        "up"
    )

    for config_dir in "${config_dirs[@]}"; do
        link_dotfile "$SCRIPT_DIR/config/$config_dir" "$HOME/.config/$config_dir" "$config_dir config"
    done

    link_dotfile "$SCRIPT_DIR/config/starship.toml" "$HOME/.config/starship.toml" "starship.toml"

    log_success "Dotfiles setup complete"
}

# Configure the work git identity used for repos under ~/github/work (see includeIf in .gitconfig)
setup_git_work_identity() {
    local work_gitconfig="$HOME/.gitconfig-work"
    local current_email=""

    if [[ -f "$work_gitconfig" ]]; then
        current_email="$(git config --file "$work_gitconfig" user.email 2>/dev/null || true)"
    fi

    local work_email=""
    while [[ -z "$work_email" ]]; do
        if [[ -n "$current_email" ]]; then
            read -rp "Work email [$current_email]: " work_email
            work_email=${work_email:-$current_email}
        else
            read -rp "Work email: " work_email
        fi

        if [[ "$work_email" != *@*.* ]]; then
            echo "Please enter a valid email address."
            work_email=""
        fi
    done

    git config --file "$work_gitconfig" user.email "$work_email"
    mkdir -p "$HOME/github/work"

    log_success "Work git identity set to $work_email for repos under ~/github/work"
}

# `ws review` every weekday at 6:30 (launchd runs a missed one on wake), only where
# ~/.config/ws/review.json exists: that file is the opt-in, and it lists the repos to review.
# The job runs bin/ws-review-daily, which sets up the environment launchd doesn't give it
setup_ws_review() {
    local label="local.dotfiles.ws-review"
    local plist="$HOME/Library/LaunchAgents/$label.plist"

    if [[ ! -f "$HOME/.config/ws/review.json" ]]; then
        log_info "Skipping scheduled PR reviews: no ~/.config/ws/review.json"
        return 0
    fi

    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$SCRIPT_DIR/bin/ws-review-daily</string>
    </array>
    <key>StartCalendarInterval</key>
    <array>
$(for day in 1 2 3 4 5; do printf '        <dict><key>Weekday</key><integer>%s</integer><key>Hour</key><integer>6</integer><key>Minute</key><integer>30</integer></dict>\n' "$day"; done)
    </array>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/ws-review.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/ws-review.log</string>
</dict>
</plist>
EOF
    plutil -lint -s "$plist" || { log_warning "Generated an invalid plist: $plist"; return 0; }
    # Reload so a changed plist takes effect
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$plist" || { log_warning "Failed to load the ws review job ($label)"; return 0; }
    log_success "Scheduled ws review on weekdays at 6:30 (log: ~/Library/Logs/ws-review.log)"
}

# Clone/update ../devmux, build it into ~/.local/bin/devmux, and run it under launchd where
# ~/.config/devmux/config.toml exists (that file is the opt-in, like review.json).
setup_devmux() {
    local repo_dir bin_dir bin label plist
    repo_dir="$(dirname "$SCRIPT_DIR")/devmux"
    bin_dir="$HOME/.local/bin"
    bin="$bin_dir/devmux"
    label="local.dotfiles.devmux"
    plist="$HOME/Library/LaunchAgents/$label.plist"

    if [[ -d "$repo_dir/.git" ]]; then
        git -C "$repo_dir" pull --ff-only --quiet || log_warning "Could not update $repo_dir (local changes?)"
    elif [[ ! -e "$repo_dir" ]]; then
        if command_exists gh && gh auth status &>/dev/null; then
            gh repo clone faruzzy/devmux "$repo_dir" -- --quiet || log_warning "Failed to clone faruzzy/devmux"
        elif ! git clone --quiet https://github.com/faruzzy/devmux "$repo_dir"; then
            log_warning "Failed to clone faruzzy/devmux"
        fi
    fi

    if [[ -f "$repo_dir/go.mod" ]]; then
        log_info "Building devmux from $repo_dir..."
        mkdir -p "$bin_dir"
        if command_exists mise && mise which go &>/dev/null; then
            mise exec -- go -C "$repo_dir" build -o "$bin" ./cmd/devmux || {
                log_warning "Failed to build devmux"
                return 0
            }
        elif command_exists go; then
            go -C "$repo_dir" build -o "$bin" ./cmd/devmux || {
                log_warning "Failed to build devmux"
                return 0
            }
        else
            log_warning "go not found; skipping devmux build"
            return 0
        fi
        log_success "Installed devmux to $bin"
    fi

    if [[ ! -f "$HOME/.config/devmux/config.toml" ]]; then
        log_info "Skipping devmux launchd agent: no ~/.config/devmux/config.toml"
        return 0
    fi
    if [[ ! -x "$bin" ]]; then
        log_warning "Found ~/.config/devmux/config.toml but $bin is not installed"
        return 0
    fi

    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$SCRIPT_DIR/bin/devmux-daemon</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/devmux.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/devmux.log</string>
</dict>
</plist>
EOF
    plutil -lint -s "$plist" || { log_warning "Generated an invalid plist: $plist"; return 0; }
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$plist" || { log_warning "Failed to load devmux agent ($label)"; return 0; }
    log_success "Loaded devmux launchd agent (log: ~/Library/Logs/devmux.log)"
}

# Use the repo's tracked hooks (.githooks), e.g. reloading AeroSpace after a pull changes its config
setup_repo_git_hooks() {
    git -C "$SCRIPT_DIR" config core.hooksPath .githooks
    log_success "Git hooks enabled from .githooks"
}

# Setup AeroSpace
setup_aerospace() {
    log_info "Setting up AeroSpace..."

    if ! command_exists aerospace; then
        log_info "AeroSpace not found. Installing with Homebrew..."
        brew install --cask nikitabobko/tap/aerospace || {
            log_warning "Failed to install AeroSpace. Skipping AeroSpace startup."
            return 0
        }
    fi

    if aerospace reload-config 2>/dev/null; then
        log_success "AeroSpace config reloaded"
        return 0
    fi

    if open -gja AeroSpace 2>/dev/null; then
        log_success "AeroSpace started"
    else
        log_warning "Failed to start AeroSpace automatically. Open AeroSpace once from Applications."
    fi
}

# Main installation flow
main() {
    log_info "Starting macOS development environment setup..."

    # System preparation
    prepare_system

    # Core installations
    install_xcode_tools
    install_homebrew

    # Development environment (formulas, casks, fonts, Java)
    install_brew_packages
    install_monaco_nerd_font

    # Language runtimes and global packages
    install_mise_runtimes
    install_npm_packages
    install_codex

    # Shell and terminal setup
    install_tmux_plugins
    setup_everything_fzf

    # Dotfiles setup
    setup_dotfiles
    if ask_yes_no "Is this a work computer?" "n"; then
        WORK_COMPUTER=1
        setup_git_work_identity
    else
        WORK_COMPUTER=0
    fi
    setup_ws_review
    setup_devmux
    setup_repo_git_hooks
    setup_aerospace
    setup_antidote
    setup_atuin

    # Apply macOS system preferences
    if [[ -f "$SCRIPT_DIR/.osx" ]]; then
        log_info "Applying macOS system preferences..."
        WORK_COMPUTER="$WORK_COMPUTER" bash "$SCRIPT_DIR/.osx" || log_warning "Failed to apply macOS preferences"
        log_success "macOS system preferences applied"
    fi

    if (( ${#WARNINGS[@]} )); then
        log_error "Installation finished with ${#WARNINGS[@]} warning(s); re-run after fixing:"
        printf '  - %s\n' "${WARNINGS[@]}" | tee -a "$LOG_FILE"
    else
        log_success "Installation complete! 🎉"
    fi
    log_info "Please restart your terminal or run 'source ~/.zshrc' to apply changes"
    log_info "Installation log saved to: $LOG_FILE"

    if ask_yes_no "Would you like to restart your shell now?" "n"; then
        exec "$SHELL"
    fi

    (( ${#WARNINGS[@]} == 0 ))
}

# Run main function
main "$@"
