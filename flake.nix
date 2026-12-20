{
  description = "Julia Lean kernel development environment";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  outputs = { nixpkgs, ... }:
    let
      systems = [ "aarch64-linux" "x86_64-linux" ];
      # The official Julia 1.14 binaries, packaged the way nixpkgs packages released ones.
      julia = pkgs:
        (pkgs.callPackage (import "${nixpkgs}/pkgs/development/compilers/julia/generic-bin.nix" {
          version = "1.14.0-rc1";
          sha256 = {
            aarch64-linux = "sha256-MrILXME6W3prGTM+T4NpVbk7PcM2JNyMl3ali7NTDP8=";
            x86_64-linux = "sha256-OBwiToqjrlfrGb1gz0fhiHqs9NG59a6SclWRaxumQl0=";
          };
        }) { }).overrideAttrs { doInstallCheck = false; };
      forSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      packages = forSystems (pkgs: { julia = julia pkgs; default = julia pkgs; });
      devShells = forSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [ (julia pkgs) pkgs.elan pkgs.perf ];
        };
      });
    };
}
