# Rapport : sauvegarde automatisée avec notification

**But :** sauvegarder `/var/www` chaque nuit à 01h30, garder 30 jours d'archives
et prévenir l'équipe sur Discord ou Slack, en cas de succès comme d'échec.

## 1. Procédure d'installation (Debian/Ubuntu, Arch)

```bash
sudo bash setup.sh install
```

La commande installe les outils manquants et cron, crée la configuration par
défaut et un site d'exemple si `/var/www` est vide, puis lance une première
sauvegarde. Seule l'URL du webhook est demandée (Entrée pour l'ignorer).

| Fichier | Rôle |
|---|---|
| `/usr/local/bin/backup_notify.sh` (755) | Script |
| `/etc/backup-notify.conf` (600) | Configuration |
| `/etc/cron.d/backup-notify` | Planification |
| `/var/log/backup_notify.log` | Journal |
| `/var/backups/www` | Archives |

## 2. Procédure de test

**Cas nominal :** code 0, message `[SUCCESS]` et nouvelle archive.

```bash
sudo /usr/local/bin/backup_notify.sh; echo "code: $?"
sudo tail /var/log/backup_notify.log
```

**Cas d'échec :** modifier `/etc/backup-notify.conf`, relancer le script, puis
remettre la valeur d'origine.

| Modification | Résultat attendu |
|---|---|
| `SOURCE_DIR="/var/absent"` | Code 2, message `[FAILED]` |
| `MIN_FREE_KB=999999999999` | Code 3, message `[FAILED]` |
| `WEBHOOK_URL="http://127.0.0.1:1/"` | Code 0, `WARN` dans le journal |

**Tests automatiques**, sans root (`python3` requis) : `bash tests/run_tests.sh`

## 3. Choix techniques

- **`set -euo pipefail`** : le script s'arrête à la première erreur.
- **`flock`** : une seule sauvegarde à la fois. Le système libère le verrou même
  après un plantage.
- **`curl --max-time 10`** : un webhook bloqué ne bloque pas la sauvegarde. Son
  échec est un simple `WARN`.
- **Configuration en `chmod 600`** : l'URL du webhook est un secret, absente du
  code et de Git.
- **Fichier `.partial`** : une archive incomplète n'est jamais prise pour une
  bonne.
- **Rotation après succès** : des échecs répétés ne suppriment pas les dernières
  bonnes archives.
- **`[SUCCESS]` / `[FAILED]`** : du texte remplace les symboles du sujet, pour
  rester lisible partout.
