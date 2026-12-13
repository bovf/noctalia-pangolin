{
  description = "Pangolin community plugin for Noctalia Shell";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: {
        default = pkgs.stdenvNoCC.mkDerivation {
          pname = "noctalia-pangolin";
          version = "1.0.0";
          src = ./pangolin;
          dontBuild = true;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/pangolin"
            cp -r . "$out/pangolin/"
            runHook postInstall
          '';
        };
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.luau
            pkgs.imagemagick
            pkgs.libwebp
            (pkgs.python3.withPackages (ps: [ ps.langdetect ]))
          ];
        };
      });

      checks = forAllSystems (pkgs:
        let
          pythonEnv = pkgs.python3.withPackages (ps: [ ps.langdetect ]);
        in
        {
          luau-compile = pkgs.runCommand "pangolin-luau-compile" {
            nativeBuildInputs = [ pkgs.luau ];
          } ''
            for f in ${./pangolin}/*.luau; do
              echo "Compiling $f"
              luau-compile --binary "$f" > /dev/null
            done
            touch "$out"
          '';

          unit-tests = pkgs.runCommand "pangolin-luau-unit-tests" {
            nativeBuildInputs = [ pkgs.luau pkgs.bash ];
          } ''
            bash ${./tests/run.sh} ${./.}
            touch "$out"
          '';

          policy = pkgs.runCommand "pangolin-policy-check" {
            nativeBuildInputs = [ pythonEnv ];
          } ''
            python3 - ${./pangolin} <<'PY'
            import json
            import re
            import sys
            import tomllib
            from pathlib import Path

            plugin_dir = Path(sys.argv[1])
            manifest = tomllib.loads((plugin_dir / "plugin.toml").read_text(encoding="utf-8"))
            assert manifest["id"] == "bovf/pangolin", manifest["id"]
            assert manifest["plugin_api"] == 43, manifest["plugin_api"]
            assert len(manifest["description"]) <= 120, len(manifest["description"])

            allowed_tags = {"network", "utility", "bar", "panel", "service", "launcher"}
            assert set(manifest["tags"]) == allowed_tags, manifest["tags"]

            tr = json.loads((plugin_dir / "translations" / "en.json").read_text(encoding="utf-8"))
            seg_re = re.compile(r"^[a-z0-9-][a-z0-9_-]*$")
            def walk(obj, prefix=""):
                for k, v in obj.items():
                    assert seg_re.fullmatch(k), f"invalid key {prefix}{k}"
                    if isinstance(v, dict):
                        walk(v, f"{prefix}{k}.")
            walk(tr)

            thumb = (plugin_dir / "thumbnail.webp").read_bytes()
            assert len(thumb) <= 512 * 1024, len(thumb)
            assert thumb[:4] == b"RIFF" and thumb[8:12] == b"WEBP", "not webp"

            for luau_file in sorted(plugin_dir.glob("*.luau")):
                text = luau_file.read_text(encoding="utf-8")
                assert '"surface_variant"' not in text, f"retired surface_variant in {luau_file}"
                assert not re.search(r'(?:fill|border|color2?|track)\s*=\s*"outline"', text), f"retired outline in {luau_file}"

            readme = (plugin_dir / "README.md").read_text(encoding="utf-8")
            assert "<!--" not in readme, "HTML comment in README"
            assert "noctalia msg panel-toggle bovf/pangolin:panel" in readme
            print("Offline policy check passed.")
            PY
            touch "$out"
          '';

          publish-ci-tests = pkgs.runCommand "pangolin-publish-ci-tests" {
            nativeBuildInputs = [ pythonEnv pkgs.git ];
          } ''
            export HOME="$TMPDIR"
            python3 ${./.}/scripts/publish-community-pr.py --repo-root ${./.} --validate-only
            python3 -m unittest discover -s ${./.}/tests -p 'test_publish_ci.py' -v
            touch "$out"
          '';
        }
      );

      apps = forAllSystems (pkgs: {
        lint = {
          type = "app";
          meta.description = "Lint the Pangolin plugin with noctalia plugins lint";
          program = toString (pkgs.writeShellScript "pangolin-lint" ''
            exec noctalia plugins lint ./pangolin "$@"
          '');
        };
      });
    };
}
