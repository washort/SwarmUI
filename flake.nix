{
  description = "SwarmUI, run via its own launch script inside an FHS environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      mkSwarmUI = pkgs:
        let
          # Project targets net8.0 (RollForward=Major); include 10 since upstream's launcher is moving to it.
          dotnet = pkgs.dotnetCorePackages.combinePackages [
            pkgs.dotnetCorePackages.sdk_8_0
            pkgs.dotnetCorePackages.sdk_10_0
          ];
        in
        pkgs.buildFHSEnv {
          name = "swarmui";
          # The launcher builds with `dotnet build` and runs the resulting apphost ELF, and NuGet
          # packages (Magick.NET, LLamaSharp) ship prebuilt native libs, so a conventional FHS is needed.
          targetPkgs = p: [
            dotnet
            p.bash
            p.coreutils
            p.git
            p.which
            p.gawk
            p.procps
            p.util-linux
            p.pciutils
            p.ffmpeg
            p.stdenv.cc.cc.lib
            p.zlib
            p.icu
            p.openssl
            p.fontconfig
            p.freetype
          ];
          profile = ''
            export DOTNET_CLI_TELEMETRY_OPTOUT=1
            export DOTNET_NOLOGO=1
          '';
          # Runs launch-linux.sh from $SWARMUI_DIR (or the current directory), forwarding args.
          runScript = pkgs.writeShellScript "swarmui-run" ''
            cd "''${SWARMUI_DIR:-$PWD}"
            if [ ! -x ./launch-linux.sh ]; then
              echo "swarmui: no launch-linux.sh in $PWD; run from a SwarmUI checkout or set SWARMUI_DIR" >&2
              exit 1
            fi
            exec ./launch-linux.sh "$@"
          '';
        };
    in
    {
      packages = forAllSystems (pkgs: rec {
        swarmui = mkSwarmUI pkgs;
        default = swarmui;
      });

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = "${self.packages.${pkgs.system}.swarmui}/bin/swarmui";
        };
      });

      devShells = forAllSystems (pkgs: {
        # `nix develop` drops into the FHS env with dotnet etc. available.
        default = self.packages.${pkgs.system}.swarmui.env;
      });

      nixosModules.default = { config, lib, pkgs, ... }:
        let
          cfg = config.services.swarmui;
        in
        {
          options.services.swarmui = {
            enable = lib.mkEnableOption "SwarmUI";
            package = lib.mkOption {
              type = lib.types.package;
              default = self.packages.${pkgs.system}.swarmui;
              description = "FHS wrapper that runs launch-linux.sh.";
            };
            dataDir = lib.mkOption {
              type = lib.types.path;
              default = "/var/lib/swarmui";
              description = ''
                Writable SwarmUI git checkout. SwarmUI builds itself and keeps its Data/, Models/
                and Output/ here. Cloned from repoUrl on first start if it is empty.
              '';
            };
            repoUrl = lib.mkOption {
              type = lib.types.str;
              default = "https://github.com/mcmonkeyprojects/SwarmUI";
              description = "Git URL cloned into dataDir when it has no checkout yet.";
            };
            host = lib.mkOption {
              type = lib.types.str;
              default = "0.0.0.0";
            };
            port = lib.mkOption {
              type = lib.types.port;
              default = 7801;
            };
            openFirewall = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            extraArgs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Extra SwarmUI command line flags.";
            };
            user = lib.mkOption {
              type = lib.types.str;
              default = "swarmui";
            };
            group = lib.mkOption {
              type = lib.types.str;
              default = "swarmui";
            };
          };

          config = lib.mkIf cfg.enable {
            users.users = lib.mkIf (cfg.user == "swarmui") {
              swarmui = {
                isSystemUser = true;
                group = cfg.group;
                home = cfg.dataDir;
              };
            };
            users.groups = lib.mkIf (cfg.group == "swarmui") { swarmui = { }; };

            systemd.tmpfiles.rules = [ "d ${cfg.dataDir} 0750 ${cfg.user} ${cfg.group} - -" ];

            systemd.services.swarmui = {
              description = "SwarmUI";
              wantedBy = [ "multi-user.target" ];
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              path = [ pkgs.git ];
              environment = {
                HOME = cfg.dataDir;
                SWARMUI_DIR = cfg.dataDir;
              };
              preStart = ''
                if [ ! -e ${cfg.dataDir}/launch-linux.sh ]; then
                  git clone ${lib.escapeShellArg cfg.repoUrl} ${cfg.dataDir}
                fi
              '';
              serviceConfig = {
                User = cfg.user;
                Group = cfg.group;
                WorkingDirectory = cfg.dataDir;
                ExecStart = lib.escapeShellArgs ([
                  "${cfg.package}/bin/swarmui"
                  "--launch_mode" "none"
                  "--host" cfg.host
                  "--port" (toString cfg.port)
                ] ++ cfg.extraArgs);
                Restart = "on-failure";
                RestartSec = 10;
                # The first start compiles SwarmUI.
                TimeoutStartSec = 600;
              };
            };

            networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.port ];
          };
        };
    };
}
