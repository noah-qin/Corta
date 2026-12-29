<div align="center">

<img src="../../brand/app-icon.png" width="160" alt="Icône de Corta avec deux fenêtres de terminal bleues superposées">

# Corta

**Un terminal rapide et sans distraction. Conçu pour le Mac. Écrit en Swift.**

Rendu Metal 4 · Saisie CJK / IME native · SSH, SFTP et édition à distance

> Pour celles et ceux qui vivent dans le terminal : un texte net, une saisie native, des flux de travail à distance puissants et un cœur de terminal en Swift **sans aucune** dépendance tierce. Assez rapide pour les sorties exigeantes. Assez soigné pour le travail de tous les jours.

[![CI](https://github.com/noah-qin/Corta/actions/workflows/ci.yml/badge.svg)](https://github.com/noah-qin/Corta/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/noah-qin/Corta?style=flat-square)](https://github.com/noah-qin/Corta/releases/latest)
![Platform](https://img.shields.io/badge/macOS_26.0%2B-Apple_silicon-4d4d4d?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-6-f05138?style=flat-square)
[![License](https://img.shields.io/badge/license-Apache--2.0-2f81f7?style=flat-square)](../../../LICENSE)
[![Discord](https://img.shields.io/badge/Discord-join-5865f2?style=flat-square&logo=discord&logoColor=white)](https://discord.gg/QNdWfdwr7j)
[![Sponsor](https://img.shields.io/badge/Sponsor-%E2%9D%A4-db61a2?style=flat-square&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/noah-qin)

**[↓ Télécharger](https://github.com/noah-qin/Corta/releases/latest)** ·
**[Guide d’utilisation](USER-GUIDE.md)** ·
[Documentation (anglais)](../../README.md) ·
[Contribuer](../../../CONTRIBUTING.md) ·
[Discord](https://discord.gg/QNdWfdwr7j) ·
[Signaler un bug](https://github.com/noah-qin/Corta/issues/new?template=bug_report.yml)

🇺🇸 [English](../../../README.md) · 🇨🇳 [简体中文](../zh-CN/README.md) · 🇭🇰 [繁體中文](../zh-Hant/README.md) · 🇯🇵 [日本語](../ja/README.md) · 🇰🇷 [한국어](../ko/README.md) · 🇩🇪 [Deutsch](../de/README.md) · 🇫🇷 [Français](README.md) · 🇪🇸 [Español](../es/README.md) · 🇧🇷 [Português](../pt-BR/README.md)

<a href="https://corta.noahqin.dev/fr/#demo">
  <img src="../../brand/screenshot.png" width="960" alt="Trois volets de Corta affichant l’historique Git, du code Swift dans Vim et une session Python">
</a>

</div>

> Cette traduction se fonde sur le [README.md](../../../README.md) anglais au commit
> [`1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/README.md).
> Les informations sur la V2 suivent la branche de développement. En cas de divergence, la version anglaise fait foi.

## Installation

Nécessite **macOS 26.0 ou ultérieur**, une **puce Apple** (M1 ou ultérieure) et un **GPU compatible Metal 4**.
Les machines virtuelles avec un GPU paravirtualisé ne sont pas prises en charge. Les Mac Intel peuvent utiliser
l’ancienne [version 1.0.1](https://github.com/noah-qin/Corta/releases/tag/v1.0.1).

Téléchargez le `.dmg` et le fichier `.dmg.sha256` correspondant depuis
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest).
Gardez les deux fichiers dans le même dossier et vérifiez la somme de contrôle à cet endroit :

```sh
# Remplacez x.y.z par la version téléchargée.
shasum -a 256 -c Corta-x.y.z.dmg.sha256
```

Ouvrez l’image disque, faites glisser **Corta** dans **Applications**, puis éjectez l’image. Les versions sont
signées avec un Developer ID et notarisées. Pour les mises à jour suivantes, utilisez
**Corta ▸ Rechercher les mises à jour…** ou téléchargez une version plus récente. L’aide à l’installation et les
instructions de désinstallation se trouvent dans [Dépannage](TROUBLESHOOTING.md).

[retrouver la disposition des fenêtres de la v1.9.2](USER-GUIDE.md#restore-a-v192-layout)

## Premiers pas

| Pour… | Utilisez |
| :--- | :--- |
| Diviser à droite / vers le bas | ⌘D / ⇧⌘D |
| Rechercher dans la sortie du terminal | ⌘F |
| Ouvrir la palette de commandes | ⇧⌘P |
| Ouvrir les réglages | ⌘, |

Les sessions zsh locales standard chargent automatiquement les hooks d’intégration du shell fournis, lorsque les
suggestions de dossiers sont activées (par défaut). Pour une installation dans les fichiers de démarrage de zsh, bash ou
fish, utilisez **Réglages ▸ Terminal ▸ Intégration du shell** ; vos fichiers de démarrage ne sont modifiés que lorsque
vous choisissez Installer. Si une intégration installée est obsolète, choisissez Mettre à jour et ouvrez un nouveau shell.
Consultez le [guide de l’intégration du shell](USER-GUIDE.md#shell-integration) pour les détails.

## Pourquoi Corta

Cette section présente la branche de développement. Le lien de téléchargement ci-dessus mène à la dernière version publiée.

| | |
| :--- | :--- |
| **Accès rapide** | **La V2 est en développement.** Avec ⇧⌘J, [retrouvez un volet, un espace de travail ou un arbre de travail Git](USER-GUIDE.md#quick-jump-and-git-worktrees). [Recherchez des sorties dans plusieurs fenêtres en filtrant par hôte, dossier ou programme.](USER-GUIDE.md#search-output-across-windows) |
| **Espaces de travail** | Enregistrez les onglets, les divisions et les dossiers de départ d’un projet. ⌥⌘P permet de [changer d’espace de travail](USER-GUIDE.md#workspaces). Rouvrir une disposition fermée lance de nouveaux shells. |
| **Simulateurs** | [Testez sur un iPhone, un iPad ou un appareil Android virtuel](USER-GUIDE.md#mobile-simulators) à côté du terminal. Retrouvez les apps par nom ou identifiant et capturez des images PNG ou des vidéos MP4. |
| **Saisie native sur Mac** | AppKit prend en charge la composition CJK, les polices de secours Core Text, VoiceOver et la saisie clavier sécurisée. Réglez chaque touche Option séparément, définissez des raccourcis en deux temps ou rappelez une fenêtre standard avec un raccourci global. |
| **Rapide, preuves à l’appui** | Lors du redimensionnement, Corta réutilise les lignes inchangées de l’historique et compresse par lots les lignes redistribuées. Les séquences de touches courtes peuvent aller directement à un PTY libre. |
| **Travail à distance intégré** | Utilisez la configuration OpenSSH de votre Mac, filtrez les fichiers SFTP avec ⌘F et modifiez-les en local. Corta vérifie les conflits avant l’envoi et demande confirmation avant de coller sur les serveurs marqués comme étant en production. [Appuyez sur Espace pour afficher un aperçu ou partagez une copie téléchargée.](USER-GUIDE.md#preview-or-share-an-sftp-file) |
| **Retrouver un réglage** | Recherchez une clé de configuration ou un raccourci. Prévisualisez les réglages compatibles d’iTerm2 ou de Ghostty et choisissez ceux à importer. [Choisissez la langue de l’app](USER-GUIDE.md#language) indépendamment du shell. |
| **Brouillons pour les agents** | Examinez une commande en échec ou ajoutez un argument récent à un brouillon. Avant de partager une sortie avec un agent, vérifiez dans l’aperçu qu’aucun secret n’a échappé au masquage. Le brouillon n’est jamais envoyé automatiquement. |
| **Gérer les copies locales** | Copiez une sélection rectangulaire au clavier. Par défaut, les sélections copiées automatiquement restent sur ce Mac. Vérifiez les modifications en attente avant de supprimer les copies locales. |
| **Fenêtres privées** | ⇧⌘N ouvre une [fenêtre privée](USER-GUIDE.md#private-sessions-and-sharing) exclue de la restauration des sessions et des recherches entre fenêtres. Les shells et les services distants peuvent tenir leurs propres journaux. |
| **Petit cœur, garde-fous sérieux** | Un cœur de terminal en Swift sans dépendance tierce, des limites de ressources pour les sorties non fiables et un décodeur d’images en bac à sable ; l’app n’ajoute que [Sparkle](https://sparkle-project.org) pour les mises à jour. La lecture du presse-papiers et les requêtes de titre sont volontairement absentes ([modèle de sécurité](../../SECURITY.md), en anglais). |

Volets partagés, recherche dans l’historique, couleurs vraies, liens OSC 8, protocoles clavier et graphique de Kitty,
intégration du shell et restauration des dispositions sont tous là ; la [référence des fonctionnalités](../../FEATURES.md)
(en anglais) liste tout, avec exigences et limites, et décrit la branche de développement — une version publiée peut ne pas encore tout
contenir. La comparaison de Corta avec iTerm2 et Ghostty, et quand préférer l’un d’eux, se trouve dans
[Features → How Corta compares](../../FEATURES.md#how-corta-compares) (en anglais).
Le suivi des tâches des agents de code a été développé avec **Claude Code**. Les autres outils
ont une prise en charge générique des protocoles et une détection de processus, sans adaptateur d’état dédié
([périmètre et limites](../../CONFORMANCE.md#cli-signal-compatibility), en anglais). Développé et validé avec Claude Code 2.1.310 :
état OSC 7501 en session interactive, avec choix explicite du canal pour le texte des messages de Claude. tmux, les sessions
d’arrière-plan de Claude et la désactivation des rapports de titre du terminal ont leurs propres restrictions ; la couverture de
l’analyseur n’implique pas une validation complète du cycle de vie en conditions réelles.
Nous avons vérifié que Codex 0.166.0 signale son état via l’analyseur générique.

Le périmètre limité à macOS et l’absence de mode de contrôle tmux, d’IA intégrée et de moteur de scripts sont des
[décisions arrêtées](../../DECISIONS.md) (en anglais) ; les sessions tmux ordinaires tournent dans Corta comme des
programmes de terminal.

### [Simulateurs mobiles](USER-GUIDE.md#mobile-simulators)

Testez des apps iOS et Android à côté du terminal et enregistrez des captures PNG et des vidéos MP4.

Pour iPhone, iPad et Duo, installez Xcode et un environnement de simulation compatible. Android nécessite l’émulateur du SDK, les outils de plateforme et une image système. L’automatisation par [`corta sim`](USER-GUIDE.md#simulator-cli-permissions) est désactivée par défaut. La barre latérale fonctionne sans elle.

## À votre façon

Les réglages sont stockés dans `~/.config/corta/config`. La fenêtre Réglages native et le fichier texte modifient la
même configuration.

```ini
theme = midnight
theme.midnight.inherit = solarized
theme.midnight.dark.background = #101018

bind.equalize-panes = ctrl+cmd+e
bind.command-palette = cmd+shift+p
```

**Présentation ▸ Éditeur de thème…** ouvre des sélecteurs de couleurs et des aperçus clair/sombre séparés.
**Réglages ▸ Apparence ▸ Curseur** choisit bloc, barre ou souligné, avec un interrupteur de clignotement indépendant ;
par défaut, un bloc qui ne clignote pas.
La police à chasse fixe du système est sélectionnée par défaut.
Dans **Réglages ▸ Apparence ▸ Police**, choisissez une police à chasse fixe compatible parmi celles installées,
puis réglez sa taille et les polices de secours.
**Réglages ▸ Apparence ▸ Barre d’état inférieure** active des indicateurs locaux au choix (désactivé par défaut) ;
cliquez dessus pour les détails de l’hôte, ou utilisez **Présentation ▸ Détails de l’hôte local…**. Voir le
[tutoriel de personnalisation](USER-GUIDE.md#personalizing-the-terminal) pour les étapes, le choix de
l’interface réseau et les limites de l’état thermique.

La [référence de configuration](../../CONFIGURATION.md) (en anglais) liste chaque clé, sa valeur par défaut et le moment
où une modification prend effet. Le [guide d’utilisation](USER-GUIDE.md) passe en revue chaque fonctionnalité et
indique où la trouver.

## Compiler depuis les sources

```sh
git clone https://github.com/noah-qin/Corta.git && cd Corta
swift test --package-path CortaTerminal                     # le cœur du terminal seul, sans l’app
xcodebuild -project Corta.xcodeproj -scheme 'Corta (Dev)' build  # une app de développement à côté de votre Corta installé
```

Le [guide des contributeurs](../../../CONTRIBUTING.md) (en anglais) donne les prérequis (macOS 26, puce Apple, le Xcode indiqué
dans [`.xcode-version`](../../../.xcode-version)), la signature locale et une carte du dépôt ; le
[guide des tests](../../TESTING.md) (en anglais) indique quelle vérification chaque modification nécessite.

## La qualité, preuves à l’appui

Corta est en développement actif et a des problèmes connus. Ces mesures sont des instantanés, pas des garanties pour
chaque machine ou charge de travail. Chaque ligne indique la version sur laquelle elle a été mesurée.

| Vérification | Résultat enregistré | Mesuré sur | Preuve |
| :--- | :--- | :--- | :--- |
| Processus de test du cœur du terminal, 100 000 lignes d’historique, de 120 à 140 colonnes | Empreinte mémoire physique médiane 5 s après recompression, **277,0 → 10,7 Mio** | `8fd5514e` et V2 en développement, 4 essais par version | [Performance §5.33](../../PERFORMANCE.md#533-terminal-v2-measurements) |
| Débit du cœur (analyseur, grille et historique ; sans PTY ni rendu) | **317,3 Mio/s**, contre 137,2 | 1.2 vs 1.1 | [Performance §5.14](../../PERFORMANCE.md#514-scrolling-without-per-line-screen-allocation-281-283) |
| Débit analyseur + grille | **355,9 Mio/s**, contre 158,0 | 1.2 vs 1.1 | idem |
| Mémoire de l’historique, 100 000 × 120 lignes | **11,4 Mio**, contre 185 | 1.2 vs 1.1 | [Performance §5.6](../../PERFORMANCE.md#56-numbers-by-release) |
| Défilement de région, CPU par image, p50 | **0,026 ms**, contre 0,130 | 1.2 vs 1.1 | [Performance §5.14](../../PERFORMANCE.md#514-scrolling-without-per-line-screen-allocation-281-283) |
| CPU par image, reconstruction complète 120 × 40, Release | **0,37–0,39 ms** | 1.2 | [Performance §5.17](../../PERFORMANCE.md#517-full-screen-without-the-compositor-285-2026-10-13) |
| De la touche à l’écran, plein écran, un volet, 60 Hz, une personne qui tape | p50 **49,1–50,8 ms**, p99 82,9–84,2 ms (p50 auparavant 64–68 ms) | 1.2 | [Performance §5.17](../../PERFORMANCE.md#517-full-screen-without-the-compositor-285-2026-10-13) |
| CPU au repos, Release, 20 secondes | 0,05 % | **1.0.0** (2026-09-18) | [Performance](../../PERFORMANCE.md) |
| esctest2 | 131 réussis, 334 bugs connus, 102 échoués ; 567 au total | **1.1.5** (2026-10-07) | [Résultats bruts](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/esctest/2026-10-07-results.txt) |

**Versions précédentes.** Mesuré sur un MacBook Air Apple M5 (macOS 27.0.1) ; les lignes 1.2 entre le 2026-10-09 et le 2026-10-13, chaque paire
avant/après sur la même machine et la même chaîne d’outils. Les sections datées de [Performance](../../PERFORMANCE.md)
(en anglais) contiennent les conditions, chaque exécution et ce qu’un chiffre n’établit pas. Le chiffre de 82,0 % parfois
cité pour esctest2 compte les réussites **plus les bugs connus** et n’est pas un taux de réussite ; voir
[Conformance](../../CONFORMANCE.md) (en anglais) pour l’interprétation.

Parmi les limites connues : une latence de la touche à l’écran supérieure à l’objectif d’une image en mode fenêtré
(le plein écran avec un seul volet s’en approche le plus), une conformité VT incomplète, une intégration du shell fournie
uniquement pour zsh, bash et fish, et des graphiques Kitty en transmission directe uniquement. La
[référence des limites](../../FEATURES.md#known-limits) (en anglais) donne les détails.

## S’orienter

| Je veux… | Commencer ici |
| :--- | :--- |
| Découvrir chaque fonctionnalité et où elle se trouve | [Guide d’utilisation](USER-GUIDE.md) |
| Configurer Corta | [Configuration](../../CONFIGURATION.md) (en anglais) |
| Comprendre une fonctionnalité ou une limite | [Features](../../FEATURES.md) (en anglais) |
| Diagnostiquer un problème | [Dépannage](TROUBLESHOOTING.md) |
| Migrer depuis iTerm2, Ghostty ou Terminal.app | [Venir d’un autre terminal](USER-GUIDE.md#coming-from-another-terminal) |
| Voir ce qui est prévu ou proposer une idée | [Open issues](https://github.com/noah-qin/Corta/issues) · [Discussions → Ideas](https://github.com/noah-qin/Corta/discussions/categories/ideas) |
| Trouver quelque chose sur quoi travailler | [Good first issues](https://github.com/noah-qin/Corta/labels/good%20first%20issue) · [Help wanted](https://github.com/noah-qin/Corta/labels/help%20wanted) |
| Faire une première contribution | [Contributing](../../../CONTRIBUTING.md) (en anglais) |
| Lancer ou ajouter des tests | [Testing](../../TESTING.md) (en anglais) |
| Comprendre le code | [Architecture](../../DESIGN.md) · [Core API](../../../CortaTerminal/Sources/CortaTerminal/CortaTerminal.docc/CortaTerminal.md) (en anglais) |
| Lire toute la documentation | [Index de la documentation](../../README.md) (en anglais) |

## Contribuer

Les reproductions de bugs, la documentation, les traductions, les tests d’accessibilité et les contributions de code sont
les bienvenus. Commencez par un [good first issue](https://github.com/noah-qin/Corta/labels/good%20first%20issue) ou un
[help wanted](https://github.com/noah-qin/Corta/labels/help%20wanted), et lisez [CONTRIBUTING.md](../../../CONTRIBUTING.md) pour
l’installation et les attentes de relecture. La participation à la communauté suit le
[Code de conduite](../../../CODE_OF_CONDUCT.md).

Vous avez essayé Corta et êtes revenu à votre ancien terminal ? Cela nous intéresse aussi :
le [formulaire Went back](https://github.com/noah-qin/Corta/issues/new?template=went_back.yml)
ne demande aucune reproduction, et « ça ne me convenait pas, tout simplement » est une réponse acceptable.

Signalez les vulnérabilités via le [canal de sécurité privé](../../../SECURITY.md).
Pour discuter avec d’autres utilisateurs et le mainteneur, rejoignez le [Discord](https://discord.gg/QNdWfdwr7j).
Pour les questions d’utilisation dont la réponse doit pouvoir être retrouvée, allez dans [Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a) ;
pour partager un thème ou une configuration, dans [Show and tell](https://github.com/noah-qin/Corta/discussions/categories/show-and-tell).
Pour d’autres problèmes, [ouvrez une issue](https://github.com/noah-qin/Corta/issues/new/choose).

### Parrainer

Corta est conçu et maintenu par une seule personne, en public. S’il fait désormais partie de votre quotidien, un
parrainage le fait avancer — chaque montant compte.

<a href="https://github.com/sponsors/noah-qin"><img src="https://img.shields.io/badge/Sponsor_noah--qin_on_GitHub-%E2%9D%A4-db61a2?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Parrainer noah-qin sur GitHub"></a>

### Contributeurs

Merci à toutes les personnes qui ont contribué à Corta.

<a href="https://github.com/noah-qin"><img src="https://github.com/noah-qin.png?size=96" width="48" height="48" alt="noah-qin" title="noah-qin"></a>
<a href="https://github.com/FrankChen-CLC"><img src="https://github.com/FrankChen-CLC.png?size=96" width="48" height="48" alt="FrankChen-CLC" title="FrankChen-CLC"></a>

## Licence et identité

Le code source est distribué sous licence [Apache 2.0](../../../LICENSE). Les conditions d’utilisation du nom Corta et
des icônes de l’app figurent dans [NOTICE](../../../NOTICE). Les [ressources de marque](../../brand/README.md)
comprennent les deux icônes et l’aperçu pour les réseaux sociaux.
