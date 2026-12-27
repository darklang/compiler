#!/usr/bin/env bash
# sandbox.sh - Build a development template or run an agent using one.
# Usage: ./sandbox.sh build [codex|claude|herdr|shell] or ./sandbox.sh [codex|claude|herdr|shell]
# New sandboxes default to a 500 GB root disk. Override with DOCKER_SANDBOXES_ROOT_SIZE.

set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

blue='' green='' red='' reset=''
if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
  blue=$'\033[1;34m' green=$'\033[1;32m' red=$'\033[1;31m' reset=$'\033[0m'
fi

status() { printf '%s›%s %s\n' "$blue" "$reset" "$*" >&2; }
success() { printf '%s✓%s %s\n' "$green" "$reset" "$*" >&2; }
trap 'printf "%s✗%s Sandbox setup failed at line %s.\n" "$red" "$reset" "$LINENO" >&2' ERR

configure_network() {
  status "Configuring sandbox network access"
  # Herdr releases, plugins and opam sources follow GitHub redirects.
  sbx policy allow network --sandbox "$sandbox" \
    github.com,api.github.com,github.com:22,raw.githubusercontent.com,codeload.github.com,release-assets.githubusercontent.com
  sbx policy allow network --sandbox "$sandbox" registry.npmjs.org,herdr.dev
  sbx policy allow network --sandbox "$sandbox" opam.ocaml.org,erratique.ch,gitlab.inria.fr
  # The SDK installer resolves aka.ms links before F# restores packages from NuGet.
  sbx policy allow network --sandbox "$sandbox" \
    dot.net,dotnet.microsoft.com,aka.ms,builds.dotnet.microsoft.com,ci.dot.net,dotnetcli.blob.core.windows.net,packages.microsoft.com
  sbx policy allow network --sandbox "$sandbox" \
    nuget.org,www.nuget.org,api.nuget.org,globalcdn.nuget.org,azuresearch-usnc.nuget.org,azuresearch-ussc.nuget.org
  sbx policy allow network --sandbox "$sandbox" \
    app.circleci.com:443,circleci.com:443,output.circle-artifacts.com:443
  sbx policy allow network --sandbox "$sandbox" api.z.ai:443
}

configure_github() {
  command -v gh >/dev/null || { echo "gh is required for GitHub authentication" >&2; return 1; }
  status "Checking GitHub token"
  if ! github_token="$(gh auth token --hostname github.com)" || [[ -z "$github_token" ]]; then
    echo "No GitHub token found. Run gh auth login on the host, then retry." >&2
    return 1
  fi
  GH_TOKEN="$github_token" gh api user --silent
  sbx secret set github -f --sandbox "$sandbox" -t "$github_token"
  unset github_token
  sbx exec "$sandbox" gh api user --silent
  success "GitHub authentication ready"
}

update_codex() {
  status "Installing the latest Codex CLI"
  sbx policy allow network --sandbox "$sandbox" chatgpt.com,releases.openai.com
  sbx exec "$sandbox" codex update
  sbx exec "$sandbox" codex --version
  success "Codex ready"
}

configure_agent() {
  agent="${1:-codex}"
  case "$agent" in
    claude | codex | herdr | shell) ;;
    *)
      echo "Unsupported agent: $agent (expected claude, codex, herdr, or shell)" >&2
      return 1
      ;;
  esac

  template="dark-compiler:codex"
  worktree="$(basename "$repo_root" | tr -c '[:alnum:]_.-' '-')"
  sandbox="dark-compiler-$worktree-codex"
}

build_template() {
  command -v docker >/dev/null || { echo "docker is required to build the template" >&2; return 1; }

  archive="$(mktemp "${TMPDIR:-/tmp}/dark-compiler-template.XXXXXX")"
  trap 'rm -f "$archive"' EXIT

  build_args=()
  for variable in HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy PROXY_CA_CERT_B64; do
    if [[ -n "${!variable:-}" ]]; then
      build_args+=(--build-arg "$variable=${!variable}")
    fi
  done

  # Bash 3.2 treats an empty array as unset under set -u.
  status "Building $template"
  docker build \
    ${build_args[@]+"${build_args[@]}"} \
    --tag "$template" \
    "$repo_root"
  success "Template built"
  status "Checking template tools"
  docker run --rm "$template" codex --version
  case "$agent" in
    claude | herdr) docker run --rm "$template" "$agent" --version ;;
  esac
  docker run --rm "$template" bash --version
  status "Exporting and loading template"
  docker image save "$template" --output "$archive"
  sbx template load "$archive"
  success "Template ready"
}

command -v sbx >/dev/null || { echo "sbx is required" >&2; exit 1; }

if [[ "${1:-}" == "build" ]]; then
  configure_agent "${2:-codex}"
  build_template
else
  configure_agent "${1:-codex}"
  existing_sandboxes="$(sbx ls --quiet)"
  if ! grep --fixed-strings --line-regexp --quiet -- "$sandbox" <<< "$existing_sandboxes"; then
    status "Creating $sandbox (${DOCKER_SANDBOXES_ROOT_SIZE:-500g} disk)"
    DOCKER_SANDBOXES_ROOT_SIZE="${DOCKER_SANDBOXES_ROOT_SIZE:-500g}" \
      sbx create --name "$sandbox" --template "$template" codex "$repo_root"
  else
    success "Reusing $sandbox"
  fi

  configure_network
  configure_github
  if [[ "$agent" == codex || "$agent" == herdr ]]; then
    update_codex
  fi
  success "Starting $agent in $sandbox"
  case "$agent" in
    claude) exec sbx exec --interactive --tty "$sandbox" claude ;;
    codex) exec sbx run --name "$sandbox" ;;
    herdr) exec sbx exec --interactive --tty "$sandbox" herdr ;;
    shell) exec sbx exec --interactive --tty "$sandbox" bash ;;
  esac
fi
