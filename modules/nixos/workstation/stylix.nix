# Stylix theme configuration (Nord)
# Colors come from the base16 scheme, not the image.
# The image is a required placeholder for stylix.
{ pkgs, inputs, ... }:

let
  # Placeholder image for stylix (required attribute, but colors come from scheme)
  placeholderImage = pkgs.fetchurl {
    url = "https://w.wallhaven.cc/full/8x/wallhaven-8x225j.jpg";
    sha256 = "06q04fivqws6smn3plmyslf8s9xdykhrx3sa09vjnywrh5wjk3fq";
  };
in
{
  imports = [ inputs.stylix.nixosModules.stylix ];

  stylix = {
    enable = true;
    polarity = "dark";
    image = placeholderImage;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/nord.yaml";

    # Override comment color (base03) to be more visible
    override = {
      base03 = "7B88A1"; # brighter than Nord's default #4C566A
    };

    fonts.monospace = {
      package = pkgs.nerd-fonts.jetbrains-mono;
      name = "JetBrainsMono Nerd Font Mono";
    };

    cursor = {
      # From plain nixpkgs, not the module `pkgs`: stylix's overlays restyle
      # gtksourceview, which would force a local rebuild of inkscape (a build
      # input of the cursor theme) for no visible change.
      package =
        inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.catppuccin-cursors.mochaDark;
      name = "catppuccin-mocha-dark-cursors";
      size = 24;
    };

    opacity = {
      terminal = 0.45;
      applications = 0.8;
      popups = 0.8;
      desktop = 1.0;
    };
  };
}
