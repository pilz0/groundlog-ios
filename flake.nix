{
  description = "Groundlog's portable Swift networking and label-reading library";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.intel-darwin.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
  outputs = { self, nixpkgs, intel-darwin }:
    let
      each = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ];
    in {
      packages = each (system: let pkgs = nixpkgs.legacyPackages.${system}; in {
        default = pkgs.stdenv.mkDerivation {
          pname = "groundlog-core";
          version = "0.1.0";
          src = ./.;
          nativeBuildInputs = [ pkgs.swift pkgs.swiftpm ];
          buildPhase = ''
            export CLANG_MODULE_CACHE_PATH="$TMPDIR/clang-cache"
            swift build --disable-sandbox --scratch-path .build -c release
          '';
          doCheck = true;
          checkPhase = "swift test --disable-sandbox --scratch-path .build";
          installPhase = ''
            mkdir -p "$out/lib"
            cp "$(swift build --disable-sandbox --scratch-path .build -c release --show-bin-path)/libGroundlogCore.a" "$out/lib/"
          '';
        };
      });
      checks = each (system: { core = self.packages.${system}.default; });
      devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin" ]
        (system: let
          pkgsInput = if system == "x86_64-darwin" then intel-darwin else nixpkgs;
          p = pkgsInput.legacyPackages.${system};
        in {
          # On a Mac, xcrun supplies the active Xcode toolchain and Apple SDKs.
          default = if p.stdenv.hostPlatform.isDarwin then p.mkShellNoCC {
            shellHook = ''
              if swift_bin="$(/usr/bin/xcrun --find swift 2>/dev/null)"; then
                export PATH="$(dirname "$swift_bin"):$PATH"
              else
                echo "Select Xcode with xcode-select to use the iOS toolchain." >&2
              fi
            '';
          } else p.mkShell { packages = [ p.swift p.swiftpm ]; };
        });
    };
}
