{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.dotfiles.agents;
  t3code = config.dotfiles.profiles.t3code;
  jq = lib.getExe pkgs.jq;

  # Empty strings hide the trailer and the PR footer. sessionUrl drops the
  # Claude-Session trailer that cloud and Remote Control sessions add.
  hidden = {
    commit = "";
    pr = "";
    sessionUrl = false;
  };

  # Disabling merges `hidden` in. Enabling removes only the keys still holding
  # those values, so an attribution set by hand survives either way.
  filter =
    if cfg.commitAttribution then
      ''
        (.attribution // {}) as $a
        | .attribution = ($a | with_entries(select(.value != $hidden[.key])))
        | if .attribution == {} then del(.attribution) else . end
      ''
    else
      ".attribution = ((.attribution // {}) + $hidden)";
in
{
  options.dotfiles.agents.commitAttribution = lib.mkOption {
    type = lib.types.bool;
    default = false;
    example = true;
    description = ''
      Whether coding agents may sign their commits and pull requests with
      lines such as `Co-Authored-By: Claude`.

      Only Claude Code takes this from local config. Codex reads it from the
      ChatGPT account (Codex settings on chatgpt.com), and Antigravity adds
      no attribution.
    '';
  };

  # The keys are merged into ~/.claude/settings.json rather than managing the
  # file outright. Claude Code writes that file itself (/model, /config), and
  # a read-only store symlink would make those changes vanish.
  # T3 Code can drive Claude even when it's kept off the PATH.
  config = lib.mkIf (cfg.claude.enable || (t3code.enable && lib.elem "claude" t3code.providers)) {
    home.activation.claudeAttribution = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      settings="${config.home.homeDirectory}/.claude/settings.json"
      if [[ -L $settings ]]; then
        warnEcho "Not setting Claude attribution: $settings is a symlink managed elsewhere."
      else
        current="$(cat "$settings" 2>/dev/null || true)"
        if new="$(printf '%s' "''${current:-"{}"}" | ${jq} \
          --argjson hidden ${lib.escapeShellArg (builtins.toJSON hidden)} \
          ${lib.escapeShellArg filter})"; then
          if [[ $new != "$current" ]]; then
            run mkdir -p "$(dirname "$settings")"
            run sh -c 'printf "%s\n" "$1" > "$2"' sh "$new" "$settings"
          fi
        else
          warnEcho "Not setting Claude attribution: $settings isn't valid JSON."
        fi
      fi
    '';
  };
}
