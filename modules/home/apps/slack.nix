{ pkgs, ... }:
{
  home.packages = [
    (pkgs.slack.overrideAttrs (old: {
      postFixup = (old.postFixup or "") + ''
        grep -qaF ext_idle_notifier_v1 $out/lib/slack/slack
        sed -i 's/\x00ext_idle_notifier_v1\x00/\x00ext_idle_notifier_x1\x00/g' $out/lib/slack/slack
      '';
    }))
  ];
}
