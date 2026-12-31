{
  pkgs,
  lib,
  username,
  ...
}:
{
  # Register global MCP servers for Claude Code (--scope user).
  # Available in every Claude Code session regardless of directory.
  # Uses activation script because ~/.claude.json is actively managed by Claude Code.
  home.activation.claude-mcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    # `mcp add` refuses to overwrite an existing entry, so remove it first;
    # otherwise changes here never reach ~/.claude.json.
    run ${pkgs.claude-code}/bin/claude mcp remove exa --scope user >/dev/null 2>&1 || true
    # Fail if sops fails, instead of starting the server with an empty key.
    run ${pkgs.claude-code}/bin/claude mcp add exa --scope user -- \
      sh -c 'key=$(sops -d --extract '"'"'["exa_api_key"]'"'"' /home/${username}/Dev/other/nixos/secrets/workstation.yaml) || exit 1; EXA_API_KEY=$key exec npx -y exa-mcp-server' \
      || true
  '';
}
