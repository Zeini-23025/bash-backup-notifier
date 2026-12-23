# backup-notify

A Bash script that backs up a directory every night with cron and reports the
result to Discord or Slack.

- Dated `.tar.gz` archives, deleted after 30 days
- Checks the source, the destination and the free space first
- Only one run at a time (`flock`)
- A broken webhook never makes the backup fail

| Exit code | Meaning |
|---|---|
| 0 | Success |
| 1 | Archive failure, or configuration, destination or lock error |
| 2 | Source directory not found |
| 3 | Not enough disk space |

## Commands

```bash
sudo bash setup.sh install          # install or update
sudo bash setup.sh where            # show where every file is
sudo bash setup.sh uninstall        # keep settings, log and backups
sudo bash setup.sh uninstall -all   # delete everything (asks first)
```

Your site (`SOURCE_DIR`) is never deleted.

## More

Tests and technical choices: see [RAPPORT.md](RAPPORT.md) (French).

Run the tests: `bash tests/run_tests.sh`

The real `backup-notify.conf` contains a secret URL. Never commit it.
