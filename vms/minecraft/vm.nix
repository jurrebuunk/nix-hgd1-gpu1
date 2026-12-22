# Facts shared by the host side (default.nix) and the guest (guest.nix).
{
  name = "hgd1-minecraft";
  address = "10.10.20.51";
  prefixLength = 24;
  gateway = "10.10.20.1";
  domain = "lan.buunk.org";
  tap = "vm-minecraft";
  # Locally administered; 0a:0a:14:33 = 10.10.20.51.
  mac = "02:00:0a:0a:14:33";

  vcpu = 2;
  memMB = 6144;
  # Java heap; the rest of memMB is for the guest OS and file cache.
  heap = "4G";
  diskGB = 40;

  port = 25565;
}
