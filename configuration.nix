{ config, pkgs, ... }:

{
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Favor CPU throughput for shader compilation in the Windows VM.
  powerManagement.cpuFreqGovernor = "performance";

  # Keep ordinary host services/users on physical core 0 (SMT CPUs 0 and 8).
  # Leave machine.slice unrestricted so libvirt can pin the VM to other cores.
  systemd.slices."system".sliceConfig.AllowedCPUs = "0 8";
  systemd.slices."user".sliceConfig.AllowedCPUs = "0 8";

  # Default all device IRQs to core 0 as well. The single-queue r8169 NIC
  # otherwise landed on CPU 6 (a pinned vCPU), so guest load delayed every
  # host packet and made game streams stutter. Kernel-managed per-CPU queues
  # (NVMe) ignore this and stay spread out.
  boot.kernelParams = [ "irqaffinity=0,8" ];

  networking.hostName = "hgd1-gpu1";
  networking.networkmanager.enable = true;

  time.timeZone = "Europe/Amsterdam";
  i18n.defaultLocale = "en_US.UTF-8";

  users.users.jurre = {
    isNormalUser = true;
    description = "jurre";
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDfML1tz4bMJ7uAoIS5Hhd3cTE95X5QdaEJ8hR/1gWnE jurre@b302.nl"
    ];
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nixpkgs.config.allowUnfree = true;

  environment.systemPackages = with pkgs; [
    git
    vim
    wget
  ];

  services.openssh = {
    enable = true;
    # Management bridge only; the USERS bridge must not expose the host.
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };

  # Keep this at the release this machine was first installed with.
  system.stateVersion = "25.11";
}
