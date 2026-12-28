let
  gpu = import ../hardware/passthrough-gpu.nix;
  lan = import ../hardware/network.nix;
in
{
  name = "win11-gaming";
  uuid = "c59b4c32-6f1a-4f51-91e8-8d9d27cb4db1";
  type = "windows";
  # Preserve a running Windows session when redefining its persistent XML.
  # Apply supported live device changes explicitly; reboot manually for others.
  restart = false;

  storage = {
    diskPath = "/var/lib/libvirt/images/win11-gaming.qcow2";
    diskSize = "500G";
    nvramPath = "/var/lib/libvirt/qemu/nvram/win11-gaming_VARS.fd";

    installIso = "/home/jurre/ISO/microwin11.iso";
  };

  cpu = {
    vcpus = 14;
    topology = {
      sockets = 1;
      cores = 7;
      threads = 2;
    };
    # Host SMT siblings are (0,8), (1,9), ... (7,15).
    # Reserve physical core 0 for host services and QEMU emulator/I/O work.
    pinning = {
      hostCpuset = "0,8";
      vcpuCpusets = [
        "1" "9"
        "2" "10"
        "3" "11"
        "4" "12"
        "5" "13"
        "6" "14"
        "7" "15"
      ];
    };
  };

  # 42, not 48: leaves room for the Minecraft VM (vms/minecraft, 6 GiB).
  memoryGiB = 42;

  network = {
    bridge = lan.usersBridge;
    macAddress = lan.gamingVmMac;
    # Requires the NetKVM driver from the VirtIO Windows guest tools.
    model = "virtio";
  };

  passthrough = {
    inherit gpu;
    # Let libvirt bind/unbind the PCI devices to vfio-pci when the VM starts.
    managed = true;

    usbDevices = [
      {
        name = "rk-keyboard-wired";
        vendor = 9610; # 0x258a
        product = 73; # 0x0049
      }
      {
        name = "dell-ms116-wired-mouse";
        vendor = 16700; # 0x413c
        product = 12314; # 0x301a
      }
      {
        # USB microphone (Jieli "UACDemoV1.0" chip) for voice chat in games
        name = "usb-microphone";
        vendor = 19530; # 0x4c4a
        product = 16725; # 0x4155
      }
    ];
  };
}
