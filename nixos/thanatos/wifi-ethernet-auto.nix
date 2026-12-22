# Turn the WiFi radio off while wired ethernet is usable, and on again when
# it is not.
#
# TLP's radio device wizard (DEVICES_TO_DISABLE_ON_LAN_CONNECT) is not used
# for this: it only knows link up and link down, so a cable into a switch
# with no upstream would take WiFi away and leave the machine offline. This
# watcher probes through the wired port itself.
#
# Mode, one word in /var/lib/wifi-ethernet-auto/mode (set from the bar):
#   link      WiFi off while a wired port has carrier and an IPv4 address
#   internet  WiFi off while a wired port passes the HTTP probe (default)
#   off       never touch the radio
#
# The watcher acts on changes only and remembers, across restarts and
# reboots, if it was the one that turned WiFi off, so a manual toggle is left
# alone. State for the bar is in /run/wifi-ethernet-auto/status.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # The unit tests run in the build: a failing test fails the system build.
  src = pkgs.runCommand "wifi-ethernet-auto-src" {} ''
    mkdir -p $out
    cp ${./wifi-ethernet-auto/wifi_ethernet_auto.py}      $out/wifi_ethernet_auto.py
    cp ${./wifi-ethernet-auto/wifi_ethernet_auto_test.py} $out/wifi_ethernet_auto_test.py
    cd $out
    ${pkgs.python3}/bin/python3 -B -m unittest wifi_ethernet_auto_test
  '';
  # Same check NetworkManager runs, so there is one definition of "internet".
  connectivity = config.networking.networkmanager.settings.connectivity or {};
  uri = connectivity.uri or "http://static.redhat.com/test/rhel-networkmanager.txt";
  response = connectivity.response or "OK";
in {
  # setgid + group-writable: the bar (user in group networkmanager) replaces
  # the mode file without sudo. Persisted in impermanence.nix.
  systemd.tmpfiles.rules = [
    "d /var/lib/wifi-ethernet-auto 2775 root networkmanager -"
  ];

  systemd.services.wifi-ethernet-auto = {
    description = "Disable WiFi while wired ethernet is usable";
    wantedBy = ["multi-user.target"];
    after = ["NetworkManager.service"];
    wants = ["NetworkManager.service"];
    path = [pkgs.networkmanager pkgs.iproute2 pkgs.curl];
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        "${pkgs.python3}/bin/python3"
        "-B"
        "${src}/wifi_ethernet_auto.py"
        "--uri"
        uri
        "--response"
        response
      ];
      Restart = "always";
      RestartSec = 5;
      RuntimeDirectory = "wifi-ethernet-auto";
      RuntimeDirectoryMode = "0755";
      # Keep the status file across a restart so the bar's file watch stays
      # on a live file. The daemon's own memory (did it turn WiFi off) is not
      # here: it is in /var/lib/wifi-ethernet-auto/daemon (root only), because
      # NetworkManager restores "radio off" after a reboot and the daemon must
      # still know it has to turn WiFi on again.
      RuntimeDirectoryPreserve = "yes";
    };
  };
}
