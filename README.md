# backup-notify

A Bash script that backs up a website folder every night and tells you on
Discord or Slack if it worked.

**What is it for?** If a server breaks or a file is deleted by mistake, you can
restore the site from a backup. If a backup fails, you know it immediately.

## Install

```bash
sudo bash setup.sh install
```

This installs everything on Debian, Ubuntu or Arch, with default settings and an
example site if `/var/www` is empty. It then runs a first backup. Only the
webhook URL is asked: press Enter to skip it.

## Use

| I want to | Command |
|---|---|
| Back up now | `sudo /usr/local/bin/backup_notify.sh` |
| See what happened | `sudo tail /var/log/backup_notify.log` |
| List the backups | `sudo ls -lh /var/backups/www` |
| Change the settings | `sudo nano /etc/backup-notify.conf` |
| Change the time | `sudo nano /etc/cron.d/backup-notify` |
| See where every file is | `sudo bash setup.sh where` |
| Add the webhook later | `sudo bash setup.sh install` |
| Remove the program, keep the data | `sudo bash setup.sh uninstall` |
| Remove everything (asks first) | `sudo bash setup.sh uninstall -all` |

Without any action, the backup runs every day at 01:30.

## Restore a backup

Extract it into a new folder, check the files, then copy what you need:

```bash
mkdir restored
sudo tar -xzf /var/backups/www/ARCHIVE_NAME.tar.gz -C restored
```

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Archive failure, or configuration, destination or lock error |
| 2 | Source directory not found |
| 3 | Not enough disk space |

## More

- Tests: `bash tests/run_tests.sh`
- Report with the technical choices: [RAPPORT.md](RAPPORT.md) (French)
- `backup-notify.conf` contains a secret URL. Never commit it.
