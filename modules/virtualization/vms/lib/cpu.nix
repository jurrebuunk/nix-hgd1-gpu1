{ vm }:

let
  pinning = vm.cpu.pinning or null;
in
assert pinning == null || builtins.length pinning.vcpuCpusets == vm.cpu.vcpus;
{
  cpu = {
    mode = "host-passthrough";
    check = "none";
    migratable = false;
    topology = vm.cpu.topology // {
      dies = 1;
    };
    cache.mode = "passthrough";
    feature = {
      policy = "require";
      name = "topoext";
    };
  };
}
// (if pinning == null then { } else {
  cputune = {
    vcpupin = builtins.genList (vcpu: {
      inherit vcpu;
      cpuset = builtins.elemAt pinning.vcpuCpusets vcpu;
    }) vm.cpu.vcpus;
    emulatorpin.cpuset = pinning.hostCpuset;
    iothreadpin = [
      {
        iothread = 1;
        cpuset = pinning.hostCpuset;
      }
    ];
  };
})
