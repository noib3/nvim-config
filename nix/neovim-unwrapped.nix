{
  inputs,
  lib,
  pkgs,
}:

let
  overlayPackages = "${inputs.nix-community-neovim}/flake/packages";

  neovim-dependencies = import "${overlayPackages}/neovim-dependencies.nix" {
    inherit (inputs) neovim-src;
    inherit lib pkgs;
  };

  treeSitterSource =
    pkgs.runCommand "tree-sitter-source" { src = neovim-dependencies.treesitter; }
      ''
        mkdir "$out"
        tar --extract --gzip --file "$src" --strip-components=1 --directory "$out"
      '';

  tree-sitter =
    (import "${overlayPackages}/tree-sitter.nix" {
      inherit lib pkgs neovim-dependencies;
    }).overrideAttrs
      (_: {
        cargoHash = null;
        cargoDeps = pkgs.rustPlatform.importCargoLock {
          lockFile = "${treeSitterSource}/Cargo.lock";
        };
      });

  # The `mkdir` can go once Neovim pins a libghostty-vt release that includes
  # https://github.com/ghostty-org/ghostty/pull/15616.
  ghosttySource =
    pkgs.runCommand "ghostty-source" { src = neovim-dependencies.ghostty; }
      ''
        mkdir -p "$out/vendor"
        tar --extract --gzip --file "$src" --strip-components=1 --directory "$out"
      '';

  # The packages of nixpkgs with Zig 0.17, which nixpkgs doesn't have. The
  # upstream binaries get the setup hook of nixpkgs' Zig.
  ghosttyScope = lib.makeScope pkgs.newScope (_: {
    zig_0_17 =
      inputs.zig-overlay.packages.${pkgs.stdenv.hostPlatform.system}."0.17.0".overrideAttrs
        (_: {
          dontFixup = false;
          dontStrip = true;
          setupHook = "${pkgs.path}/pkgs/development/compilers/zig/setup-hook.sh";
          env = pkgs.zig_0_16.env;
        });
  });

  ghostty-vt =
    (ghosttyScope.callPackage "${ghosttySource}/nix/libghostty-vt.nix" {
      optimize = "ReleaseFast";
    }).overrideAttrs
      (oa: {
        # Zig's automatic libc detection selects musl; this build uses glibc.
        zigBuildFlags =
          oa.zigBuildFlags
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
            "-Dtarget=${pkgs.stdenv.hostPlatform.system}-gnu"
          ];
      });
in
(import "${overlayPackages}/neovim.nix" {
  inherit (inputs) neovim-src;
  inherit
    lib
    pkgs
    neovim-dependencies
    tree-sitter
    ;
}).overrideAttrs
  (oa: {
    buildInputs = (oa.buildInputs or [ ]) ++ [
      ghostty-vt
    ];
    patches = (oa.patches or [ ]) ++ [
      ./patches/neovim-hsep-on-close.patch
    ];
  })
