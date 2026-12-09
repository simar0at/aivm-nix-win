{ config, lib, pkgs, ... }:

let
  cfg = config.homeBackup;
  user = config.userSeparation.user;

  # tar --exclude=... arguments from cfg.exclude, each safely quoted.
  excludes = builtins.concatStringsSep " "
    (map (p: "--exclude=${lib.escapeShellArg p}") cfg.exclude);
in
{
  options.homeBackup = {
    enable = lib.mkEnableOption ''
      periodic backups of ${config.userSeparation.user}'s home folder to the
      Windows share, as one tar.zst archive per run
    '';

    destination = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/aivm/backups";
      description = "Directory on the Windows share to write archives to.";
    };

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "daily";
      description = "systemd OnCalendar expression for the backup timer.";
    };

    keep = lib.mkOption {
      type = lib.types.int;
      default = 7;
      description = "Number of archives to keep; older ones are deleted.";
    };

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ".vscode-server" ".cache" "node_modules" ];
      description = ''
        tar --exclude patterns, matched at any depth. Meant for re-downloadable
        caches only: .git folders are deliberately kept, they are user data.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # One archive per run instead of a copied file tree: the /mnt/aivm share is
    # 9p/drvfs and orders of magnitude too slow for many small files, while a
    # single big sequential write is fine. The archive is built inside the VM
    # and moved over in one operation.
    systemd.services.home-backup = {
      description = "Back up ${user}'s home folder to ${cfg.destination} as one tar.zst archive";
      serviceConfig = {
        Type = "oneshot";
        User = user;
      };
      path = [ pkgs.gnutar pkgs.zstd pkgs.coreutils pkgs.util-linux pkgs.findutils ];
      script = ''
        set -euo pipefail
        dest=${lib.escapeShellArg cfg.destination}
        # The share only exists when the Windows drive was mounted at boot;
        # skip quietly instead of failing the unit.
        if ! mountpoint -q /mnt/aivm; then
          echo "/mnt/aivm is not mounted, skipping backup"
          exit 0
        fi
        mkdir -p "$dest"
        tmp=$(mktemp --suffix=.tar.zst /var/tmp/home-backup.XXXXXX)
        trap 'rm -f "$tmp"' EXIT
        tar --zstd -cf "$tmp" ${excludes} -C /home ${user}
        mv -f "$tmp" "$dest/home-$(date +%Y%m%d-%H%M%S).tar.zst"
        trap - EXIT
        # keep the newest ${toString cfg.keep} archives
        { ls -1t "$dest"/home-*.tar.zst 2>/dev/null || true; } \
          | tail -n +${toString (cfg.keep + 1)} | xargs -r rm -f --
      '';
    };

    # Persistent = true catches up after the VM was off at the scheduled time,
    # which is the normal case: WSL only runs while the host uses it.
    systemd.timers.home-backup = {
      description = "Run the home folder backup periodically";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
        RandomizedDelaySec = "15m";
      };
    };
  };
}
