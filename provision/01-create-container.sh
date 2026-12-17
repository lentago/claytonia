#!/usr/bin/env bash
# LEGACY / REFERENCE (2026-07-07, #54): superseded by the kalmia runner image.
# The substrate this lays down is now baked in kalmia forge/runner/substrate.sh;
# kept for provenance, not part of the current build path.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> installing packages"
apt-get update -qq
# python3-venv + make (#242): a project setup hook and its make targets need them. Keep in step with kalmia forge/runner/substrate.sh, the real image source.
apt-get install -y -qq curl ca-certificates git jq ripgrep inotify-tools sudo python3 python3-venv make less openssh-server tini >/dev/null
echo "PKGS_OK"

# Node 22 LTS from the NodeSource 22.x channel (#140): Astro 7 needs Node 22 and the
# distro's Node is older. The pin keeps the distro package from outranking it.
echo ">>> installing Node 22 LTS (NodeSource)"
# The source and the pin are part of the worker contract, so they are written on
# every run (idempotent); only the install is skipped when Node 22 is already there.
# Same shape as kalmia forge/runner/substrate.sh (kalmia#157); keep them identical.
apt-get install -y -qq gnupg >/dev/null
install -d -m 755 /etc/apt/keyrings
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
chmod go+r /etc/apt/keyrings/nodesource.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
printf 'Package: nodejs\nPin: origin deb.nodesource.com\nPin-Priority: 600\n' > /etc/apt/preferences.d/nodesource
if [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || true)" != 22 ]; then
  apt-get update -qq
  apt-get install -y -qq nodejs >/dev/null
fi
node --version
echo "NODE_OK"

echo ">>> creating claude user"
id claude >/dev/null 2>&1 || useradd -m -s /bin/bash claude
# One rule, two commands: the GitHub App token broker and the household broker
# (ADR-0011), as root, nothing else (#177). bin/cr-harden
# holds this on every worker. kalmia's substrate.sh still writes the one-command
# rule until lentago/kalmia#466; cr-harden replaces it within a minute of first boot.
echo "claude ALL=(root) NOPASSWD: /opt/claude-runner/bin/gh-token, /opt/claude-runner/bin/household-act" > /etc/sudoers.d/claude
chmod 440 /etc/sudoers.d/claude
visudo -cqf /etc/sudoers.d/claude
echo "USER_OK"

echo ">>> installing SSH key (root + claude)"
PUBKEY='ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCbnPjDFmbYusUw13NsD5h+NMRA/l8JAjaSZF94ohUvMQvXTY5ozTnBl5fWtd9UHof9ftE4hLdih/sSdDxRJAtq9SSCSb4OuFsEy+CFJpM6/f6mtsCjrL3TE11f5M6hiGX7423gdW0FXBLgC6klTWK023lt21S9VU0um6XIPicdsMg8udOVKSYPquPSq6XhB7ngpPjN7XdELfzSJYAwlgTaoFjw1ZvdQfMRslCXdx/AhbKBSlQKBsf/LkLZJCZACvt1+Z1vZtJr7kq7WqANEzJqrTZWDTF5NnEPU6eHDVqCh8lZZkaBY6cTNIIugwW3UMSrbw3I40OD9/qGpleyLowmf8cxX1WHY/HbVAxpmxYbWO5f4N9l6lFe6tdVwaTGtlj3jEJFM/CPZP6ygp6m9OqgaXXwSG6vFuJKz4XQvtF3hBmRs+vlzgflkF+5h/qKh+e29g/bkj82zMA8cfIdwoT9n2DdP3LHIfSFo/l9l9AANPKHFtvZq6saHIx5Dp/Pd8M= cpitzi@penguin'
for u in root claude; do
  if [ "$u" = root ]; then H=/root; else H=/home/claude; fi
  mkdir -p "$H/.ssh"; chmod 700 "$H/.ssh"
  touch "$H/.ssh/authorized_keys"
  grep -qF "$PUBKEY" "$H/.ssh/authorized_keys" || echo "$PUBKEY" >> "$H/.ssh/authorized_keys"
  chmod 600 "$H/.ssh/authorized_keys"
done
chown -R claude:claude /home/claude/.ssh
systemctl enable ssh >/dev/null 2>&1 || true
systemctl restart ssh
echo "SSH_OK"

echo ">>> installing Claude Code (pinned native binary, as claude)"
# The pinned binary, checked against the sha256 in its release manifest
# (downloads.claude.ai/claude-code-releases/<v>/manifest.json,
# platforms["linux-x64"].checksum), replaces `curl claude.ai/install.sh | bash`
# (#177). That installer does the same: download the binary, check it, then
# `claude install`. Same pin as kalmia roles/editors (kalmia#259); Claude Code
# updates itself afterwards (bin/cr-update), so the pin only seeds the install.
CLAUDE_CODE_VERSION=2.1.316
CLAUDE_CODE_SHA256=fd13c70000fec3f2116dfbcbb6121210b4a29328bf0e46210a59dd594a67d824
dl="$(su - claude -c 'mktemp')"
su - claude -c "curl -fsSL -o '$dl' https://downloads.claude.ai/claude-code-releases/$CLAUDE_CODE_VERSION/linux-x64/claude"
echo "$CLAUDE_CODE_SHA256  $dl" | sha256sum -c --quiet
chmod 755 "$dl"
su - claude -c "'$dl' install $CLAUDE_CODE_VERSION" 2>&1 | tail -8
rm -f "$dl"
su - claude -c 'grep -q ".local/bin" ~/.bashrc || echo "export PATH=\$HOME/.local/bin:\$PATH" >> ~/.bashrc'
su - claude -c 'export PATH=$HOME/.local/bin:$PATH; claude --version' && echo "CLAUDE_OK"
