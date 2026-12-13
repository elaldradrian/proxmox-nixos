{
  inputs = {
    nixpkgs-stable.url = "https://channels.nixos.org/nixos-26.11/nixexprs.tar.xz";
    nixpkgs-libvncserver.url = "github:NixOS/nixpkgs/e6f23dc08d3624daab7094b701aa3954923c6bbb";
    utils.url = "github:numtide/flake-utils";
    flake-compat.url = "github:edolstra/flake-compat";
  };

  nixConfig.extra-substituters = "https://cache.saumon.network/proxmox-nixos";
  nixConfig.extra-trusted-public-keys = "proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM=";

  description = "Proxmox on NixOS";

  outputs =
    {
      self,
      nixpkgs-stable,
      nixpkgs-libvncserver,
      utils,
      ...
    }:
    let
      perSystemOutputs =
        utils.lib.eachSystem
          [
            "x86_64-linux"
            "aarch64-linux"
            "riscv64-linux"
            "aarch64-darwin"
          ]
          (
            system:
            let
              pkgs = import nixpkgs-stable {
                inherit system;
                overlays = [
                  self.overlays.${system}
                  (_: _: {
                    inherit
                      (import nixpkgs-libvncserver (
                        {
                          inherit system;
                        }
                        // nixpkgs-stable.lib.optionalAttrs (system == "riscv64-linux") {
                          overlays = [
                            (_: p: {
                              git = p.git.overrideAttrs (_: {
                                doInstallCheck = false;
                              });
                            })
                          ];
                        }
                      ))
                      libvncserver
                      ;
                  })
                  (_: prev: {
                    binaryen = prev.binaryen.overrideAttrs (
                      old:
                      nixpkgs-stable.lib.optionalAttrs (system == "riscv64-linux") {
                        doCheck = false;
                      }
                    );
                  })
                ];
              };

              pveVmConfig = nixpkgs-stable.lib.nixosSystem {
                inherit system pkgs;
                modules = [
                  # not part of the default module set in recent nixpkgs
                  "${nixpkgs-stable}/nixos/modules/virtualisation/qemu-vm.nix"
                  self.nixosModules.proxmox-ve
                  ({ ... }: {
                    system.stateVersion = "25.05";

                    networking.hostName = "pve-vm";

                    services.proxmox-ve = {
                      enable = true;
                      ipAddress = "192.168.1.1";
                      openFirewall = true;
                    };

                    users.users.root.password = "root";

                    virtualisation = {
                      memorySize = 4096;
                      diskSize = 20480;
                      forwardPorts = [
                        {
                          from = "host";
                          host.port = 8006;
                          guest.port = 8006;
                        }
                        {
                          from = "host";
                          host.port = 2222;
                          guest.port = 22;
                        }
                      ];
                    };
                  })
                ];
              };
            in
            {
              overlays = _: _: (import ./pkgs { inherit pkgs; });

              # Interactive single-node PVE VM for manual testing:
              # `nix run .#pve-vm` boots QEMU, web UI on https://localhost:8006 (root/root).
              # Kept out of `checks` below so `nix flake check` doesn't build it.
              packages =
                utils.lib.filterPackages system (import ./pkgs { inherit pkgs; })
                // nixpkgs-stable.lib.optionalAttrs (system == "x86_64-linux" || system == "aarch64-linux") {
                  pve-vm = pveVmConfig.config.system.build.vm;
                };

              nixosConfigurations =
                if system == "x86_64-linux" then
                  { pve-vm = pveVmConfig; }
                else if system == "aarch64-linux" then
                  { pve-vm-aarch64 = pveVmConfig; }
                else
                  { };

              checks =
                if (system == "x86_64-linux") then
                  (
                    (import ./pkgs { inherit pkgs; })
                    // (import ./tests {
                      inherit pkgs;
                      extraBaseModules = self.nixosModules;
                    })
                  )
                else
                  { };
            }
          );
    in
    {
      # Hydra flake jobsets evaluate `flake.outputs.hydraJobs or checks`;
      # checks are x86_64-only VM tests, so expose the per-system package
      # builds as the Hydra jobs.
      hydraJobs = perSystemOutputs.packages or { };

      nixosModules = import ./modules;

      # Interactive single-node PVE VM for manual testing:
      # `nix run .#pve-vm` boots QEMU, web UI on https://localhost:8006 (root/root).
      # For the aarch64 image on an x86_64 host, build
      # `.#packages.aarch64-linux.pve-vm` with binfmt emulation.
      nixosConfigurations =
        (perSystemOutputs.nixosConfigurations.x86_64-linux or { })
        // (perSystemOutputs.nixosConfigurations.aarch64-linux or { });
    }
    // builtins.removeAttrs perSystemOutputs [ "nixosConfigurations" ];
}
