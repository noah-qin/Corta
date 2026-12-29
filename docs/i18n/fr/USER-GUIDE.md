# Guide d’utilisation

[Index de la documentation (anglais)](../../README.md) · [Présentation du projet](README.md)

🇺🇸 [English](../../USER-GUIDE.md) · 🇨🇳 [简体中文](../zh-CN/USER-GUIDE.md) · 🇭🇰 [繁體中文](../zh-Hant/USER-GUIDE.md) · 🇯🇵 [日本語](../ja/USER-GUIDE.md) · 🇰🇷 [한국어](../ko/USER-GUIDE.md) · 🇩🇪 [Deutsch](../de/USER-GUIDE.md) · 🇫🇷 [Français](USER-GUIDE.md) · 🇪🇸 [Español](../es/USER-GUIDE.md) · 🇧🇷 [Português](../pt-BR/USER-GUIDE.md)

> Cette page est une traduction de [USER-GUIDE.md](../../USER-GUIDE.md), dans son état au commit
> [`68169b9`](https://github.com/noah-qin/Corta/blob/68169b98164d5780f2959377a810eaf1be55e524/docs/USER-GUIDE.md).
> Si la version anglaise a changé depuis, ou si les deux diffèrent, la version anglaise fait foi.
> Les noms d’interface suivent l’interface française de Corta ; clés de configuration, commandes et code restent en version originale.
> Les modifications concernant le collage, les liens et le travail distant suivent ce commit anglais : [`6e5f7d5`](https://github.com/noah-qin/Corta/blob/6e5f7d5/docs/USER-GUIDE.md).
> [Espaces de travail · English](../../USER-GUIDE.md#workspaces)
> Les indications sur les connexions SFTP, le partage, la reprise des transferts et le retour à l’ancienne disposition des fenêtres suivent la version anglaise `1ed577c6`.
> Langue de l’app · [English `17080fe7`](https://github.com/noah-qin/Corta/blob/17080fe79d85305012bd485831c950ef475c54a0/docs/USER-GUIDE.md#language)
> V2 · [English `1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/docs/USER-GUIDE.md)

Tout ce que fait Corta, et comment y accéder. Chaque section indique où se trouve la fonctionnalité — un menu, un
raccourci, un réglage — et renvoie à la référence qui donne les détails. Les raccourcis sont ceux par défaut, et tous
sauf Rechercher le suivant et Rechercher le précédent peuvent être modifiés ([Raccourcis clavier](#keyboard-shortcuts)).

- [Installer et mettre à jour](#install-and-update)
- [Venir d’un autre terminal](#coming-from-another-terminal)
- [Fenêtres, onglets et volets](#windows-tabs-and-panes)
  - [Accès rapide et arbres de travail Git](#quick-jump-and-git-worktrees)
- [Espaces de travail](#workspaces)
- [Simulateurs mobiles](#mobile-simulators)
- [Texte, polices et thèmes](#text-fonts-and-themes)
- [Sessions privées et partage](#private-sessions-and-sharing)
- [Personnaliser le terminal](#personalizing-the-terminal)
- [Quand une session se termine](#when-a-session-ends)
- [Historique, recherche et sélection](#scrollback-search-and-selection)
  - [Examiner un échec](#inspect-a-failed-command)
  - [Mode copie au clavier](#keyboard-copy-mode)
  - [Réutiliser un argument récent](#reuse-a-recent-argument)
- [Liens et références de fichiers](#links-and-file-references)
- [Intégration du shell](#shell-integration)
- [Le répertoire de travail](#the-working-directory)
- [Suggestions de dossiers (zsh)](#directory-suggestions-zsh)
- [Suggestions de l’historique (zsh)](#history-suggestions-zsh)
- [Travail à distance : SSH et SFTP](#remote-work-ssh-and-sftp)
  - [Identifier les serveurs de production et de préproduction](#mark-a-production-or-staging-server)
- [Images dans le terminal](#images-in-the-terminal)
- [Créer un appareil et rechercher des apps](#simulators)
- [La palette de commandes](#the-command-palette)
- [Intégration à macOS](#macos-integration)
- [Vitesse et batterie](#speed-and-battery)
- [Réglages et fichier de configuration](#settings-and-the-config-file)
- [Raccourcis clavier](#keyboard-shortcuts)
- [Quand quelque chose ne va pas](#when-something-goes-wrong)
- [État des agents de code et notifications des programmes](#coding-agent-state-and-program-notifications)
- [Programmes utilisant des extensions OSC](#programs-using-osc-extensions)

<a id="install-and-update"></a>

## Installer et mettre à jour

Avant d’essayer la V2, quittez Corta et sauvegardez `~/.config/corta/config` et `~/Library/Application Support/Corta/`, y compris les modifications non envoyées. Les raccourcis personnalisés priment sur les nouvelles valeurs par défaut. La valeur `copy-on-select-local-only = false` enregistrée est conservée.

Pour [retrouver la disposition des fenêtres de la v1.9.2](#restore-a-v192-layout), conservez les deux fichiers avant toute désinstallation.

Corta nécessite **macOS 26.0 ou ultérieur**, une **puce Apple** et un **GPU compatible Metal 4**. Une machine virtuelle
avec un GPU paravirtualisé ne peut pas afficher le terminal. Téléchargez le `.dmg` et son fichier `.sha256` depuis
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest), gardez-les dans le même dossier et vérifiez la
somme de contrôle à cet endroit avant d’ouvrir l’image (remplacez `x.y.z` par la version téléchargée) :

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
open Corta-x.y.z.dmg
```

Faites glisser Corta dans Applications, puis éjectez l’image. Les versions depuis la 1.1.9 sont des images disque ;
la 1.1.8 et les précédentes gardent leurs ZIP d’origine.

Les versions officielles sont signées avec un Developer ID et notarisées. Si macOS refuse un téléchargement, suivez le
[Dépannage](TROUBLESHOOTING.md#installing). Lancé depuis un autre endroit, Corta propose de se déplacer dans
`/Applications` (`suggest-applications-folder`).

**Mises à jour.** **Corta ▸ Rechercher les mises à jour…** vérifie immédiatement ; une vérification en arrière-plan a lieu
une fois par jour sauf si `update-auto-check = false`. Une mise à jour n’est installée que si vous le décidez.

<a id="coming-from-another-terminal"></a>

## Venir d’un autre terminal

Dans **Réglages ▸ Général ▸ Fichier de configuration**, sélectionnez un profil, une palette ou un fichier de
préférences iTerm2, ou une configuration Ghostty. L’aperçu indique les modifications, les conflits et les éléments
ignorés. Après confirmation, Corta écrit uniquement les réglages pris en charge dans `~/.config/corta/config`.
Les commandes du fichier source ne sont jamais exécutées. Pour annuler la dernière importation, ouvrez la palette
de commandes (⇧⌘P) avant de modifier la configuration ou de quitter Corta.

**Corta ▸ Importer les réglages du terminal…** accepte aussi des fichiers de 1 Mio au maximum. Choisissez un seul profil iTerm2 si nécessaire. Corta ignore les inclusions et les variables d’environnement. **Corta ▸ Annuler l’importation des réglages du terminal** restaure l’unique sauvegarde conservée en mémoire.

Vous pouvez aussi modifier ce fichier directement. Le tableau associe les fonctions courantes aux clés de Corta.
[Configuration](../../CONFIGURATION.md) (en anglais) précise les valeurs et leur prise d’effet.

| Si vous comptiez sur… | Dans Corta |
| :--- | :--- |
| ⌥ comme Meta / Alt (*Left Option key: Esc+* dans iTerm2, `macos-option-as-alt` dans Ghostty) | `option-as-meta = true`. Désactivé par défaut, pour que ⌥ tape `é`, `ø` et `–` comme le fait macOS. |
| Copier à la sélection | `copy-on-select = true` · [`copy-on-select-local-only = true`](#private-sessions-and-sharing) |
| Des programmes qui copient dans le presse-papiers via `ssh` ou depuis `tmux` (OSC 52) | `allow-clipboard-write = true`. Désactivé par défaut ; lire le presse-papiers est impossible quel que soit le réglage. |
| Une confirmation avant de fermer une fenêtre occupée | `confirm-close`, activé par défaut. |
| Des fenêtres qui rouvrent là où vous les aviez laissées | `restore-windows`, activé par défaut. Dispositions, onglets et répertoires de travail reviennent ; les processus et le texte du terminal, non. |
| Votre propre jeu de couleurs | Un thème défini dans le fichier (`theme.<name>.*`), ou **Présentation ▸ Éditeur de thème…**. [Créer et modifier des thèmes](#creating-and-editing-themes). |
| Vos propres raccourcis | `bind.<command> = <shortcut>`. Les noms de commandes sont dans [Raccourcis clavier](#keyboard-shortcuts). |
| Une police de votre choix | **Réglages ▸ Apparence ▸ Police**, ou `font-family`. Seules les familles à chasse fixe que Corta peut placer sur sa grille sont proposées. |
| Ligatures, transparence ou réglages par profil | Non disponibles ; ils ne sont [pas proposés](../../CONFIGURATION.md#6-what-is-deliberately-not-configurable), et chacun exige d’abord une décision. Les préréglages couvrent un shell, un dossier et un environnement ([Presets](../../CONFIGURATION.md#4a-presets)). |
| Le mode de contrôle `tmux -CC` | Non pris en charge (D09). Un `tmux` ordinaire tourne dans Corta comme n’importe quel programme. |

**Intégration du shell.** Les sessions zsh locales standard chargent les hooks de Corta sans toucher à vos fichiers de
démarrage. Si votre `~/.zshrc`, `~/.bashrc` ou `config.fish` charge encore l’intégration d’un autre terminal — celle
d’iTerm2, de WezTerm, de Visual Studio Code —, **Réglages ▸ Terminal ▸ Intégration du shell** signale un conflit
possible ; les deux peuvent émettre des marques d’invite. Voir [Intégration du shell](#shell-integration).

**`TERM`.** Corta s’annonce comme `xterm-256color` (D08). Un hôte distant qui fonctionne déjà avec iTerm2 ou Terminal.app
n’a besoin de rien de nouveau ; un hôte configuré pour `xterm-ghostty` ou `xterm-kitty` reçoit à la place la valeur courante.

Les comportements qui diffèrent plus légèrement — copie, fermeture, badges distants — sont
rassemblés dans
[Dépannage → Comportements différents des autres terminaux](TROUBLESHOOTING.md#behaviour-that-differs-from-other-terminals).

<a id="windows-tabs-and-panes"></a>

## Fenêtres, onglets et volets

Les onglets se trouvent dans la rangée de la barre de titre, à côté des boutons de fermeture, de réduction et de zoom de la
fenêtre. Chacun montre le programme que son volet actif exécute — une tuile d’invite sombre pour un shell, les couleurs du
programme sinon —, puis son nom et son dossier, alignés à gauche. Un programme ne prend son icône qu’une fois le terminal pris en
main — une REPL, un éditeur, un agent, un `ssh` connecté ; une commande qui se contente de s’exécuter et d’afficher,
comme `java -version` ou `git status`, garde la tuile d’invite. Un onglet aux volets scindés empile les icônes des autres
volets derrière celle du premier plan, légèrement tournées ; cliquer sur un volet fait passer son programme devant. Survolez
un onglet pour son bouton de fermeture, faites-le glisser pour le déplacer, double-cliquez pour le renommer, et cliquez avec
le bouton droit pour Nouvel onglet, Renommer l’onglet…, Fermer l’onglet et Fermer les autres onglets. Quand il y a plus
d’onglets que de place, la rangée défile latéralement — balayez dessus, ou tournez la molette de la souris au-dessus — et
suit l’onglet que vous sélectionnez.

![Les onglets dans la rangée de la barre de titre, avec leurs icônes de programme](../../brand/native-tab-icon.png)

| Pour… | Utilisez |
| --- | --- |
| Ouvrir une fenêtre / un onglet | ⌘N / ⌘T |
| Nouvelle fenêtre privée | ⇧⌘N |
| Accès rapide… | ⇧⌘J |
| Onglet précédent / suivant | ⇧⌘[ / ⇧⌘], ou ⇧⌃Tab / ⌃Tab |
| Afficher l’onglet 1 à 8 / le dernier | ⌘1–⌘8 / ⌘9 |
| Renommer l’onglet courant | Double-clic sur le titre de l’onglet, ou clic droit ▸ Renommer l’onglet… |
| Diviser le volet à droite / vers le bas | ⌘D / ⇧⌘D |
| Déplacer le focus entre les volets | ⌥⌘ + touche fléchée |
| Redimensionner le volet actif | ⌃⌘ + touche fléchée |
| Remplir la fenêtre avec un volet, puis revenir | ⇧⌘↩ (Agrandir le volet) |
| Donner la même taille à tous les volets | Égaliser les volets (palette de commandes) |
| Fermer le volet, l’onglet ou la fenêtre | ⌘W |
| Rétablir le volet que vous venez de fermer | ⇧⌘T |

- Renommez un onglet directement dans son titre : double-cliquez, ou choisissez Renommer l’onglet… dans son menu
  contextuel. Retour enregistre, Échap annule, et un nom vide rétablit le titre automatique. Les noms personnalisés
  survivent à la sortie du shell et à la restauration des sessions. Les menus contextuels de l’onglet et du terminal
  proposent aussi Nouvel onglet, et le bouton **+** de la barre d’outils en ouvre un aussi ; la
  rangée d’onglets n’a pas de **+** à elle.
- **Les onglets entre fenêtres.** Faites glisser un onglet hors de la rangée, vers le bas, et relâchez : il a sa propre
  fenêtre ; sur la rangée d’une autre fenêtre, il y passe. Ses volets continuent de tourner. **Fenêtre ▸ Déplacer l’onglet
  vers une nouvelle fenêtre** et le menu de l’onglet font le premier, **Fenêtre ▸ Fusionner toutes les fenêtres** réunit
  tous les onglets dans la fenêtre de devant. Un onglet tiré au bout d’une rangée qui défile entraîne la rangée.
- **Agrandir le volet** est temporaire : rien n’est fermé et aucun processus n’est dérangé.
- **Rouvrir le volet fermé** rétablit la place, la taille et le répertoire de travail du volet — pas le programme qui y tournait.
- Fermer un volet où une commande tourne encore demande d’abord confirmation (`confirm-close`).
- **Restauration des fenêtres.** Quittez et relancez : chaque fenêtre revient avec ses onglets, ses divisions, la position
  de ses séparateurs et le répertoire de travail de chaque volet (`restore-windows`, activé par défaut). Chaque volet
  démarre un nouveau processus ; le texte du terminal et les tâches en cours ne sont pas restaurés.
- **Préréglages.** Un préréglage est un shell, un dossier et un environnement nommés, définis dans le fichier de
  configuration. **Shell ▸ Nouveau volet avec préréglage** en ouvre un ; maintenez ⌥ pour l’ouvrir dans une fenêtre à
  part ([Presets](../../CONFIGURATION.md#4a-presets)).
- Les nouvelles fenêtres s’ouvrent à `columns` × `rows` cellules (120 × 30 par défaut).

Pour rappeler le terminal depuis une autre app, enregistrez dans **Réglages ▸ Clavier et souris ▸ Raccourci global du terminal** une combinaison avec ⌘ ou ⌃, ou ⌥Espace (`recall-hotkey = alt+space`). Cette fonction est désactivée par défaut. Si Corta est lancé, elle rappelle la dernière fenêtre ordinaire disponible, même réduite. Elle ignore les fenêtres privées et les dialogues ouverts. Sans cible, rien ne s’ouvre. Appuyez à nouveau dans cette fenêtre pour revenir à l’app initiale si elle fonctionne toujours.

<a id="quick-jump-and-git-worktrees"></a>

### Accès rapide et arbres de travail Git

Avec ⇧⌘J ou **Fenêtre ▸ Accès rapide…**, saisissez un projet, une branche, un programme, un dossier ou un hôte SSH. Sélectionnez avec ↑↓ et validez avec Retour l’action à droite pour activer un volet, retrouver un échec, ouvrir un espace enregistré ou lancer un shell dans un dossier. Échap ferme la liste.

**Arbres de travail Git** se limite aux copies de travail repérées dans les répertoires locaux confirmés des volets actifs. Une HEAD détachée affiche l’identifiant court du commit. Corta lit les métadonnées sans lancer Git. Les dossiers récents nécessitent l’historique des répertoires.

![Les arbres de travail Git main et fix/login dans l’accès rapide](../../brand/quick-jump.png)

<a id="workspaces"></a>

## Espaces de travail

Disposez les onglets et les volets du projet dans une seule fenêtre, puis choisissez
**Fichier ▸ Enregistrer la fenêtre comme espace de travail…**. Le nom doit contenir au moins un caractère visible.
Deux noms qui ne diffèrent que par la casse sont considérés comme identiques.
À l’aide du schéma numéroté, vérifiez le dossier de départ ou l’action manuelle de
chaque volet. Corta retient aussi les noms d’onglets personnalisés, les proportions
des volets, la taille de la fenêtre, l’onglet sélectionné et le volet qui recevra la saisie
dans chaque onglet. Vous pouvez garder des fenêtres ordinaires ouvertes à côté.

<a id="switch-projects"></a>

### Passer d’un projet à un autre

Appuyez sur **⌥⌘P** ou choisissez **Fenêtre ▸ Espaces de travail**. Le menu reste disponible même
si aucune fenêtre de terminal n’est ouverte. Le bouton des espaces de travail se trouve
par défaut à côté de « Connexion ». Si la fenêtre est étroite,
survolez ce bouton pour lire le nom complet.

![Deux espaces de travail ouverts et trois espaces fermés](../../brand/workspace-switcher.png)

- **Ouverts** regroupe les fenêtres par ordre d’utilisation récente, la fenêtre active en dernier.
  Vous retrouvez les tâches en cours, l’onglet actif, le point d’insertion, le brouillon,
  la sélection et la position de défilement. **⌥⌘B** ramène à l’espace précédent.
  Répétez le raccourci pour alterner entre deux projets. Depuis une fenêtre ordinaire,
  il ramène au dernier espace utilisé.
- **Fermés** classe les dispositions par nom. L’ouverture démarre de nouveaux shells locaux.
  Si la fermeture attend une confirmation, vous revenez à la demande en cours.
- Saisissez un nom ou une partie du chemin enregistré. Les dossiers parents permettent
  de distinguer les dossiers homonymes. `+3` indique trois autres dossiers de départ.
  Déplacez la sélection avec ↑ et ↓, puis validez avec Retour. Si tous les espaces sont fermés
  et que la recherche est vide, sélectionnez d’abord une disposition. La palette de commandes
  (**⇧⌘P**) permet aussi de rechercher un espace.
- Échap annule d’abord la composition de texte en cours, puis efface la recherche et enfin
  ferme la liste. Un clic en dehors de la liste la ferme sans être transmis au terminal.

Dans la palette de commandes, chaque agent porte une indication telle que **Dev › Build › Volet 2**.
Pour les fenêtres ordinaires, elle commence par l’onglet. **⌥⌘J** parcourt les volets qui attendent
votre intervention, dans l’ordre d’arrivée des demandes.

<a id="update-or-reopen-a-layout"></a>

### Enregistrement en temps réel et réouverture

Les espaces de travail ouverts sont enregistrés automatiquement à mesure que vous travaillez (avec un léger délai, puis immédiatement à la fermeture de la fenêtre ou à la sortie).
Onglets ajoutés ou fermés, divisions, proportions, taille de la fenêtre, titres personnalisés, onglet sélectionné, volet actif et dossiers locaux confirmés (`cd`) sont mémorisés sans mise à jour manuelle.

Si le dernier enregistrement échoue ou prend trop de temps, vous pouvez annuler la fermeture et réessayer. Si vous quittez Corta, les dernières modifications risquent d’être perdues.

- **⌘W** ferme le volet ou l’onglet actif et le retire de l’espace. Fermer le dernier volet ferme la fenêtre en le conservant.
- **⇧⌘W** ou le bouton de fermeture range tout l’espace avec ses onglets ouverts, prêt à être rouvert via **⌥⌘P**.
- Les connexions distantes et préréglages restent manuels ; les cartes hors ligne, l’utilisation ponctuelle du dossier de départ et un `ssh` saisi manuellement conservent le démarrage enregistré.
- Pour garder une copie distincte et associer la fenêtre à un nouvel espace, choisissez **Fichier ▸ Enregistrer la disposition actuelle sous…**.

Avant de rouvrir l’espace, Corta vérifie que chaque onglet tient à l’écran. Au besoin, consultez le numéro,
le nom et les dimensions minimales des onglets concernés. Réduisez la taille des caractères ou réessayez
sur un écran plus grand. Si un dossier est inaccessible, réessayez dans le volet, choisissez un autre
dossier ou utilisez votre dossier de départ pour cette fois. Les connexions et les préréglages attendent
votre choix. Le dossier de secours ouvre un shell local. Sur chaque fiche, choisissez une action avec
**Tab** ou **⇧Tab** et validez avec Retour. Ces choix ponctuels laissent la disposition intacte.
Les volets en attente le restent après restauration.

<a id="reuse-a-layout-in-another-folder"></a>

### Réutiliser une disposition dans un autre dossier

Dans le menu **…** de l’espace de travail, choisissez **Réutiliser la disposition dans un autre dossier…**. Indiquez le
dossier source et un dossier de destination existant. Cliquez sur **Aperçu des modifications**
pour vérifier le dossier de démarrage de chaque volet. L’aperçu reprend la dernière
disposition enregistrée.

**Ouvrir temporairement** ouvre une fenêtre ordinaire. **Enregistrer comme nouvel espace** crée une copie
indépendante. Si vous avez déplacé le projet, choisissez **Modifier les chemins de l’espace de travail…** puis
**Mettre à jour les dossiers de démarrage**.
Après le déplacement d’un dossier d’espace de travail, vérifiez le chemin proposé avant de confirmer.

Vérifiez les liens et les chemins qui sortent du projet. S’il manque un dossier, choisissez
un autre emplacement ou **Laisser en attente**. Un volet local en attente propose seulement
de choisir un dossier : il ne démarre pas dans le dossier personnel et ne conserve pas la
destination non confirmée. Corta ne déplace aucun fichier.

<a id="move-tabs-and-manage-saved-layouts"></a>

### Déplacer des onglets et gérer les dispositions

Détachez l’un des onglets pour créer une fenêtre ordinaire. Si l’onglet est seul, le faire glisser
dans un espace vide déplace la fenêtre. Les tâches continuent lorsque vous déposez un onglet
dans une autre fenêtre. Les deux espaces enregistrent automatiquement leurs onglets. Quand le dernier onglet quitte
la fenêtre source, elle se ferme en conservant sa dernière disposition.

**Fenêtre ▸ Fusionner toutes les fenêtres** conserve l’onglet sélectionné et ignore les fenêtres qui affichent une feuille de dialogue.
Si un espace est concerné, vérifiez la destination et les espaces qui seront fermés.
Quand les deux types de fenêtres sont ouverts, une fenêtre ordinaire propose aussi **Fusionner les fenêtres ordinaires uniquement**.
L’espace de destination enregistre les onglets importés. Les espaces fermés conservent leur propre disposition.

Avec **…** sur une ligne ou **Fenêtre ▸ Espaces de travail ▸ Gérer les espaces de travail…**, vous pouvez consulter la disposition et les chemins complets
(⌘I), renommer l’espace (⌘R) ou le supprimer (⌘Delete). Sous **Réglages ▸ Confidentialité et sécurité ▸ Données locales**, vérifiez le nombre et la liste
avant de tout effacer. Les fenêtres ouvertes deviennent des fenêtres ordinaires. Les fichiers du projet,
la restauration des fenêtres, l’historique et les copies de fichiers distants sont conservés.
Les noms et les chemins locaux confirmés sont enregistrés en clair dans `workspaces.json`.

**Disposition des fenêtres avant la mise à niveau.** Avant de remplacer pour la première fois un fichier
`state.json` lisible dans l’ancien format, Corta en conserve une copie dans `state.pre-v2.json`.
Si une copie existe déjà et que son contenu diffère, Corta laisse les deux fichiers intacts.

Effacer tous les espaces de travail supprime uniquement les dispositions enregistrées et les signets des
dossiers correspondants (`workspace-folders.plist`). Si vous désactivez `restore-windows`, Corta supprime
le fichier `state.json` actuel et le marqueur `restore-in-progress` au prochain enregistrement de la disposition
des fenêtres ou à la fermeture de l’application. Aucune de ces opérations ne supprime `state.pre-v2.json`,
`state.failed-restore.json` ni `state.unread.json`. Ces copies de secours peuvent contenir des chemins
confidentiels et n’expirent pas.

<a id="restore-a-v192-layout"></a>

**Revenir manuellement à la v1.9.2.** Cette version ignore les fenêtres enregistrées au format 3 ou 4.
Quittez Corta et ouvrez `~/Library/Application Support/Corta/`. Ne poursuivez que si `state.pre-v2.json` existe. Sauvegardez
séparément ce fichier et le fichier `state.json` actuel. Déplacez le fichier `state.json` actuel dans un autre
dossier, puis copiez `state.pre-v2.json` sous le nom `state.json` dans le dossier d’origine. Lancez la v1.9.2
avec `restore-windows` activé. Seule l’ancienne disposition des fenêtres peut être restaurée. Cette opération
ne convertit pas les espaces de travail de la V2 et ne rétablit pas les processus en cours d’exécution.

<a id="mobile-simulators"></a>
## Simulateurs mobiles

[Créer un appareil et rechercher des apps](#simulators) · [Autorisations du simulateur](#simulator-cli-permissions)

Cliquez sur le téléphone dans la barre d’outils et choisissez un appareil ou « Nouveau simulateur ». iOS nécessite un environnement Xcode compatible. Pour Android, installez le SDK, l’émulateur et une image système. Avec une version compatible de Xcode, le cadre de l’iPhone Duo intègre les commandes Apple pour pivoter, replier, entrouvrir et déplier l’appareil. Sans cadre, utilisez « Déplier » ou « Replier ». Arrêtez l’enregistrement avant de changer d’écran et relancez-le ensuite.

Les quatre boutons du Duo ont la même largeur et leurs icônes restent droites. Survolez le nom de l’appareil pour afficher son état. La couleur orange indique le démarrage ou l’attente de la première image. À 1×, un bref glissement rapide vers le bas ferme le tiroir d’applications des lanceurs Pixel et Launcher3 compatibles. Hors mode économie d’énergie, l’aperçu utilise davantage de pixels pour les petits caractères.

Avec les versions compatibles, le téléphone replié apparaît plus grand sans modifier la résolution des captures. Sous iOS 27.3, l’écran peut devenir noir pendant le changement de dalle. Après la fermeture en mode paysage, le contenu peut apparaître à l’envers. Attendez que le texte soit lisible avant de toucher l’écran ou de faire une capture. Si vous repliez l’appareil après deux rotations, le contenu peut rester de côté.

Après une rotation ou un pliage, utilisez `find` pour actualiser la position du contrôle. Les coordonnées des gestes dans la CLI ont pour origine le coin supérieur gauche de l’écran visible.

Masquer la barre latérale laisse l’appareil en marche. **Éteindre** l’arrête pour toutes les fenêtres et toutes les apps. Terminez l’exportation des enregistrements avant de redémarrer, d’effacer ou de supprimer un appareil. Si la sélection change avant la confirmation, actualisez la liste et vérifiez à nouveau la cible. Corta conserve les images disque Android s’il ne peut pas confirmer l’arrêt de l’appareil ou vérifier la concordance entre l’index, le répertoire et l’identifiant de l’appareil. Gérez les AVD dont vous avez personnalisé l’emplacement dans Android Studio.

Android demande par défaut 2 Gio de mémoire pour le système invité et conserve la résolution et la fréquence de rafraîchissement. Pour les scripts et agents IA, activez `simulator-cli`, désactivé par défaut, puis ouvrez un nouveau volet.

Si `corta sim capabilities` affiche `pinch`, utilisez `corta sim pinch out` pour agrandir le contenu dans l’app iOS et `corta sim pinch in` pour le réduire. Le pincement sur le trackpad règle le zoom de l’aperçu.

Sur Android avec capteur de charnière, choisissez la position ou l’angle dans les options d’affichage. La rotation préserve le verrouillage de l’écran. Faites glisser avec Option pour simuler deux doigts.

Pour agrandir, double-cliquez en maintenant Commande ou écartez deux doigts sur le pavé tactile. Cliquez sur le facteur de zoom en haut pour ajuster la vue. L’aperçu Android demande davantage de pixels dans la limite de la résolution de l’écran actif. Les captures conservent la résolution de l’appareil.

Dans le même volet, consultez `corta sim status --json` et utilisez `--expect-udid` + `--selection-epoch` pour détecter un changement de sélection. En cas de `DEVICE_CHANGED`, vérifiez à nouveau la cible. Pour les angles intermédiaires du Duo avec `corta sim hinge`, il faut le [lanceur de tests](../../../scripts/simulator-runner/README.md) facultatif pour iOS 27.3 ou version ultérieure.

[Configuration et commandes](../../CONFIGURATION.md#simulator-testing) · [Mesures](../../PERFORMANCE.md#android-emulator-measurements)

<a id="text-fonts-and-themes"></a>

## Texte, polices et thèmes

- **Police.** Réglages ▸ Apparence ▸ Police liste la police système à largeur fixe (par défaut) et chaque famille à
  chasse fixe installée que Corta peut placer sur sa grille, en deux groupes : Polices Apple (fournies avec macOS, ou les
  polices à la demande d’Apple une fois téléchargées dans Livre des polices) et Installées par vous. La ligne sous le menu
  indique d’où vient la police choisie et si elle apporte ses propres caractères CJK — une telle famille dessine aussi les
  lettres et symboles dans son style CJK, un `~` surélevé par exemple. `font-family` dans le fichier de configuration est le
  même réglage. `font-size` vaut 13 pt par défaut, de 10 à 24 pt en points entiers. La page offre un aperçu de la police,
  des couleurs et du curseur.
- **Graisse et interligne.** La graisse est Maigre, Normale (par défaut) ou Medium ; une police sans cette graisse utilise
  sa normale, et le texte en gras est toujours le gras propre de la police. L’interligne va de 1,0 à 1,4 fois la taille
  de police, 1,18 par défaut ; une police qui a besoin d’une ligne plus haute la conserve, donc rien n’est rogné.
  Chaque caractère de chaque langue partage une même taille de cellule et une même ligne de base.
- **Caractères absents de la police.** Le chinois, le japonais et le coréen viennent des polices de macOS : les
  idéogrammes Han de PingFang SC, PingFang TC, Hiragino Sans ou Apple SD Gothic Neo selon la langue du système, les kana
  de Hiragino Sans et le hangul d’Apple SD Gothic Neo quelle que soit la langue. Pour les dessiner dans une police de votre
  choix — Menlo pour les lettres et Sarasa Gothic ou LXGW WenKai pour le chinois, par exemple —, choisissez-la sous
  **Police CJK** (`font-family-cjk`). Toute police installée contenant des caractères chinois, japonais ou coréens est
  listée, à chasse fixe ou non : elle ne dessine que ces caractères, centrés dans leurs deux cellules, et la police
  principale garde la taille de cellule. Les emoji viennent d’Apple Color Emoji — ou, avec Emoji réglé sur
  Monochrome si possible, sous forme de glyphe texte quand Apple Symbols ou Menlo en a un. Un caractère large est centré
  dans ses deux cellules. Désactivez **Utiliser d’autres polices pour les caractères manquants** pour ne voir que la
  police choisie, avec un rectangle là où elle n’a pas de glyphe.
- **Caractères de largeur ambiguë.** Réglages ▸ Terminal ▸ Caractères de largeur ambiguë rend `±`, `§`, le grec, le
  cyrillique et les autres caractères « East Asian Ambiguous » larges de deux cellules, pour les logiciels écrits pour
  des terminaux CJK. Cela s’applique à la sortie écrite ensuite ; un shell ou un éditeur qui mesure lui-même le texte
  peut encore les compter comme une seule cellule.
- **Soulignements.** Les programmes peuvent dessiner des soulignements simples, doubles (`SGR 21` ou `4:2`) et ondulés
  (`SGR 4:3`, les diagnostics de Neovim) ; pointillés et tirets sont dessinés en simple. Le texte clignotant (`SGR 5`) est
  conservé mais pas animé.
- **Zoom.** ⌘= / ⌘− / ⌘0 ou un pincement agrandissent le texte, le réduisent ou reviennent à la taille configurée, dans la
  fenêtre courante uniquement. Le zoom ne modifie jamais le fichier de configuration. Les changements de police ne
  déplacent ni ne redimensionnent jamais la fenêtre : les lignes et colonnes visibles s’y réajustent, et ce qui reste
  d’une cellule apparaît en fond sous la dernière ligne.
- **Thème.** Trois thèmes intégrés, `corta`, `solarized` et `mono`, chacun en variante claire et sombre ;
  `appearance = auto` suit macOS quand il bascule. Les modes clair et sombre choisissent leur thème séparément dans
  Réglages → Thèmes — un Solarized clair à côté d’un Corta sombre s’écrit `theme = light:solarized,dark:corta`. Un
  changement fond la fenêtre vers ses nouvelles couleurs. Vous pouvez définir votre propre thème via
  **Présentation ▸ Éditeur de thème…** ou dans le fichier de configuration, ou hériter d’un thème et changer quelques
  couleurs ([Themes](../../CONFIGURATION.md#4-themes)).
- **Boutons.** Les actions principales utilisent la couleur d’accentuation de macOS. Corta choisit un texte clair ou foncé selon le fond. Changer le thème du terminal ne modifie pas la couleur des boutons. Dans une fenêtre inactive, un bouton peut apparaître en gris même si l’action est disponible. Lorsque le verre perd sa teinte, les segments et les symboles sélectionnés s’adaptent à l’apparence claire ou sombre de la fenêtre.
- **Unicode.** Le texte chinois, japonais et coréen occupe deux colonnes et s’aligne avec le reste ; emoji, signes
  combinants, drapeaux et séquences d’emoji forment chacun une grappe. Les caractères absents de la police viennent des
  polices de secours du système. Les séquences de présentation emoji standardisées (un caractère texte suivi de VS16,
  comme ⚠️ ou ✍️) occupent deux colonnes ; la présentation texte reste étroite.
- **Méthodes de saisie.** Pinyin, kana, hangul et toutes les autres méthodes de saisie de macOS composent sur place, avec
  la fenêtre de candidats à côté du curseur.
- **Couleurs vraies.** Couleur 24 bits, palette de 256 couleurs, gras, italique, souligné, barré, atténué et inversé.
- **⌥ comme Meta.** Désactivé par défaut, pour que ⌥ tape les caractères de la disposition. Mettez
  `option-as-meta = true` pour des touches Meta à la manière d’Emacs.
- **Bip.** Un éclair du volet (`bell = visual`), ou un son (`bell = audible`).

Dans **Réglages ▸ Clavier et souris**, les deux touches ⌥ utilisent `inherit` et suivent `option-as-meta`, désactivé par défaut. Avec `left-option = meta`, la gauche envoie le préfixe Échap. Avec `right-option = text`, la droite permet les accents.

**Présentation ▸ Diagnostic des polices…** affiche la taille des cellules, les polices réellement utilisées et les glyphes manquants pour huit exemples du volet actif, dont des caractères latins, han, kana et hangul, un emoji et trois symboles Nerd Font. Les ligatures sur plusieurs cellules ne sont pas prises en charge.

<a id="private-sessions-and-sharing"></a>

## Sessions privées et partage

Choisissez **Fichier ▸ Nouvelle fenêtre privée** (⇧⌘N). Les nouveaux onglets et volets restent privés. Corta les exclut de la restauration, de l’enregistrement des dispositions, de la réouverture, des recherches partagées et des échecs récents. Les dossiers et hôtes SSH récents, notifications des programmes, transferts aux agents et identifiants de la CLI du simulateur sont désactivés. Corta demande au shell de ne pas écrire d’historique sur disque. Vos scripts et services distants peuvent garder des traces.

Depuis une fenêtre privée, **Projets distants…** utilise un panneau distinct. SSH et SFTP restent privés. Enregistrer ou supprimer explicitement un projet modifie la liste partagée. L’édition distante gérée est désactivée. Les téléchargements et exports restent sur disque.

Une fenêtre privée dispose de son propre navigateur SFTP. Vous pouvez y envoyer et télécharger des fichiers
manuellement, utiliser Coup d’œil et partager des fichiers. Même si vous fermez la fenêtre, Corta ne peut pas
supprimer les copies déjà enregistrées par d’autres apps.

**Réglages ▸ Confidentialité et sécurité ▸ Conserver les copies automatiques sur ce Mac uniquement**

Dans une fenêtre ordinaire, les copies automatiques restent sur ce Mac par défaut. Pour copier uniquement à la main, réglez `copy-on-select = false`. `copy-on-select-local-only = false` autorise le presse-papiers universel. En privé, les copies automatiques et l’écriture par les programmes sont bloquées même avec `allow-clipboard-write = true`. ⌘C copie localement. D’autres apps sur ce Mac peuvent lire la copie.

Dans **Shell ▸ Commandes et sortie**, choisissez **Envoyer la sélection au panneau de l’agent** ou **Envoyer la sortie de la dernière commande au panneau de l’agent**, puis un agent local de la même fenêtre. L’aperçu masque localement les mots de passe et jetons courants, URL avec identifiants, clés privées et chemins personnels. Vous pouvez omettre la source, masquer un chemin littéral supplémentaire ou désactiver le masquage pour ce transfert. Vérifiez tout l’aperçu, car la détection peut manquer des secrets. La confirmation ajoute le texte au brouillon sans l’envoyer.

![Aperçu du brouillon destiné à l’agent avec le jeton d’exemple masqué](../../brand/agent-draft.png)

<a id="simulator-cli-permissions"></a>

**Autorisations du simulateur**

La barre latérale fonctionne sans la CLI, désactivée par défaut. Dans **Réglages ▸ Simulateurs**, définissez les limites et activez la CLI dans l’assistant. Par défaut, vous pouvez autoriser la capture, le contrôle et l’installation. L’arrêt est désactivé. Ignorez les règles d’IA facultatives pour préserver les fichiers des outils. Dans un nouveau volet ordinaire, vérifiez la détection et l’état limité avec `corta sim status --json`. Pour `run --app`, autorisez le contrôle et l’installation.
Indiquez le chemin absolu d’une `.app` pour le simulateur iOS ou d’un `.apk` Android déjà présent sur le Mac.

Dans le volet concerné, ouvrez **Shell ▸ Terminal et connexion ▸ Autorisations du simulateur…**, sélectionnez les droits puis **Autoriser 15 min**. Vous pouvez y voir la durée restante et choisir **Révoquer les droits**. Les réglages limitent les droits possibles. Les processus munis des identifiants du volet les partagent. Un nouveau shell exige une nouvelle autorisation.

<a id="personalizing-the-terminal"></a>

## Personnaliser le terminal

<a id="cursor-appearance"></a>

### Apparence du curseur

Ouvrez Réglages (⌘,) → Apparence → Curseur. Choisissez Bloc, Barre ou Souligné, puis activez Faire clignoter le curseur
si vous le souhaitez. Par défaut : **Bloc, sans clignotement**. Les trois formes et l’interrupteur indépendant donnent six
combinaisons. Ce sont aussi `cursor-shape` et `cursor-blink` dans le fichier de configuration. Les changements
s’appliquent aux volets ouverts. Les programmes du terminal peuvent choisir temporairement leur propre forme et leur
propre clignotement via DECSCUSR ; le paramètre 0 ou une réinitialisation du terminal ramène à vos valeurs configurées.
Le clignotement s’interrompt lorsqu’un volet est inactif, masqué ou affiche l’historique.

<a id="input-source-indicator"></a>

### Indicateur de source de saisie

Le terminal actif affiche un petit badge dans la barre d’outils en haut à droite de la fenêtre : `A` pour une saisie
directe confirmée, `中` pour le chinois, `あ` pour le japonais et `한` pour le coréen. Les autres sources affichent leur
code de langue. Survolez-le pour le nom complet de la source. Un badge neutre identifie les sources dont macOS ne signale
pas le mode de saisie interne, y compris les IME tiers dotés de leur propre bascule vers l’anglais. Corta ne devine jamais
ce mode à partir du texte tapé et ne change jamais la source de saisie.

Réglages ▸ Clavier et souris ▸ Indicateur de source de saisie propose **Automatique** (par défaut),
**Toujours dans le volet actif** ou **Désactivé**. Par défaut, l’indicateur n’apparaît que chez les utilisateurs ayant
activé une disposition de clavier non latine ou un IME ; les configurations uniquement latines restent épurées. Revenir à
une disposition latine laisse un `A` discret sur un fond pâle — gris dans la barre d’outils, dans la couleur de texte du
thème à côté de l’invite. À côté de l’invite, les dispositions non latines et les modes d’IME intégrés utilisent une teinte
indigo douce ; dans la barre d’outils, toute source est grise, le glyphe seul les distinguant. À côté de l’invite, les couleurs suivent la luminosité du thème du terminal plutôt que
celle de macOS. Dans la barre d’outils, le badge reste pendant qu’un programme tourne — Claude Code, un éditeur —, car il
ne masque aucune sortie. Au bord droit de la ligne de commande, l’intégration du shell le masque pendant l’exécution des
commandes en mode **Automatique**. **Toujours** peut le garder pendant la sortie des commandes. Les deux modes d’invite le
masquent pendant la lecture de l’historique ou l’utilisation d’un programme en écran alternatif.

Le réglage **Position** propose **Barre d’outils de la fenêtre** (par défaut) ou **Bord droit de la ligne de commande**.
Le badge de la barre d’outils est indépendant des boutons Connexion et Nouvel onglet et reste fixe quand les commandes
s’allongent ou passent à la ligne. Le désactiver ou choisir la ligne de commande retire son emplacement et son espacement
de la barre d’outils. Sur la ligne de commande, les commandes longues déplacent le badge vers une ligne libre plus bas,
toujours au bord droit ; il se masque quand il ne reste aucune ligne sûre, et n’insère jamais de ligne ni ne fait défiler
le programme enfant. Les couleurs de saisie directe et d’IME acceptent des valeurs hexadécimales ; videz un champ pour le
style discret par défaut.

[Badge de source de saisie chinoise](../../brand/input-source-indicator.png) ·
[Évitement des commandes longues](../../brand/input-source-long-command.png)

<a id="optional-local-system-status"></a>

### État du système local (facultatif)

Ouvrez Réglages (⌘,) → Apparence, activez Afficher l’état du système sous Barre d’état inférieure, puis choisissez les indicateurs à afficher :
utilisation du CPU, charge du système, utilisation de la mémoire, débits réseau, espace disque libre et état thermique.
Elle est désactivée par défaut ; chaque indicateur a son propre interrupteur. Cliquez sur la barre pour voir le nom de
l’hôte local, la version de macOS, la puce, le nombre de cœurs et la mémoire totale. La barre indique Local même dans un
volet SSH ; elle ne surveille pas un serveur distant. Dans une fenêtre étroite, cliquez pour voir tous les indicateurs choisis.

L’interface réseau est automatique par défaut. Une seule interface principale est mesurée, si bien que le trafic VPN ne
s’ajoute pas au trafic physique. Saisissez un nom d’interface précis dans les réglages pour mesurer celle-là. La mesure
s’arrête tant que toutes les barres activées sont masquées. L’état thermique est un rapport de macOS en quatre niveaux,
pas une température.

Les mesures sont centrées sous le terminal. Les débits descendant et montant ont chacun leur colonne. Quand la fenêtre
rétrécit, la barre masque dans l’ordre la charge, l’espace libre, les deux débits ensemble, la mémoire, le CPU
et l’état thermique. « Local » reste visible. Les jauges du CPU et de la mémoire sont grises en dessous de 75 %,
orange à partir de 75 % et rouges à partir de 90 %. L’infobulle, VoiceOver et les détails de l’hôte donnent
toutes les mesures sélectionnées.

<a id="creating-and-editing-themes"></a>

### Créer et modifier des thèmes

Réglages → Thèmes → Nouveau, à côté de Mode clair ou Mode sombre, ouvre un éditeur graphique ; ce que vous enregistrez
devient le thème de ce mode. Nommez votre copie, basculez entre les variantes sombre
et claire, et changez les couleurs avec des sélecteurs ou des valeurs HEX. L’aperçu se met à jour sans modifier les
fenêtres du terminal. Enregistrer le thème l’active et le conserve ; Annuler garde votre thème précédent. Les thèmes
personnalisés proposent Modifier le thème. Restaurer les couleurs source réinitialise la variante courante. Vous pouvez
toujours modifier le même fichier de configuration à la main. Si ce thème personnalisé change en dehors de l’éditeur,
rouvrez l’éditeur avant d’enregistrer.

Présentation → Éditeur de thème ouvre directement l’édition graphique des couleurs. Présentation → Détails de l’hôte local
affiche la configuration de l’hôte sans nécessiter la barre d’état facultative. Le même bouton de détails de l’hôte se
trouve dans Réglages → Terminal. Les aperçus d’Apparence suivent immédiatement les changements de mode explicites et
montrent la forme et le clignotement du curseur choisis. Les programmes du terminal peuvent toujours remplacer
temporairement le style du curseur.

<a id="compact-tab-indentation-zsh"></a>

### Indentation compacte avec Tab (zsh)

Les sessions zsh locales standard chargent automatiquement les hooks fournis quand les suggestions de dossiers ou
les suggestions de l’historique sont activées (les deux le sont par défaut). Vous n’avez pas besoin de modifier vos fichiers de démarrage. Si vous utilisez des arguments zsh
personnalisés ou avez désactivé ce démarrage automatique, installez ou mettez à jour l’intégration du shell dans
Réglages → Terminal, puis ouvrez un nouveau shell. Avec ces hooks chargés, Tab sur une ligne de commande ne contenant que
des espaces insère quatre espaces. Tab après du texte de commande conserve la complétion existante. C’est un widget ZLE ;
les taquets de tabulation de la sortie du terminal restent à huit colonnes, et les programmes plein écran continuent de
recevoir la touche Tab. Sans l’intégration, le shell garde son propre comportement pour Tab.

<a id="language"></a>

### Langue

L’aide et « À propos de Corta » ouvrent le guide anglais de `main`. Sélectionnez une traduction en haut de page. Le site propose un lien distinct vers le guide de la version publiée si le tag le contient.

Dans **Réglages ▸ Général ▸ Langue de l’app**, choisissez l’anglais, le chinois simplifié ou traditionnel,
le japonais, le coréen, l’allemand, le français, l’espagnol ou le portugais du Brésil. **Suivre le système** utilise
la langue choisie par macOS pour Corta. Quittez et rouvrez Corta pour appliquer ce choix.
La région de macOS et les paramètres régionaux du shell restent inchangés.

<a id="when-a-session-ends"></a>

## Quand une session se termine

Un volet conserve sa sortie après la fin du shell : la sortie est légèrement assombrie et un panneau dit en une phrase ce
qui s’est terminé et comment — le code de sortie, ou le signal qui l’a arrêté. Le curseur disparaît, mais le défilement,
la sélection, la copie et la recherche ⌘F fonctionnent toujours autour du panneau. **Nouvelle session** relance le shell
ou le préréglage dans le volet ; **Fermer le panneau** le ferme. Une session SSH connectée directement indique à quel hôte
elle était connectée et propose **Reconnecter** pour établir une nouvelle connexion ; le code de sortie 255 de ssh est
expliqué comme un réseau coupé ou un hôte qui ne répond plus. Les deux boutons effacent la sortie au-dessus — le panneau
le dit — et la nouvelle session démarre à la taille et à la taille de police du volet. Quitter Python ou un autre
programme pour revenir à un shell actif ne termine pas la session du terminal.

Quand l’entrée ou la sortie d’une session échoue, ou qu’un volet ne s’affiche plus, le même panneau propose **Réessayer**
ou, pour une connexion, **Reconnecter** ; le texte d’erreur du système est sous **Détails**.

![Session terminée conservant sa dernière sortie et les actions de reprise](../../brand/session-ended.png)

<a id="scrollback-search-and-selection"></a>

## Historique, recherche et sélection

- **Défilement.** Le trackpad ou la molette, ou ⇧PageUp / ⇧PageDown, ⇧Home / ⇧End. Chaque session conserve
  `scrollback-lines` lignes d’historique (10 000).
- **Recherche.** ⌘F ouvre la barre de recherche sur l’historique ; ⌘G et ⇧⌘G vont au résultat suivant et précédent.
  **Respecter la casse** et **`*`** (expression régulière) s’y activent, et leur état est mémorisé dans le fichier de
  configuration (`search-case-sensitive`, `search-regex`). La barre se place en haut à droite du volet et passe en bas
  tant que le curseur ou le résultat courant se trouverait dessous ; dans une division étroite, elle se rétrécit plutôt
  que de couvrir le volet. Chaque volet a sa propre barre.
- **Sélection.** Faites glisser pour sélectionner, double-cliquez pour un mot, triple-cliquez pour une ligne. Dans une fenêtre ordinaire, la
  sélection terminée est copiée aussitôt (`copy-on-select`) ; ⌘C copie aussi. Une copie est confirmée par une bande de lumière qui
  glisse une fois le long du texte copié (un seul flash doux avec Réduire les animations), ou par un message si le texte est
  hors de vue. Dans un programme qui utilise la souris —
  `vim`, `htop` —, maintenez ⌥ en commençant à faire glisser pour sélectionner du texte malgré tout
  (`mouse-override-modifier`).
- **Coller.** ⌘V. Le texte collé est marqué comme collage (bracketed paste), si bien qu’un shell qui le prend en charge —
  zsh, fish, bash 5.1 ou ultérieur — insère une commande collée sans l’exécuter avant que vous appuyiez sur Retour.
  Un programme peut activer le bracketed paste sans le comprendre réellement, donc Corta avertit
  avant de coller un texte contenant un saut de ligne dans les deux cas. Il avertit aussi pour un tube
  vers un shell (ou `bash <(curl …)` et ses variantes), sudo, une suppression récursive forcée, une continuation par
  barre oblique inverse, ou des caractères invisibles / bidirectionnels. Lisez les phrases de risque et l’aperçu du texte
  avant de choisir **Coller** ou **Annuler** ; les caractères cachés apparaissent sous forme de codes comme `⟦U+202E⟧`.
  **Ne plus avertir pour ce volet** dure jusqu’à la fermeture de ce volet. La valeur par défaut `paste-warning = dangerous` équivaut à l’ancien `always`. `off` désactive les alertes ordinaires mais conserve la confirmation en production. Ce sont des motifs prudents, pas un
  analyseur de shell ni une garantie que le reste du texte est sûr. Un gros collage que le shell traite encore peut être
  annulé avec ⌃C : la partie pas encore envoyée est abandonnée et l’interruption passe directement.

  Au-delà de 64 KiB, le collage est vérifié en arrière-plan et la fenêtre reste utilisable. Un nouveau collage remplace le texte en cours de vérification. Au-delà de 4 MiB, rien n’est envoyé et Corta le signale.
- **Déposer des fichiers.** Déposez des fichiers, ou des fichiers fournis par une autre app, sur un panneau pour saisir leurs chemins entre guillemets par le canal de collage, sans Retour. Le survol ne lance aucun téléchargement. La réception est asynchrone et cesse d'attendre après 120 secondes ; les échecs s'affichent dans le panneau. Si la session ou le groupe de processus au premier plan change entre-temps, Corta abandonne le dépôt.

  **Un fichier du Finder est utilisé là où il se trouve, et Corta ne le supprime jamais. Un fichier que seule une autre app peut fournir, comme une photo ou une pièce jointe de Mail, arrive sous forme de copie temporaire :** enregistrez-le ailleurs pour le conserver. La copie disparaît à la fermeture de son panneau, y compris avec son onglet ou sa fenêtre, ou quand Corta quitte. Un programme encore en cours ne peut plus la lire, et un chemin copié ailleurs ne vaut plus. Il en va de même des anciens chemins dans l'historique de défilement et celui du shell, et ⇧⌘T rouvre un panneau sans ses copies. Déplacer le panneau vers un autre onglet ou une autre fenêtre les conserve. Si un autre programme garde un fichier ouvert ou qu'un instantané système existe, l'espace peut ne pas revenir tout de suite. **Réglages ▸ Confidentialité et sécurité ▸ Données locales** indique l'espace et propose **Nettoyer maintenant…**.
- **Clic droit.** Le volet cliqué propose Rechercher… et Copier la sortie de la commande pour la commande terminée dont la
  sortie contient la ligne cliquée ; la copie est désactivée sur les invites, sur l’écran alternatif (programmes plein
  écran) et sans intégration du shell. Sur un lien, il propose Ouvrir le lien et Copier le lien ; sur une référence
  `path:line:column`, Ouvrir le chemin et Copier le chemin. L’ouverture utilise les mêmes vérifications de lien, l’éditeur
  configuré et la confirmation distante qu’un clic. Les programmes qui reçoivent la souris reçoivent toujours les clics droits.
- **Exporter le texte…** (⇧⌘S) enregistre la sélection — ou, sans sélection, tout l’historique et l’écran — dans un fichier.
- **Effacement.** Trois commandes, car elles ne suppriment pas la même chose :

  | Commande | Écran | Historique | Modes et couleurs |
  | --- | --- | --- | --- |
  | Effacer l’écran (⌘K) | effacé ; invite prête du shell et saisie conservées | conservé | conservés |
  | Effacer l’historique | conservé | supprimé | conservés |
  | Réinitialiser le terminal | effacé | supprimé | réinitialisés |

  Avec l’intégration du shell, Effacer l’écran place l’invite prête et toute sa saisie en haut, en gardant le curseur
  d’édition, les retours à la ligne, les couleurs et les caractères larges. Il n’envoie aucune touche et n’exécute jamais
  la saisie. Une invite encore en cours d’affichage, une commande en cours ou un shell sans marqueurs d’invite prête gardent
  l’effacement habituel avec retour en haut à gauche. Les programmes sur l’écran alternatif, comme vim, restent intacts ;
  un éditeur dont l’invite a déjà défilé dans l’historique aussi, pour ne pas effacer une partie de sa saisie.

  Effacer l’historique et Réinitialiser le terminal demandent d’abord et indiquent combien de lignes seraient supprimées —
  sauf si l’historique est vide ou si `confirm-close = false` désactive la question.

<a id="inspect-a-failed-command"></a>

### Examiner un échec

Dans **Fenêtre ▸ Échecs récents…**, choisissez avec ↑↓ et appuyez sur ⌘I (**Voir les erreurs**) pour grouper les erreurs répétées par fichier, ligne et colonne. Retour rejoint la commande. **Ouvrir dans l’éditeur** utilise `open-file-command`. Les chemins relatifs partent du dossier local d’origine. À distance, il faut un chemin absolu et la même connexion active à l’hôte. **Copier le contexte** copie uniquement sur ce Mac. **Brouillon IA…** montre l’extrait masqué, le nom du volet et le code de sortie avant l’ajout au brouillon.

<a id="keyboard-copy-mode"></a>

### Mode copie au clavier

Terminez la composition et fermez **Rédiger du texte…**, puis choisissez **Édition ▸ Activer ou désactiver la copie au clavier**. Déplacez-vous avec les flèches ou `hjkl`, par mot avec `w b`, aux extrémités de la ligne avec `0 $`, du document avec `g G` et par page avec Page haut/bas. `v` ou Espace, ⇧V et ⌃V sélectionnent par caractère, ligne logique ou rectangle. `t` sélectionne une URL, une référence de fichier ou un mot. `[`, `]` et `o` sélectionnent la sortie terminée précédente, suivante ou courante. `y` ou Retour copie et quitte. Échap ou `q` quitte sans copier. La position et la sélection encore disponible sont rétablies.

<a id="reuse-a-recent-argument"></a>

### Réutiliser un argument récent

Avec **Édition ▸ Réutiliser un argument récent…**, filtrez les chemins, empreintes et branches Git, conteneurs, pods, ports et identifiants de requête ou de trace du volet. Vérifiez les guillemets puis choisissez **Ajouter au brouillon**. Un argument rejoint le brouillon du volet sans saisie dans le shell ni historique séparé. Les lignes présentant des marques habituelles d’identifiants sont ignorées.

Ces deux examens lisent à la demande jusqu’à 2 048 lignes physiques et 384 000 cellules récentes. Les lignes logiques incomplètes ou dépassant 4 096 octets UTF-8 sont ignorées. Limite de 100 diagnostics ou 80 arguments distincts. Si la source ou la session change, refaites la sélection.

<a id="links-and-file-references"></a>

## Liens et références de fichiers

- **Les URL** affichent leur cible et l’indication du ⌘-clic au survol, et s’ouvrent d’un ⌘-clic ; mettez
  `link-activation = click` pour les ouvrir d’un simple clic. Maintenez ⌘ au-dessus d’un lien — y compris un lien qu’un
  programme marque explicitement (OSC 8, comme l’affiche `ls --hyperlink`) — pour le souligner et voir sa vraie cible dans
  une infobulle avant de cliquer ; le clic lui-même l’ouvre aussitôt.
- **Références de fichiers.** Un `path:line:column` dans la sortie d’un programme — une erreur de compilation, un test
  en échec — s’ouvre dans votre éditeur d’un ⌘-clic. Indiquez à Corta quel éditeur avec `open-file-command`, en
  commençant par le chemin complet de l’éditeur, par exemple
  `open-file-command = /usr/local/bin/code --goto {file}:{line}:{column}`
  ([Following a file reference](../../CONFIGURATION.md#following-a-file-reference)).

Ouvrir une référence de fichier exige un `open-file-command` configuré. Corta n’ouvre jamais un fichier issu de la sortie
dans son application par défaut du système : certains types de fichiers exécutent du code à l’ouverture.

Un clic ouvre uniquement la cible affichée dans l’infobulle. Si la sortie a changé le texte sous le pointeur, le clic actualise seulement l’infobulle ; vérifiez-la et cliquez de nouveau. Les références `path:line:column` exigent toujours ⌘-clic, quelle que soit la valeur de `link-activation`.

<a id="shell-integration"></a>

## Intégration du shell

L’intégration du shell permet à Corta de voir où chaque commande commence et se termine. Installez-la depuis
**Réglages ▸ Terminal ▸ Intégration du shell** : elle ajoute un bloc balisé au fichier de démarrage de votre shell —
`~/.zshrc` ; pour bash, à la fois `~/.bashrc` et `~/.bash_profile` (ou le fichier de connexion que bash lit) ; ou
`~/.config/fish/config.fish` — et **Supprimer** retire exactement ce bloc. Le bloc n’est installé dans le fichier de
démarrage que lorsque vous appuyez sur le bouton. Les sessions zsh locales standard chargent aussi automatiquement les
hooks fournis par Corta, sans modifier vos fichiers de démarrage, quand **Suggestions de dossiers (zsh)** ou
**Suggestions de l’historique (zsh)** est activé (par défaut). Les arguments zsh personnalisés, bash, fish et les shells distants n’utilisent pas ce démarrage
automatique. Installez-y des hooks compatibles pour y obtenir les limites des commandes.

Lorsque les réglages signalent une intégration obsolète, choisissez **Mettre à jour** et ouvrez un nouveau shell. Mettre à
jour l’app seule ne remplace pas un bloc installé auparavant dans un fichier de démarrage.

Une fois les hooks chargés, automatiquement ou via le fichier de démarrage :

- **Marques d’invite.** Un filet fin à gauche de chaque invite, vert quand la commande a réussi et rouge quand elle a
  échoué. Un Retour vide ne dessine aucun filet et ne crée aucune entrée terminée dans l’historique des commandes.
- **Sauts.** ⌘↑ / ⌘↓ passent d’une commande à l’autre et s’arrêtent aussi aux marques qu’un programme pose avec
  `OSC 1337;SetMark` d’iTerm2 ; ⇧⌘↑ / ⇧⌘↓ d’une commande échouée à l’autre. Le code de sortie 130 correspond à une interruption, pas à un échec.
- **La sortie d’une commande.** Depuis la palette de commandes : **Copier la sortie de la dernière commande**,
  **Instantané de la sortie de la commande en cours** (ce qu’un build a affiché jusqu’ici),
  **Exporter la sortie de la commande…** vers un fichier, et
  **Ouvrir la référence de fichier dans la sortie de la commande**, qui ouvre le dernier `path:line` affiché.

<a id="search-output-across-windows"></a>

### Rechercher des sorties dans plusieurs fenêtres

L’accès rapide retrouve les volets et les projets. L’historique recherche des commandes et ⌘F parcourt le contenu du volet actif.

- **Rechercher dans l’espace de travail.** Dans une fenêtre de terminal, choisissez **Fenêtre ▸ Rechercher dans l’espace de
  travail…**. Un espace de travail enregistré recherche dans ses volets actifs ; une fenêtre ordinaire dans ses propres onglets.
  Saisissez une chaîne littérale et appuyez sur Retour. La recherche ignore la casse, suit les retours à la ligne automatiques et
  fonctionne même si le shell n’a pas signalé de code de sortie. Le numéro de ligne distingue les lignes identiques dans un même
  volet. Chaque ligne correspondante apparaît une fois. Cliquez dessus ou utilisez ↑, ↓ et Retour pour sélectionner sa dernière
  occurrence. Échap ferme le panneau.

  Chaque page affiche jusqu’à 100 lignes. **Rechercher plus loin** remplace la page actuelle par les résultats plus anciens.
  Cliquez sur **Rechercher** pour recommencer. Les volets en attente de démarrage sont ignorés. Un volet sur l’écran alternatif
  reste en attente et **Rechercher plus loin** le réessaie au retour du shell. Les lignes trop longues ignorées sont également
  signalées. Si le texte d’origine a changé ou expiré, relancez la recherche. Aucun historique de recherche n’est enregistré.

  **Toutes les fenêtres** inclut les autres fenêtres. Les volets privés restent exclus. Plusieurs mots peuvent filtrer hôte, dossier et programme au premier plan. **Commandes en échec** et **Dernière commande** exigent les marques d’invite, de début de sortie et de fin. Sans limites de sortie, utilisez **Toutes les sorties**. Le bouton de copie d’un résultat copie toute la sortie associée uniquement sur ce Mac.

- **Échecs récents.** Choisissez **Fenêtre ▸ Échecs récents…** ou recherchez l’action dans la palette de commandes. Chaque ligne
  indique l’espace de travail (le cas échéant), l’onglet, le volet, le code de sortie signalé et l’heure. Si deux onglets portent
  le même titre dans une fenêtre, leur numéro les distingue. Cliquez sur une ligne ou utilisez ↑, ↓ et Retour pour afficher la
  commande dans son onglet actuel. La commande reste dans le tampon et Corta n’envoie ni texte ni Retour au shell. Appuyez sur
  ⌘R pour actualiser ou Échap pour fermer la liste.

  Cette vue examine les 512 derniers enregistrements conservés par volet actif (dans la limite d’historique configurée) et liste
  les 100 échecs les plus récents. Le code 130 compte comme interrompu et un code absent comme inconnu. Le résumé compte
  séparément les commandes en cours et signale les volets sans historique. Une liste vide peut indiquer que le shell n’a signalé
  aucun code. Les entrées peuvent expirer après un effacement, un redémarrage de session ou leur éviction du tampon. L’écran
  alternatif doit être fermé avant de revenir à une invite située derrière lui. ⌥⌘J mène toujours **Au prochain volet en attente**.

  ![Deux commandes en échec dans des espaces de travail distincts avec des onglets appelés Build](../../brand/recent-failures.png)
- **Historique des commandes.** **Rechercher dans l’historique des commandes…** liste chaque commande avec son heure, son
  statut de sortie et son dossier ; **Remplir** la remet à l’invite et **Exécuter** la relance (`command-history-limit`).
  Une commande que la liste ne peut pas montrer entière — sur plusieurs lignes, coupée au bord de la ligne ou contenant
  une tabulation — ou dont le texte a changé depuis que la liste l’a affichée est remplie plutôt qu’exécutée, pour qu’elle
  soit entièrement à l’invite et ne s’exécute que sur votre Retour.
- **Fenêtres d’historique et À propos.** L’historique des commandes s’ouvre centré sur la fenêtre qui l’appelle, dans la
  zone utilisable de son écran ; **Corta ▸ À propos de Corta** s’ouvre au milieu de cet écran, comme la fenêtre À propos
  des autres apps. Une fenêtre déjà ouverte reste là où vous l’avez
  placée. La taille fixe de l’historique garde visibles la recherche et les filtres dossier / projet / état / hôte ; un
  résultat vide affiche **Aucune commande** et le nombre de résultats.
- **Notifications des tâches longues.** Avec `notify-on-long-task = true`, une commande ayant duré plus de
  `notification-threshold` secondes (30) envoie une notification à la fin **si sa fenêtre n’est pas la fenêtre active**,
  à condition que macOS ait accordé à Corta l’autorisation des notifications. Activez-la dans Réglages ▸ Général et
  vérifiez-y l’état de l’autorisation. Cliquez sur la notification pour aller à la commande.

Sans intégration du shell, ces commandes sont désactivées plutôt que de ne rien faire en silence, et les notifications se
rabattent sur une estimation fondée sur la saisie et la sortie.

<a id="the-working-directory"></a>

## Le répertoire de travail

Corta connaît le dossier où se trouve votre shell quand celui-ci le signale (l’intégration du shell le fait). Depuis la
palette de commandes :

- **Afficher le répertoire de travail dans le Finder** et **Copier le chemin du répertoire de travail**.
- **Passer au répertoire parent** et **Passer à la racine du projet** (le dossier le plus proche contenant `.git`) tapent
  le `cd` pour vous — seulement quand aucune commande ne tourne et que l’invite est vide.
- **Ouvrir le répertoire parent dans un nouveau panneau** et **Ouvrir la racine du projet dans un nouveau panneau**
  divisent le volet avec un shell démarré à cet endroit.

L’icône de dossier dans la barre de titre représente aussi ce dossier : faites-la glisser, ou ⌘-cliquez dessus pour voir
le chemin. Avec `directory-history` activé (par défaut), Corta enregistre les dossiers locaux dans lesquels vos commandes
ont été exécutées. ⇧⌘J retrouve les dossiers récents. **Réglages ▸ Confidentialité et sécurité ▸ Historique** indique
leur nombre et les efface.

<a id="directory-suggestions-zsh"></a>

## Suggestions de dossiers (zsh)

Corta inclut des suggestions de dossiers, activées par défaut dans les sessions zsh locales standard. Tapez `cd ` pour
voir les dossiers du répertoire courant dans un panneau compact à côté de votre saisie. Il apparaît sous la saisie quand il
y a de la place, ou au-dessus près du bas du volet. Une capsule de verre arrondie, avec un fond teinté et une bordure, le
distingue de la sortie précédente ; elle peut en masquer brièvement une petite partie et ne réserve aucune ligne du terminal. Continuez à taper pour filtrer ; un suffixe pâle
apparaît à côté du curseur. Par exemple, `cd De` peut suggérer `Developer/`. Les suggestions sont des aperçus : elles ne
font pas partie de votre commande tant qu’elles ne sont pas acceptées.

![Panneau de dossiers proposés à côté de cd, avec des marques de commandes réussies, échouées et interrompues](../../brand/directory-suggestions.png)

Tant qu’une suggestion est visible :

| Touche | Action |
| --- | --- |
| Gauche / Droite | Choisir le dossier précédent / suivant au lieu de déplacer le curseur de saisie. |
| Tab | Insérer le dossier choisi dans la saisie, sans l’exécuter. Remplace la complétion Tab native tant que les suggestions sont visibles. |
| Échap | Fermer les suggestions pour la saisie en cours. Appuyez sur Échap avant d’utiliser Gauche / Droite pour modifier la commande, ou une seconde fois pour l’action Échap du shell. Avec `bindkey -v`, la même pression passe aussi en mode commande. |
| Haut / Bas | Conserver la navigation normale dans l’historique des commandes du shell. |
| Maj+Tab | Transmettre au raccourci configuré dans le shell. |
| Retour | N’exécuter que la saisie réelle ; ne jamais accepter automatiquement une suggestion pâle. |

Vous pouvez filtrer des chemins relatifs, des sous-dossiers et des chemins `~/`. Une fois qu’une Tab a inséré un dossier se
terminant par `/`, ses sous-dossiers deviennent les candidats suivants ; répétez pour construire un chemin plus profond, puis
appuyez sur Retour quand vous voulez lancer `cd`. Seuls les dossiers sont proposés : un dossier ne contenant que des fichiers
n’a pas d’autres candidats. Les dossiers cachés apparaissent quand
vous tapez un point en préfixe. Les expressions shell complexes gardent la complétion native. Bash et fish conservent leur
propre complétion ; les suggestions n’apparaissent que dans un shell que Corta a démarré avec ses hooks zsh automatiques,
jamais sur des machines distantes ni dans des commandes de shell personnalisées, même avec l’intégration du shell installée.

**Facultatif : les désactiver.** Dans **Réglages ▸ Terminal ▸ Shell**, désactivez **Suggestions de dossiers (zsh)**, ou
mettez ceci dans votre fichier de configuration :

```ini
directory-completion = false
```

Cela désactive immédiatement les suggestions de Corta et l’interception des touches, en laissant disponibles l’édition et
la complétion natives du shell. Rouvrez le shell après les avoir réactivées. Il n’y a aucun bloc de fichier de démarrage
à supprimer pour les hooks locaux automatiques. Si vous avez aussi installé l’intégration du shell manuellement, son
bouton **Supprimer** retire ce bloc distinct ; ce n’est pas nécessaire pour désactiver les suggestions de dossiers.

<a id="history-suggestions-zsh"></a>

## Suggestions de l’historique (zsh)

Dans une session zsh locale standard, taper le début d’une commande précédente affiche la suite en pâle après le curseur.
La commande d’une seule ligne la plus récente qui correspond l’emporte. Par exemple, après `git status`, taper `git st`
suggère `atus`. L’indication n’est qu’un aperçu tant que vous ne l’acceptez pas.

![Une suite de l’historique zsh local affichée en pâle après le curseur](../../brand/history-suggestions.png)

| Touche | Action tant que l’indication est visible |
| --- | --- |
| Droite / Fin | Ajouter la suite proposée à la fin de la saisie, sans l’exécuter. |
| Échap | Fermer l’indication jusqu’à ce que la saisie change. Avec `bindkey -v`, la même pression passe aussi en mode commande. |
| Tab / Maj+Tab / Haut / Bas | Conserver la complétion et l’historique normaux du shell. |
| Retour | N’exécuter que la saisie réelle. |

Une saisie vide, un curseur au milieu de la ligne et les entrées d’historique sur plusieurs lignes n’affichent aucune
indication. `cd ` garde les suggestions de dossiers tant qu’elles sont activées, et reçoit les indications d’historique quand
elles ne le sont pas. La composition par méthode de saisie masque les indications et laisse disponibles les candidats de la
méthode. Si zsh-autosuggestions est chargé, Corta lui laisse les suggestions de l’historique. Bash, fish, les shells
distants et les commandes de démarrage personnalisées gardent leur propre édition.

Activées par défaut. Désactivez **Réglages ▸ Terminal ▸ Shell ▸ Suggestions de l’historique (zsh)** ou réglez
`history-suggestions = false` pour masquer les indications et retrouver tout de suite les touches natives. Rouvrez le shell
après les avoir réactivées. Les suggestions de dossiers ont leur propre interrupteur. Les deux utilisent des enveloppes de
démarrage temporaires et laissent vos fichiers de démarrage intacts. Corta utilise l’historique en mémoire de zsh, ne lit
jamais `HISTFILE` et ne journalise ni n’enregistre jamais le texte suggéré. Les suites de plus de 128 caractères Unicode
sont omises.

<a id="remote-work-ssh-and-sftp"></a>

## Travail à distance : SSH et SFTP

Corta utilise l’OpenSSH du système — votre `~/.ssh/config`, vos clés, votre agent et `ProxyJump` s’appliquent tous — et
n’a pas sa propre implémentation de SSH.

<a id="preview-or-share-an-sftp-file"></a>

### Prévisualiser ou partager un fichier SFTP

Sélectionnez un seul fichier ordinaire et appuyez sur Espace pour l’ouvrir dans **Coup d’œil**.
Pour le partager, choisissez **Partager…** dans le menu contextuel. Dans les deux cas, une copie temporaire
est téléchargée via la file de transferts. Vérifiez d’abord la taille du fichier et le destinataire.
Vous pouvez annuler le téléchargement dans la liste des transferts.

Fermer Coup d’œil libère la copie utilisée pour l’aperçu. Annuler le choix du service libère uniquement
la copie destinée à ce partage. Le service choisi peut continuer à lire le fichier après la fermeture du
navigateur SFTP. S’il ne signale pas le résultat du partage, la copie temporaire peut subsister plus longtemps.
Corta ne peut pas supprimer les copies déjà conservées par le destinataire.

<a id="mark-a-production-or-staging-server"></a>

### Identifier les serveurs de production et de préproduction

Dans **Shell ▸ Terminal et connexion ▸ Environnements serveur…**, saisissez `production:api, staging:preview` ou utilisez `server-environments` (par défaut `none`). Indiquez une règle par hôte ou alias SSH exact. La casse, le nom d’utilisateur et le port sont ignorés. Corta peut marquer les connexions qu’il ouvre en rouge pour la production et en orange pour la préproduction.

Confirmez chaque collage en production, même si les avertissements ordinaires sont désactivés. Une règle de production impose aussi la confirmation pour les destinations distantes non vérifiées, y compris certaines connexions SSH manuelles. Un changement de cible protégée ou de groupe de processus au premier plan annule le collage. L’éditeur distant géré avertit avant un envoi en production et propose l’annulation par défaut. La saisie directe et les scripts échappent à ces contrôles.

L’exécution depuis l’historique et le remplacement ou la suppression dans le navigateur SFTP ne déclenchent aucune alerte supplémentaire liée à la production. Vérifiez la destination.

<a id="link-a-remote-project"></a>

### Lier un projet distant

1. Choisissez **Fenêtre ▸ Projets distants…** ou le menu à côté d’un espace de travail enregistré. Vérifiez le nom. **Dossiers de départ sur ce Mac** affiche les chemins locaux de la disposition enregistrée.
2. Saisissez un hôte ou choisissez un alias SSH. Un nom saisi encore présent dans la configuration SSH est traité comme cet alias. Laissez l’utilisateur et le port vides pour suivre votre configuration SSH. Saisissez un **dossier distant** absolu, par exemple `/srv/My Project`. **Enregistrer le lien** conserve ces informations sur ce Mac. Rouvrir l’espace de travail laisse la connexion manuelle.
3. Choisissez **Ouvrir SFTP…** ou **Ouvrir SSH…**, puis vérifiez la destination. Annuler permet de modifier les champs ou de choisir un autre hôte. Vous pouvez essayer une destination avant de l’enregistrer. Si un alias a été renommé, rechargez la liste et choisissez son remplaçant.
4. SFTP ouvre le dossier demandé et peut réutiliser une connexion existante. Vérifiez le chemin affiché si un dossier a été déplacé ou si l’accès est refusé. Choisissez **Modifier la destination…** sur l’écran d’échec pour corriger le dossier. SSH ouvre un terminal séparé. Connectez-vous et changez de dossier vous-même.

![Un espace de travail local lié à un dossier de projet distant](../../brand/remote-projects.png)

**Vérifier les copies** compare les fichiers locaux à leurs dernières versions distantes connues. La vérification fonctionne hors ligne et ne détecte pas une modification plus récente sur le serveur. Une copie dont l’envoi a été ignoré peut encore contenir des modifications locales. Un fichier en cours d’utilisation peut déjà correspondre au dernier téléchargement. La liste distingue les copies non vérifiées, les conflits et les transferts. Utilisez les invites habituelles de l’édition distante pour décider quoi envoyer. Revérifiez après des modifications.
Chaque vérification peut lire 256 MiB au total pour le projet. Une copie qui dépasse le quota restant peut apparaître comme non vérifiée.

**Supprimer le lien…** oublie uniquement cette association. Les liens sont indépendants des dispositions enregistrées, vous pouvez donc encore en supprimer un après avoir effacé l’espace de travail. Ils sont aussi accessibles depuis **Réglages ▸ Espaces de travail ▸ Projets distants…**.

- **Le badge d’hôte.** Un volet connecté à une autre machine affiche *Distant :* au début du titre de la fenêtre. Il nomme
  l’hôte et le dossier quand le shell distant les signale (intégration du shell installée là-bas), et la destination que
  vous avez saisie quand la connexion vient de la feuille de connexion ; sinon, il indique que le volet est distant sans
  savoir quel hôte.
- **Reconnexion.** Quand une session `ssh` ou `mosh` se termine, **Se reconnecter à l’hôte** relance la même commande, comme
  une nouvelle connexion.
- **Connexion.** Le bouton globe de la barre d’outils ouvre **Se connecter à un hôte**, une feuille avec un sélecteur
  **Terminal / Fichiers (SFTP)** : un terminal par SSH, ou le navigateur de fichiers. Tapez l’hôte — un nom, une adresse,
  `user@host` ou un alias SSH. Le champ d’hôte, le sélecteur de mode, les suggestions et les boutons utilisent des
  surfaces de verre arrondies. Seule la liste des hôtes défile. Dans une petite fenêtre, elle se raccourcit quand vous
  développez **Options avancées** pour saisir un utilisateur, un port ou une clé privée. Laissés vides, ce
  sont votre `~/.ssh/config` et les valeurs par défaut d’OpenSSH qui décident. Une clé choisie est proposée en premier, et
  les autres clés de `ssh-agent` ne sont pas essayées. La feuille liste les connexions récentes et les noms `Host` de votre
  `~/.ssh/config`. Chaque connexion récente montre la destination, y compris l’utilisateur et le port saisis, ainsi que le
  nom de la clé et la dernière utilisation lorsqu’ils existent. Survolez une ligne pour voir les valeurs par défaut. Les hôtes qui n’acceptent que git
  (`github.com`, ou un `Host` avec `User git`) n’y figurent pas, et la liste dit lesquels. Tapez pour filtrer la liste,
  cliquez sur une entrée (ou utilisez ↑ et ↓ depuis le champ hôte) pour remplir les champs, double-cliquez ou appuyez sur
  Retour pour vous connecter. Une connexion de terminal rejoint la liste récente une fois établie — un hôte qui vous refuse
  ou n’a pas de shell, non. Survolez un hôte récent et cliquez sur ✕, ou faites un clic droit dessus, pour l’oublier ;
  Réglages ▸ Confidentialité et sécurité ▸ Hôtes récents les efface tous.
- **Les fichiers de ce volet.** Ouverte depuis un volet connecté à une autre machine, la feuille propose d’abord les
  fichiers de cet hôte ; appuyez sur Retour ou sur **Parcourir les fichiers** pour les ouvrir.
- **Parcourir les fichiers distants…** ouvre un navigateur SFTP pour l’hôte du volet : lister, envoyer, télécharger,
  renommer et supprimer. La première connexion à un hôte vous demande de confirmer son nom. Vous pouvez reprendre un transfert
  interrompu. Corta demande confirmation avant d’écraser un fichier. Un téléchargement de dossier s’arrête si un nom
  entre en conflit avec un fichier intermédiaire `.corta-part`, en préservant le fichier existant. Choisissez une autre
  destination ou réglez ce fichier individuellement ; un écrasement de tout le dossier ne peut pas absorber un fichier partiel.
- **Dans le navigateur**, comme dans le Finder : ⌘[ et ⌘] reculent et avancent, ⌘↑ remonte au dossier parent, ⌘R
  actualise, ⇧⌘G (ou un clic sur le chemin) permet de taper un chemin, ⇧⌘N crée un dossier et ⇧⌘. affiche les fichiers
  masqués. Cliquez sur un titre de colonne pour trier. Faites un clic droit sur une ligne pour ses actions ;
  double-cliquez sur un dossier pour l’ouvrir. Déposez des fichiers du Finder sur la liste — ou sur une ligne de dossier — pour les envoyer ; pendant le glissement, la liste (ou la ligne) est encadrée et indique la destination. Faites glisser un fichier vers le Finder pour le télécharger. Les transferts sont sous le bouton
  flèches de la barre d’outils, avec la vitesse, le temps restant et Afficher dans le Finder.
  ⌘F filtre les noms dans tout le dossier SFTP chargé. Après le transfert, consultez les fichiers ignorés.
  Échap dans le champ de filtre rétablit la page précédente sans interroger le serveur. Tout sélectionner se limite à la page courante. Pour un dossier, le bilan distingue les fichiers transférés, déjà présents et ignorés et donne des exemples de motifs.
- **Modifier un fichier distant.** **Modifier** dans le navigateur — ou un ⌘-clic sur un `path:line` dans un volet
  distant — télécharge une copie et l’ouvre dans votre éditeur. Réglez d’abord
  **Réglages ▸ Terminal ▸ Ouvrir le fichier avec**, avec le chemin absolu d’un exécutable d’éditeur et les marqueurs
  `{file}`, `{line}`, `{column}` ([exemples](../../CONFIGURATION.md#following-a-file-reference)). Envoyer vos modifications est
  une étape séparée et explicite, et Corta vérifie d’abord si le fichier distant a changé entre-temps. Les fichiers de plus
  de 64 Mio ne sont pas copiés de cette façon ; téléchargez-les depuis le navigateur, qui affiche la progression et peut
  annuler. Une copie que personne n’a ouverte ni modifiée depuis 30 jours est supprimée lors de l’utilisation suivante de
  l’édition à distance ; une copie contenant des modifications ni envoyées ni abandonnées est conservée.
- **Noms.** Un nom distant contenant des caractères de contrôle, de droite à gauche ou de largeur nulle les affiche en `�`,
  et un téléchargement les enregistre en `_`, pour qu’un nom ne puisse pas se faire passer pour un autre.

Quand le serveur demande un mot de passe, une phrase secrète de clé ou un code à usage unique, ou quand un hôte est nouveau
et que sa clé requiert votre décision, le navigateur le demande dans une boîte de dialogue sur sa fenêtre et transmet
votre réponse à OpenSSH ; rien n’est enregistré, donc une reconnexion redemande. Dans la boîte de dialogue du mot de passe,
**Annuler la connexion** met fin uniquement à la tentative en cours dans cette fenêtre et vous ramène au champ de l’hôte.
Les autres fenêtres conservent leur propre demande d’authentification, même si elles se connectent au même hôte.
**Annuler** sur la phrase secrète d’une clé ne fait que sauter cette clé, et ssh passe au moyen de connexion suivant.
La boîte de dialogue de clé d’hôte affiche l’empreinte et a Annuler pour bouton par défaut. Une clé détenue par
`ssh-agent` ou le trousseau, ou une connexion `ControlMaster` existante depuis votre terminal, se connecte sans rien
demander.

Une connexion qui échoue dit pourquoi en une phrase — mot de passe ou clé refusé, hôte qui ne répond pas, clé d’hôte
inconnue ou modifiée, serveur sans SFTP — avec les mots de ssh sous **Détails**, et propose **Réessayer** ou
**Modifier la connexion**.

Les envois d’édition à distance comparent le contenu distant en plus de la taille et de la date de modification, et
envoient l’instantané privé que vous avez approuvé. Si vous enregistrez une autre modification locale après la demande
d’approbation, Corta demande une nouvelle décision ; les enregistrements pendant un envoi restent en attente. Après un
échec de connexion, la modification ou l’envoi suivant se reconnecte, et un envoi échoué garde sa décision en attente.
Une fois connecté, une opération qui n’est pas terminée après 120 secondes est arrêtée et l’envoi est proposé à
nouveau : une connexion bloquée ne retient pas une modification indéfiniment.
Préservez les modifications locales non décidées avant de supprimer les données de l’app. Voir la
[politique des données au repos](../../SECURITY.md#5-data-at-rest) (en anglais).

**Connexion bloquée.** Après une coupure réseau, `ssh` peut rester actif et la reconnexion ordinaire est indisponible. **Forcer l’arrêt et se reconnecter à l’hôte…**, dans le menu et la palette de commandes, demande confirmation, termine la connexion et relance la même commande. Les tâches distantes peuvent s’arrêter et la sortie du volet est effacée.

Avec `ProxyJump` ou `ProxyCommand`, la question peut venir d’un hôte intermédiaire. Le titre du dialogue le précise et le conseil sur la clé indique que l’empreinte n’est pas celle de la destination. Vérifiez qui pose la question avant de saisir le mot de passe de la destination. Chaque étape de connexion dispose de 30 secondes, sans compter le temps passé dans un dialogue d’authentification. Vous pouvez ensuite réessayer.

Vous pouvez annuler un transfert même pendant la vérification de la destination. Si vous annulez un transfert
que vous aviez repris, le fichier partiel (`.corta-part`) est conservé. Lorsque vous cliquez sur **Réessayer**
sur la ligne du transfert, Corta compare les octets déjà enregistrés aux premiers octets du fichier source avant d’ajouter des données.
La comparaison peut prendre du temps pour un gros fichier. Pour reprendre un envoi, Corta peut avoir besoin de
relire le fichier partiel sur le serveur. Si les contenus diffèrent, le fichier partiel reste intact.
Relancez le transfert et choisissez **Conserver les deux** pour enregistrer le fichier sous un autre nom,
ou **Remplacer** pour écraser le fichier partiel et repartir de zéro.

Si le remplacement du fichier sur le serveur puis la restauration de l’ancien fichier échouent, vérifiez
les chemins de l’ancien fichier (`.corta-old-…`) et du nouveau (`.corta-part`) indiqués dans le message d’erreur.
Sauvegardez les deux fichiers séparément avant de réessayer, sans en supprimer ni en écraser aucun.

Si le disque local ne répond pas sous cinq secondes, la ligne échoue et propose de réessayer ; la fenêtre reste utilisable. Un nouveau téléchargement qui échoue affiche une erreur et propose à nouveau le choix de conflit, en conservant la copie locale. Une modification enregistrée pendant le téléchargement est conservée et fait l’objet d’une nouvelle demande d’approbation.

<a id="images-in-the-terminal"></a>

## Images dans le terminal

Les programmes qui parlent le **protocole graphique de kitty** peuvent afficher des images dans le texte :

```sh
kitten icat --transfer-mode=stream picture.png
```

Les images défilent avec le texte, restent dans l’historique et sont supprimées par Effacer l’écran ou Effacer
l’historique avec le texte qui les entoure. Dans la région de défilement d’un programme — le volet d’un programme plein
écran, par exemple —, une image se déplace avec le texte de la région et est rognée là où elle dépasse son bord. Une image
peut mesurer jusqu’à 8192 pixels de côté et 16 millions de pixels au total. D’autres outils qui prennent en charge le
protocole, comme `timg` ou `chafa`, peuvent aussi l’utiliser, tant qu’ils envoient l’image elle-même : Corta refuse par
principe de lire un chemin de fichier désigné par un programme, et l’animation n’est pas prise en charge. Une image plus
grande que le volet est réduite pour y tenir.

<a id="simulators"></a>

<a id="simulateurs"></a>

## Créer un appareil et rechercher des apps

**Vérifiez la cible.** Chaque fenêtre a sa propre sélection. Changer d’appareil n’interrompt pas le démarrage en cours. Déposez une `.app` pour simulateur ou un `.apk` Android sur l’aperçu correspondant. Corta installe l’app et tente de la lancer. Avant de la désinstaller, vérifiez le nom, l’identifiant et l’appareil. Ses données seront également supprimées.

Testez l’apparence, la taille du texte ou une position simulée avec l’**Inspecteur**. Attendez la fin de l’opération et vérifiez le résultat sur l’appareil. En cas d’échec, vous pouvez réessayer.

Pour créer un iPad, la version de Xcode sélectionnée doit proposer un environnement d’exécution iOS installé et un modèle d’iPad compatible.

Dans le menu Présentation, choisissez **Afficher ou masquer les simulateurs**. Sélectionnez un appareil ou cliquez sur **Nouveau simulateur**. Pour Android, vérifiez le niveau d’API, l’architecture et la variante de l’image.

Sur un appareil en marche, ouvrez **Apps installées** et saisissez une partie du nom ou de l’identifiant. Le champ reste actif après effacement. Après une installation, choisissez **Actualiser la liste des apps**.

<a id="the-command-palette"></a>

## La palette de commandes

⇧⌘P ouvre la palette de commandes : toutes les commandes de Corta, consultables par leur nom, avec leur raccourci à côté.
Tapez quelques lettres et appuyez sur Retour. Les lettres correspondent dans l’ordre, pas forcément de manière contiguë
(`spr` trouve Split Pane Right) ; le nom d’un groupe (`panes`) ou le nom de configuration d’une commande (`new-tab`) la
trouve aussi. Les commandes récemment exécutées apparaissent en premier. Cliquer sur une autre fenêtre ferme la palette et
laisse cette fenêtre au premier plan. C’est le moyen le plus rapide d’atteindre les commandes sans raccourci par défaut.

Les titres regroupent les résultats. Si une flèche change la sélection, Corta demande à VoiceOver d’annoncer le nouveau résultat et son éventuel raccourci clavier. Le champ de recherche garde le focus.

<a id="macos-integration"></a>

## Intégration à macOS

- **Raccourcis.** Deux actions : **Ouvrir une fenêtre Corta** (éventuellement dans un dossier) et **Mettre une fenêtre Corta au premier plan**.
  Aucune n’exécute de commande dans un shell.
- **Services.** Le texte sélectionné dans le terminal est proposé au menu **Services**.
- **Saisie clavier sécurisée.** **Shell ▸ Saisie clavier sécurisée** empêche les autres applications de lire vos frappes
  tant que Corta est au premier plan — pour taper des mots de passe. Un cadenas dans la barre de titre indique quand elle
  est effectivement active.
- **VoiceOver** lit le texte du terminal et suit le volet actif.
- **Presse-papiers depuis les programmes.** Désactivé par défaut. Avec `allow-clipboard-write = true`, un programme — y
  compris dans `tmux` ou via `ssh` — peut mettre du texte dans votre presse-papiers (OSC 52). Rien ne peut le relire.

<a id="speed-and-battery"></a>

## Vitesse et batterie

Corta fait de lui-même ce qui est rapide ; rien ici ne demande de réglage. Voici ce qu’il fait, pour que vous sachiez à
quoi vous attendre.

- **Pendant la frappe, Corta demande la fréquence maximale de l’écran.** Pendant que vous tapez, collez ou composez avec une méthode de
  saisie, Corta demande la fréquence d’images maximale de l’écran — 120 Hz sur un écran ProMotion — et la laisse
  redescendre une seconde après la dernière touche. Le mode économie d’énergie, une fenêtre inactive et la pression
  thermique abaissent de nouveau le plafond quand vous ne tapez pas ; une pression thermique critique le fait toujours.
- **Le plein écran avec un seul volet peut réduire la latence sous macOS 27 ou ultérieur.** Corta présente alors ses
  images directement à l’écran, en contournant le compositeur du serveur de fenêtres : environ une image de moins de la
  touche à l’écran sur le Mac mesuré. Une division, la barre de recherche ou tout autre élément dessiné par-dessus le
  texte fait revenir le compositeur tant qu’il est affiché. Sous macOS 26, chaque fenêtre utilise le chemin de copie par
  file classique, mesure de compatibilité face à un plantage de WindowServer (#380) ; les chiffres de latence ci-dessus
  n’ont pas été mesurés sur ce système. (`CORTA_DIRECT_FULLSCREEN=0` dans l’environnement de lancement désactive les
  changements liés au plein écran, mais pas le chemin de compatibilité de macOS 26.)
- **Lecture et affichage avancent séparément.** Le lecteur PTY poursuit l’analyse et l’écran présente le dernier état à son rythme. [Performance §5.33](../../PERFORMANCE.md#533-terminal-v2-measurements) distingue les mesures V2 de l’analyse, de l’entrée PTY et du rendu.
- **Le défilement et les programmes plein écran ne redessinent que ce qui a changé.** vim, less, tmux et une ligne d’état
  défilent en décalant ce qui est déjà dessiné.
- **L’historique est compressé en mémoire.** Pour 100 000 lignes passées de 120 à 140 colonnes, l’empreinte physique médiane du processus de test cinq secondes après la recompression est passée de 277,0 à 10,7 Mio. Elle varie selon le texte et la taille de la fenêtre.
- **Au repos, c’est vraiment au repos.** Un curseur clignotant est animé par macOS au lieu d’être redessiné par Corta, un
  shell au repos ne provoque aucun réveil périodique, et une fenêtre couverte ou réduite cesse complètement de dessiner.
- **Les volets masqués cèdent la place.** Deux secondes après qu’un volet est masqué — un autre onglet, une fenêtre
  réduite —, sa sortie est lue en priorité d’arrière-plan, pour ne pas concurrencer ce que vous regardez. Rien n’est
  perdu, et taper ou coller dedans rétablit aussitôt la pleine priorité.

[Performance](../../PERFORMANCE.md) (en anglais) contient les mesures et la façon dont elles ont été faites.

<a id="settings-and-the-config-file"></a>

## Réglages et fichier de configuration

Dans Réglages, recherchez une clé, un raccourci ou un libellé en anglais ou en chinois simplifié. Sélectionnez le résultat pour accéder au réglage. Comme `dangerous`, l’ancien réglage `paste-warning = always` avertit en cas de collage multiligne ou risqué.

Tous les réglages se trouvent dans un seul fichier texte, `~/.config/corta/config`. **Corta ▸ Réglages…** (⌘,) modifie
ce même fichier, et le modifier à la main est tout aussi pris en charge :

Les Réglages se présentent comme une barre latérale de catégories, à la manière de Réglages Système :

- **Général** ([Langue de l’app](#language) · `app-language`) — la taille des nouvelles fenêtres, la restauration des fenêtres, la confirmation de fermeture, les
  notifications des tâches longues et les mises à jour.
- **Apparence** — mode clair ou sombre, police, taille, aperçu en direct, forme et clignotement du curseur, barre d’état inférieure et détails de l’hôte.
- **Thèmes** — thèmes de chaque mode et éditeur graphique.
- **Terminal** — historique de défilement et des commandes, largeur des caractères, bip, recherche, suggestions et repères, ouverture des fichiers et intégration du shell.
- **Clavier et souris** — Utiliser Option comme Meta, la façon d’ouvrir les liens, la touche de modification qui
  sélectionne du texte quand un programme a la souris, la copie à la sélection, et les modes et couleurs de l’indicateur
  de source de saisie.
- **Raccourcis** — la touche de chaque commande ; une flèche de réinitialisation apparaît à côté de celles que vous avez modifiées.
- **Connexions** — Se connecter à un hôte et préréglages enregistrés.
- **Espaces de travail** — dispositions enregistrées et projets distants.
- **Simulateurs** — profil de ressources Android, limites des autorisations CLI et instructions facultatives pour les agents.
- **Confidentialité et sécurité** — l’écriture dans le presse-papiers par les programmes (OSC 52), la Saisie clavier
  sécurisée, l’historique des dossiers et les hôtes récents.

Ces commandes modifient le même fichier de configuration. Les couleurs des thèmes personnalisés peuvent être modifiées
graphiquement ou via le fichier.

Le bouton globe de la barre d’outils de la fenêtre se connecte à un hôte, pour un terminal ou pour ses fichiers : une
feuille sur la fenêtre avec l’hôte — il peut être un alias de configuration — et l’utilisateur, le port et la clé privée
sous **Options avancées** ; elle suggère les hôtes récents et configurés, et un utilisateur, un port ou une clé laissés
vides respectent la configuration d’OpenSSH. Depuis un volet distant, elle propose d’abord les fichiers de cet hôte
([Travail à distance](#remote-work-ssh-and-sftp)).

```ini
theme = corta
appearance = auto
font-size = 14
scrollback-lines = 20000
notify-on-long-task = true
bind.equalize-panes = ctrl+cmd+e
```

La plupart des réglages s’appliquent immédiatement ; quelques-uns (taille de fenêtre, longueur de l’historique)
s’appliquent à la fenêtre ou session suivante. [Configuration](../../CONFIGURATION.md) (en anglais) liste chaque clé, sa valeur
par défaut et le moment où elle prend effet.

<a id="keyboard-shortcuts"></a>

## Raccourcis clavier

Changez n’importe quel raccourci avec `bind.<command>` dans le fichier de configuration ; une valeur vide le supprime, et
la frappe atteint alors le programme dans le terminal :

```ini
bind.equalize-panes = ctrl+cmd+e
bind.close =
```

Avec `sequence.split-right = ctrl+cmd+k > r`, appuyez dans le terminal sur ⌃⌘K puis R en moins de 1,25 seconde. Échap annule. La première combinaison doit être libre et inclure ⌘. ⌘D reste actif. La composition de texte et le mode copie au clavier ont priorité.

**Aide ▸ Raccourcis clavier** affiche ceux qui sont en vigueur en colonnes alignées ; les commandes sans raccourci sont
marquées **Non défini**. Le menu contextuel du terminal affiche les mêmes raccourcis configurés.

Le menu **Shell** garde la division, la réouverture et Effacer l’écran directement accessibles. Les autres outils sont
regroupés sous **Déplacer le focus**, **Commandes et sortie**, **Répertoire de travail**, **Disposition des panneaux** et
**Terminal et connexion**.

Les valeurs par défaut, à cette version — [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (en anglais) est la
liste de référence :

| Commande | Raccourci |
| --- | --- |
| Nouvelle fenêtre / Nouvel onglet | ⌘N / ⌘T |
| Nouvelle fenêtre privée | ⇧⌘N |
| Accès rapide… | ⇧⌘J |
| Aller au prochain volet en attente | ⌥⌘J |
| Fermer | ⌘W |
| Diviser le volet à droite / vers le bas | ⌘D / ⇧⌘D |
| Déplacer le focus | ⌥⌘ + flèche |
| Redimensionner le volet | ⌃⌘ + flèche |
| Agrandir le volet | ⇧⌘↩ |
| Rouvrir le volet fermé | ⇧⌘T |
| Agrandir / Réduire / Taille réelle | ⌘= / ⌘− / ⌘0 |
| Rechercher… / Rechercher le suivant / Rechercher le précédent | ⌘F / ⌘G / ⇧⌘G (Rechercher le suivant et le précédent sont fixes) |
| Copier / Coller / Tout sélectionner | ⌘C / ⌘V / ⌘A |
| Défiler d’une page / jusqu’en haut ou en bas | ⇧PageUp, ⇧PageDown / ⇧Home, ⇧End |
| Commande précédente / suivante | ⌘↑ / ⌘↓ |
| Commande échouée précédente / suivante | ⇧⌘↑ / ⇧⌘↓ |
| Exporter le texte… | ⇧⌘S |
| Effacer l’écran | ⌘K |
| Réglages… | ⌘, |
| Changer d’espace de travail… | ⌥⌘P |
| Revenir à l’espace de travail précédent | ⌥⌘B |
| Palette de commandes… | ⇧⌘P |

Toutes les autres commandes — Égaliser les volets, Effacer l’historique, Réinitialiser le terminal, Parcourir les fichiers
distants…, les commandes de sortie et de répertoire de travail — n’ont pas de touche par défaut et sont à une recherche de
distance dans la palette de commandes. [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (en anglais) donne le
tableau complet avec le nom `bind.` de chaque commande.

<a id="when-something-goes-wrong"></a>

## Quand quelque chose ne va pas

Le [Dépannage](TROUBLESHOOTING.md) décrit ce que vous voyez quand quelque chose échoue et comment y remédier — un
téléchargement que macOS refuse d’ouvrir, une police refusée, un raccourci qui ne fait rien.
[Features and limitations](../../FEATURES.md) (en anglais) liste ce que Corta ne fait pas encore. Signalez tout le reste sur
[GitHub Issues](https://github.com/noah-qin/Corta/issues/new/choose). Pour les questions d’utilisation, allez dans
[Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a), ou demandez dans `#help` sur le
[Discord](https://discord.gg/QNdWfdwr7j).

<a id="coding-agent-state-and-program-notifications"></a>

## État des agents de code et notifications des programmes

Dans le menu Shell, envoyez la sélection ou la dernière sortie de commande au volet de l’agent. « Body only » retire l’en-tête de source ajouté par défaut. Les chemins dans le texte restent visibles. Appuyez sur Retour pour ajouter le texte au brouillon, puis sur ⌘Retour pour le coller dans la saisie de l’agent. Validez ensuite dans l’agent.

Si vous annulez le collage ou si la file le refuse, rouvrez le champ de rédaction dans le même volet. Ajoutez le texte non envoyé à la fin du nouveau brouillon éventuel et vérifiez-le avant de réessayer avec ⌘Retour.

**Claude Code est actuellement le seul outil en ligne de commande doté d’une intégration dédiée de l’état des tâches.** Il a
été développé et validé avec **Claude Code 2.1.310** installé sur macOS arm64 ; ce n’est pas une garantie de compatibilité
pour toutes les versions de Claude. Codex, Gemini CLI, pi, Kimi, Grok Build, Qwen Code, OpenCode et Aider n’ont pas
d’adaptateur dédié dans Corta. Les protocoles génériques de notification et de progression restent ouverts à tout programme ;
la détection de processus n’est pas une intégration complète d’agent. Voir le
[périmètre de compatibilité et les limites de vérification](../../CONFORMANCE.md#cli-signal-compatibility) (anglais).
Nous avons vérifié que Codex 0.166.0 signale son état via l’analyseur générique.

Par défaut, les volets d’agents distinguent sur leur onglet En cours (couleur d’accent), Attend votre intervention
(orange), Terminé (vert), Échec (rouge), Inactif (gris) et État inconnu (un point gris creux). Inactif signifie qu’aucun tour
actif n’est signalé, y compris avant le début ou après l’arrêt du travail ; seul un `done` explicite signifie l’achèvement. Un
anneau de progression suit les rapports OSC 7501 ou OSC 9;4. Le Dock compte les volets en attente et affiche la progression
globale. Ouvrez la palette de commandes ou **Fenêtre → Agents** pour trouver chaque volet d’agent dans toutes les fenêtres ;
choisir une entrée lui donne le focus. Dans la palette, les agents sont listés en premier pendant la navigation et après les
commandes correspondantes pendant une recherche, et Retour exécute toujours la commande en surbrillance : allez sur un agent
avec les flèches pour y sauter. Plusieurs agents dans un volet sont montrés par leur état le plus urgent. L’état et le nom de
l’application sont déclarés par le programme, ce ne sont pas des identités vérifiées. Les métadonnées génériques OSC 21337
peuvent ajouter à l’état actuel une couleur d’indicateur et un libellé quand le titre de la tâche est vide. Sans état de
tâche, le libellé reste État inconnu. `status-color` n’est conservé que comme métadonnée ; le texte des onglets et menus natifs
utilise la couleur du système. Claude Code 2.1.310 n’active pas ce canal de métadonnées.

La sonde d’état OSC 7501 de Claude Code ne demande aucun réglage dans une session interactive ordinaire. Elle exige Claude Code
2.1.295 ou ultérieur ; la référence vérifiée par Corta est 2.1.310, pas toute cette plage de versions. L’état ne traverse pas
tmux en activant `allow-passthrough` : Claude sonde tmux lui-même. Les sessions d’arrière-plan de Claude ne signalent pas
OSC 7501, même attachées ; elles diffèrent d’un volet Corta masqué qui exécute une session interactive. Supprimez
`CLAUDE_CODE_DISABLE_TERMINAL_TITLE` pour autoriser la sonde et les rapports. Voir les
[exigences d’Anthropic pour le terminal](https://code.claude.com/docs/en/terminal-config#see-session-status-in-your-terminal).
Quand un volet Corta masqué demande une autorisation, pose une question ou a besoin d’une connexion, Corta publie un message
fixe. Pour le texte propre de Claude Code, réglez son `preferredNotifChannel` sur `ghostty` (OSC 777), `iterm2` (OSC 9) ou
`kitty` (OSC 99) dans le `settings.json` de Claude ou dans `/config` → Local notifications. `auto` ne choisit pas de canal de
message pour Corta. `terminal_bell` envoie BEL, `iterm2_with_bell` ajoute BEL à OSC 9, et `notifications_disabled` désactive
le canal de notification de Claude sans désactiver les avis 7501 de Corta. Corta s’identifie toujours comme Corta. Ces détails
propres à Claude reposent sur la version de référence vérifiée ; leur disponibilité dépend de la version installée. Les avis
d’autorisation explicites de Claude attendent en général environ six secondes sans frappe ; les rappels d’achèvement attendent
en général environ 60 secondes et exigent qu’aucun agent d’arrière-plan ne tourne. Ils sont distincts des rapports d’état
immédiats. Voir le [calendrier des notifications](https://code.claude.com/docs/en/hooks#notification). Comprendre OSC 9;4
ne signifie pas que Claude envoie de la progression dans Corta : le canal de progression de 2.1.310 exige
`terminalProgressBarEnabled` et un terminal qu’il reconnaît comme compatible ; l’identité normale de Corta n’est pas retenue.

Les programmes sans prise en charge de l’état sont détectés par le nom du processus au premier plan (claude, claude-code,
codex, gemini, aider, opencode) ; ajoutez des noms avec `agent-processes = my-agent,another-agent`. Ces volets affichent
État inconnu tant que le processus est actif : la sortie et le réaffichage de l’invite ne prouvent pas qu’une tâche avance. Un
retour au shell ou une sortie propre du processus signifie Inactif, pas Terminé ; une sortie en échec connue signifie Échec.
Les notifications et BEL demandent l’attention sans changer l’état de la tâche. Le silence seul ne signifie pas l’achèvement.
Le réglage existant de BEL (sonore / visuel / muet) ne change pas. Une limite de commande du shell signalée met aussi fin à un
état et une progression périmés quand un outil planté ne peut plus les effacer. Le statut de sortie 130 (ou une session lancée
directement terminée par SIGINT) signifie interrompu / Inactif, pas Terminé ; les autres sorties non nulles connues signifient
Échec. Une nouvelle commande signalée efface l’ancien résumé. Sans limite du shell ni fin de session, Corta ne peut pas
détecter un plantage silencieux à partir de la seule sortie.

`agent-status = false` masque les indicateurs d’état et la liste. `notify-from-programs = false` désactive les avis des
programmes et d’attention des agents. Les messages des programmes sont présentés comme messages du volet sous le nom du volet
dans Corta, limités et nettoyés, et regroupés à au plus une remise toutes les cinq secondes par volet. Tant qu’un volet reste
dans un état bloqué signalé, un avis de programme retardé ne réalerte pas pour une attente déjà annoncée. Un avis arrivé
avant la première remise peut fournir son message à la place. L’autorisation de notifications de macOS est nécessaire ;
activez **Pastilles sur l’icône de l’app** dans les réglages de notifications de l’app pour le compte du Dock. Le centre de
notifications peut conserver le texte et l’afficher sur l’écran verrouillé. Un clic donne le focus au volet ; fermer ou
redémarrer le volet annule les avis de programme en attente. Quitter un épisode bloqué annule son avis d’attention fixe, tandis
que les messages indépendants des programmes gardent leur propre durée de vie. BEL ne peut pas remplacer un texte de programme
en attente ni réalerter pour une attente annoncée. La visibilité est revérifiée avant l’envoi ; la remise après l’envoi relève
de macOS.

<a id="programs-using-osc-extensions"></a>

## Programmes utilisant des extensions OSC

Utilisez `imgcat picture.png` d’iTerm2 (ou un GIF animé) pour afficher une image intégrée ; les GIF montrent leur première
image. Les tailles en cellules, pixels, pourcentage et automatiques sont acceptées, avec le rapport d’aspect conservé par
défaut. Les images défilent avec le texte ; Effacer l’historique supprime celles de l’historique. Les téléchargements de
fichiers sont refusés.

L’intégration du shell de VS Code utilise les mêmes enregistrements d’invite et de commande que les hooks de Corta. Les
rapports d’hôte et de répertoire d’iTerm2 restent informatifs pour les hôtes distants. Les programmes kitty peuvent définir
des couleurs et des formes de pointeur ; le survol d’un lien montre toujours une main. Les écritures dans le presse-papiers
par OSC 52, iTerm2 Copy ou le sous-ensemble texte d’OSC 5522 de kitty exigent toutes `allow-clipboard-write = true` ; les
lectures sont toujours refusées.

`printf '\e]1337;RequestAttention=once\a'` fait rebondir l’icône du Dock quand Corta n’est pas actif. `yes` continue de
demander l’attention jusqu’à l’activation, `no` annule, et `fireworks` se comporte comme `once`. Les programmes ne peuvent pas
mettre la fenêtre au premier plan. Le [tableau des verdicts OSC](../../CONFORMANCE.md#osc-verdict-table) (anglais) recense
chaque famille prise en charge, ignorée ou refusée.
