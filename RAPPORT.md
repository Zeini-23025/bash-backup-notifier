# Rapport : sauvegarde automatisée avec notification

Le script `backup_notify.sh` sauvegarde `/var/www` chaque nuit à 01h30, supprime
les archives de plus de 30 jours et envoie le résultat sur Discord ou Slack.

## 1. Installation (Debian/Ubuntu)

Depuis le dossier du projet :

```bash
sudo install -m 755 backup_notify.sh /usr/local/bin/backup_notify.sh
sudo install -m 600 backup-notify.conf.example /etc/backup-notify.conf
sudo install -m 644 cron.d/backup-notify /etc/cron.d/backup-notify
sudo mkdir -p -m 700 /var/backups/www
sudo nano /etc/backup-notify.conf     # mettre la vraie URL du webhook
```

Le script lit uniquement `/etc/backup-notify.conf`. Modifier une copie dans le
dossier du projet n'a aucun effet.

## 2. Tests

Tests automatiques, sans root (`python3` simule le webhook) :
`bash tests/run_tests.sh`

Tests manuels après installation :

| Cas | Action | Résultat attendu |
|---|---|---|
| Nominal | `sudo /usr/local/bin/backup_notify.sh; echo $?` | Code 0, message `[SUCCESS]` |
| Source absente | `SOURCE_DIR="/var/absent"` dans la configuration | Code 2, message `[FAILED]` |
| Espace insuffisant | `MIN_FREE_KB=999999999999` | Code 3, message `[FAILED]` |
| Webhook en panne | `WEBHOOK_URL="http://127.0.0.1:1/"` | Code 0, `WARN` dans le log |

Vérifier ensuite `/var/log/backup_notify.log`, puis remettre la configuration
d'origine. Pour lire une archive : `sudo tar -tzf <archive>`.

## 3. Choix techniques

- **`set -euo pipefail`** : le script s'arrête à la première erreur au lieu de
  continuer dans un état incorrect.
- **`flock`** : empêche deux sauvegardes simultanées. Le système libère le verrou
  à la fin du script, même après un plantage.
- **`curl --max-time 10`** : un webhook qui ne répond pas ne bloque pas le script.
  Son échec est noté en `WARN`, la sauvegarde reste réussie.
- **Configuration externe en `chmod 600`** : l'URL du webhook est un secret. Elle
  est transmise à `curl` par l'entrée standard pour ne pas apparaître dans `ps`.
- **Fichier `.partial`** : l'archive reçoit son nom final seulement si `tar`
  réussit. Une archive incomplète n'est jamais prise pour une bonne.
- **Rotation après succès** : des échecs répétés ne suppriment pas les dernières
  bonnes archives.
- **Code 1 de `tar`** : un fichier modifié pendant la lecture est normal sur un
  site actif. C'est un avertissement, pas un échec.
- **Codes de sortie** : 0 succès, 1 échec d'archivage (ou configuration,
  destination, verrou), 2 source introuvable, 3 espace insuffisant.

**Limite** : les archives sont sur le même serveur. En production, il faudrait
aussi les copier sur une autre machine.
