# Base image is set by overlays (compose.gpu.yml sets the CUDA image).
ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE}

ARG IMAGE_NAME=claude-code-devcontainer
ARG IMAGE_VERSION=ubuntu24.04
# Toolchains under toolchains/<name>/, space-separated, in order (initialize.sh <variant> <toolchain>...,
# passed by compose.core.yml); empty = core only
ARG TOOLCHAINS=""

LABEL org.opencontainers.image.title="$IMAGE_NAME" \
      org.opencontainers.image.version="$IMAGE_VERSION" \
      org.opencontainers.image.description="Hardened development container for coding agents, based on Ubuntu 24.04."

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    xz-utils \
    jq \
    vim \
    ripgrep \
    fd-find \
    htop \
    less \
    tree \
    wget \
    locales \
    unzip \
    nano \
    # Remove apt lists to reduce image size
    && rm -rf /var/lib/apt/lists/*

# Docker CLI, only useful with the docker-proxy overlay or the nested engine (both set DOCKER_CLI=1);
# the compose and buildx plugins only with the nested engine (DOCKER_COMPOSE=1, host-override.sh)
ARG DOCKER_CLI=0
ARG DOCKER_COMPOSE=0
RUN if [[ "$DOCKER_CLI" == 1 ]]; then \
        pkgs="docker-cli"; \
        if [[ "$DOCKER_COMPOSE" == 1 ]]; then pkgs="$pkgs docker-compose-v2 docker-buildx"; fi; \
        apt-get update \
        && apt-get install -y --no-install-recommends $pkgs \
        && rm -rf /var/lib/apt/lists/*; \
    fi

# Toolchain-specific system packages (toolchains/<name>/apt-packages.txt of every toolchain, # comments
# allowed), in one apt-get call
COPY shared/toolchains/ /opt/devcontainer/toolchains/
RUN pkgs=""; \
    for t in $TOOLCHAINS; do \
        pkgs_file="/opt/devcontainer/toolchains/$t/apt-packages.txt"; \
        if [[ -f "$pkgs_file" ]]; then pkgs="$pkgs $(sed 's/#.*//' "$pkgs_file")"; fi; \
    done; \
    if [[ -n "${pkgs//[[:space:]]/}" ]]; then \
        apt-get update \
        && xargs apt-get install -y --no-install-recommends <<< "$pkgs" \
        && rm -rf /var/lib/apt/lists/*; \
    fi

# Project/variant system packages, merged by initialize.sh from .devcontainer/apt-packages.txt
# and .devcontainer/<variant>/apt-packages.txt; "pkg=version" pins are passed to apt as-is
COPY .generated/apt-packages.txt /opt/devcontainer/apt-packages.txt
RUN if grep -q '[^[:space:]]' /opt/devcontainer/apt-packages.txt; then \
        apt-get update \
        && xargs apt-get install -y --no-install-recommends < /opt/devcontainer/apt-packages.txt \
        && rm -rf /var/lib/apt/lists/*; \
    fi

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8
ENV LC_ALL=en_US.UTF-8

ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=$USER_UID

RUN set -eux; \
    existing_user="$(getent passwd "$USER_UID" | cut -d: -f1 || true)"; \
    existing_group="$(getent group "$USER_GID" | cut -d: -f1 || true)"; \
    if [[ -n "$existing_user" ]]; then \
        if [[ "$existing_user" != "$USERNAME" ]]; then \
            usermod -l "$USERNAME" "$existing_user"; \
        fi; \
        if [[ -n "$existing_group" && "$existing_group" != "$USERNAME" ]]; then \
            groupmod -n "$USERNAME" "$existing_group"; \
        fi; \
        usermod -d "/home/$USERNAME" -m "$USERNAME"; \
    else \
        if [[ -n "$existing_group" ]]; then \
            if [[ "$existing_group" != "$USERNAME" ]]; then \
                groupmod -n "$USERNAME" "$existing_group"; \
            fi; \
        else \
            groupadd --gid "$USER_GID" "$USERNAME"; \
        fi; \
        useradd --uid "$USER_UID" --gid "$USERNAME" -m "$USERNAME"; \
    fi

RUN mkdir -p /app \
    && chown -R $USER_UID:$USER_GID /app
# Mount point of the agent-worktrees volume (host-override.sh, opt-in); a fresh volume takes its owner
RUN mkdir -p /worktrees && chown $USER_UID:$USER_GID /worktrees

USER $USERNAME

ENV SHELL=/bin/bash

# Security hardening: clear VS Code escape vectors injected into the container.
# Sourced from .bashrc before the interactive guard so it runs for non-interactive
# login shells (how Claude Code invokes bash).
RUN mkdir -p /home/vscode/.config \
    && { \
        echo 'unset VSCODE_IPC_HOOK_CLI'; \
        echo 'unset VSCODE_GIT_IPC_HANDLE GIT_ASKPASS VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_NODE VSCODE_GIT_ASKPASS_EXTRA_ARGS'; \
        echo 'unset REMOTE_CONTAINERS_IPC REMOTE_CONTAINERS_SOCKETS REMOTE_CONTAINERS_DISPLAY_SOCK'; \
        echo 'unset WAYLAND_DISPLAY'; \
        echo 'export BROWSER='; \
        echo 'export SSH_AUTH_SOCK='; \
        echo 'export GPG_AGENT_INFO='; \
        } > /home/vscode/.config/security-harden.sh

RUN sed -i '1i source ~/.config/security-harden.sh 2>/dev/null || true' ~/.bashrc \
    && sed -i '2i export PATH="$HOME/.local/bin:$PATH"' ~/.bashrc \
    && mkdir -p /home/vscode/.local/bin \
    && echo '# Host-settings warning from shared/post-attach.sh, in interactive shells only' >> ~/.bashrc \
    && echo 'case $- in *i*) if [ -s ~/.cache/devcontainer/host-settings-warning ]; then cat ~/.cache/devcontainer/host-settings-warning >&2; fi ;; esac' >> ~/.bashrc

# Claude Code, installed at build time (updates require an image rebuild)
RUN curl -fsSL https://claude.ai/install.sh | bash

RUN mkdir -p /home/vscode/.claude && chown -R vscode:vscode /home/vscode/.claude

# Toolchain user-level setup (toolchains/<name>/install.sh of every toolchain, in order, as $USERNAME)
RUN for t in $TOOLCHAINS; do \
        install_sh="/opt/devcontainer/toolchains/$t/install.sh"; \
        if [[ -f "$install_sh" ]]; then bash "$install_sh" || exit 1; fi; \
    done

# claude-local: Claude Code against a local LM Studio server (opt-in overlays compose.lmstudio-*.yml)
COPY --chmod=755 shared/bin/claude-local /usr/local/bin/claude-local
# agent-worktree: Claude Code's worktree hooks (opt-in, DEVCONTAINER_AGENT_WORKTREES). Root-owned in the
# image, so the hook command (which prefers this path) can't be swapped by the agent.
COPY --chmod=755 shared/bin/agent-worktree /usr/local/bin/agent-worktree

# Mount points of named volumes under /app (.generated/mountpoints.txt, written by initialize.sh and the
# toolchains' init-host.sh, e.g. node_modules). A fresh named volume takes the ownership of the image
# directory it is mounted on, so creating them here as $USERNAME keeps those volumes user-owned (there
# is no root at runtime to chown them). Last, because the list changes with the project layout.
COPY .generated/mountpoints.txt /opt/devcontainer/mountpoints.txt
RUN while IFS= read -r d; do \
        [[ -n "$d" ]] || continue; \
        case "$d" in /app/*) mkdir -p "$d" ;; *) echo "mountpoints.txt: not under /app: $d" >&2; exit 1 ;; esac; \
    done < /opt/devcontainer/mountpoints.txt

WORKDIR /app

CMD ["sleep", "infinity"]
