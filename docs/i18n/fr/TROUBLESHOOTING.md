# Dépannage

[Index de la documentation (anglais)](../../README.md) · [Présentation du projet](README.md)

🇺🇸 [English](../../TROUBLESHOOTING.md) · 🇨🇳 [简体中文](../zh-CN/TROUBLESHOOTING.md) · 🇭🇰 [繁體中文](../zh-Hant/TROUBLESHOOTING.md) · 🇯🇵 [日本語](../ja/TROUBLESHOOTING.md) · 🇰🇷 [한국어](../ko/TROUBLESHOOTING.md) · 🇩🇪 [Deutsch](../de/TROUBLESHOOTING.md) · 🇫🇷 [Français](TROUBLESHOOTING.md) · 🇪🇸 [Español](../es/TROUBLESHOOTING.md) · 🇧🇷 [Português](../pt-BR/TROUBLESHOOTING.md)

> Cette page est une traduction de [TROUBLESHOOTING.md](../../TROUBLESHOOTING.md), dans son état au commit
> [`68169b9`](https://github.com/noah-qin/Corta/blob/68169b98164d5780f2959377a810eaf1be55e524/docs/TROUBLESHOOTING.md).
> Si la version anglaise a changé depuis, ou si les deux diffèrent, la version anglaise fait foi.
> Les messages de macOS sont accompagnés de leur texte anglais d’origine.
> Les modifications concernant le collage, les liens et le travail distant suivent ce commit anglais : [`6e5f7d5`](https://github.com/noah-qin/Corta/blob/6e5f7d5/docs/TROUBLESHOOTING.md).
> Langue de l’app · [English `17080fe7`](https://github.com/noah-qin/Corta/blob/17080fe79d85305012bd485831c950ef475c54a0/docs/TROUBLESHOOTING.md#the-interface-is-in-the-wrong-language)
> V2 · [English `1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/docs/TROUBLESHOOTING.md)

Que faire quand Corta ne s’installe pas, ne démarre pas, ou fait quelque chose que votre terminal précédent ne faisait
pas. Chaque entrée dit ce que vous verrez, pourquoi, et la solution — et la dernière section explique comment revenir
proprement à votre ancien terminal si rien de tout cela n’aide, car un rapport qui dit « je suis revenu en arrière, et
voici pourquoi » est l’une des choses les plus utiles que vous puissiez envoyer.

Si une entrée ici est fausse ou manquante, ouvrez une issue avec le modèle **Installation blocker** ou
**Went back to my old terminal** : <https://github.com/noah-qin/Corta/issues/new/choose>.

---

<a id="installing"></a>

## Installation

### « Impossible d’ouvrir Corta, car Apple ne peut pas vérifier la présence de logiciels malveillants » ("Corta can't be opened because Apple cannot check it for malicious software")

Les versions officielles sont signées avec un Developer ID et notarisées. Une version compilée depuis les sources peut ne
pas l’être. Pour une version téléchargée, vérifiez sa somme de contrôle ainsi que les contrôles de l’image et de l’app
ci-dessous, puis signalez le message exact avec la version.

### « Corta est endommagé et ne peut pas être ouvert » ("Corta is damaged and can't be opened")

L’image disque est peut-être incomplète, modifiée ou rejetée par la validation de signature de macOS. Vérifiez-la d’abord
avec le fichier `.sha256` publié à côté. Gardez les deux fichiers dans le dossier de téléchargement et remplacez `x.y.z`
par la version téléchargée :

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
```

Une non-correspondance signifie qu’il faut télécharger à nouveau. Chaque paquet de version est vérifié avec son fichier
compagnon avant publication (`corta-release-check`), donc une non-correspondance est une raison de s’arrêter et de
retélécharger. Si la somme de contrôle correspond, vérifiez l’image et l’app copiée. Remplacez `x.y.z` par la version
téléchargée dans toutes les commandes, et lancez-les depuis le dossier de téléchargement :

```sh
spctl -a -t open --context context:primary-signature -v Corta-x.y.z.dmg
xcrun stapler validate Corta-x.y.z.dmg
spctl --assess --type exec /Applications/Corta.app
xcrun stapler validate /Applications/Corta.app
```

Joignez à votre rapport la version, l’erreur de macOS et ces résultats. Ne contournez pas Gatekeeper pour tester une
version. Les versions jusqu’à la 1.1.8 conservent leurs sommes de contrôle ZIP d’origine ; utilisez le nom de fichier de
cette version.

### Corta propose de se déplacer dans /Applications

Corta a été lancé depuis `~/Downloads` ou un autre dossier. Il fonctionne de n’importe où ; `/Applications` est l’endroit
où les mises à jour Sparkle et Spotlight s’attendent à le trouver. Répondez non et il ne demandera plus — ou mettez
`suggest-applications-folder = false` dans `~/.config/corta/config`.

Ouvert directement depuis l’image disque, macOS exécute Corta depuis un emplacement temporaire en lecture seule, donc il
ne peut pas se déplacer lui-même ; il vous demande plutôt de le faire glisser dans Applications. Si un Corta plus récent
s’y trouve déjà, il propose d’ouvrir celui-là plutôt que de le remplacer par la copie plus ancienne.

### Il y a deux icônes Corta dans le Dock

Les deux versions utilisent la même icône bleue par défaut. Le badge **DEV** reste
visible en bas à droite de l’icône de développement, même avec des icônes transparentes ou teintées.
La version de développement s’appelle **Corta Dev** dans le Finder et
**CortaDev** dans la barre des menus. Son identifiant de bundle est `dev.noahqin.Corta.dev`. Elle enregistre sa
configuration et son état dans `~/Library/Application Support/Corta Dev/`, jamais dans `~/.config/corta/config` ni
`~/Library/Application Support/Corta/`. Elle ne propose pas « Rechercher les mises à jour… ». Quitter ou supprimer une
version n’affecte pas l’autre.
Seules les personnes qui compilent Corta depuis les sources en ont une (`CONTRIBUTING.md`,
« Developing Corta in Corta »).

### « Cette version de Corta nécessite macOS 26.0 ou ultérieur » ("This version of Corta requires macOS 26.0 or later")

La cible de déploiement de Corta est macOS 26.0, et il utilise des API Metal 4 et Core Text de cette version. Il n’existe
pas de version pour les systèmes antérieurs, et le projet n’en prévoit pas (`DESIGN.md` §6).

### « Vous ne pouvez pas ouvrir l’application “Corta” car elle n’est pas prise en charge sur ce type de Mac » ("You can't open the application "Corta" because it is not supported on this type of Mac")

Depuis la 1.1.0, Corta est compilé uniquement pour les puces Apple — un Mac doté d’une puce M1 ou ultérieure
(`DECISIONS.md` D21). Un Mac Intel ne peut pas l’exécuter. La **1.0.1** est la dernière version pour les Mac Intel, et elle
reste disponible sur la [page de la version 1.0.1](https://github.com/noah-qin/Corta/releases/tag/v1.0.1) : téléchargez
`Corta-1.0.1.zip`, vérifiez-le et remplacez la copie dans `/Applications`. Un Mac Intel qui exécute déjà une 1.0.x ne se
voit pas proposer la 1.1.0 par **Rechercher les mises à jour…**, il continue donc de fonctionner tel quel ; ce message
n’apparaît que si une archive plus récente a été téléchargée et ouverte à la main.

Pour savoir quelle puce équipe un Mac, choisissez menu Pomme ▸ À propos de ce Mac : la ligne *Puce* nomme une puce Apple
(M1, M2, …) sur les Mac à puce Apple, et une ligne *Processeur* nomme un processeur Intel.

---

<a id="simulators"></a>

## Simulateurs

### Impossible de créer un appareil ou de trouver une app

Vérifiez que Xcode dispose d’un environnement d’exécution iOS compatible ou que le SDK Android contient l’image système adaptée. Effacez la recherche, affichez les apps système si nécessaire et choisissez **Actualiser la liste des apps**. La commande **Actualiser les appareils** recharge la liste des appareils.

<a id="starting"></a>

## Démarrage

### La fenêtre s’ouvre vide, ou s’ouvre puis se ferme

Lancez depuis Terminal.app pour voir pourquoi :

```sh
/Applications/Corta.app/Contents/MacOS/Corta
```

Un volet qui ne peut pas lancer son shell affiche une vue d’échec avec un bouton **Réessayer** plutôt qu’une zone vide ;
si vous voyez une zone vide sans vue d’échec, c’est un bug de rendu qui mérite un rapport avec la sortie de la console.

### Le shell n’est pas celui que j’attendais, ou n’a pas de PATH

Corta lance `$SHELL` depuis l’environnement avec lequel il a été lancé (sinon `/bin/zsh`) en tant que shell de connexion
(`-l`), donc `~/.zprofile` et `~/.zshrc` s’exécutent tous les deux. Un `$SHELL` qui n’existe plus se rabat sur
`/bin/zsh`, puis sur `/bin/sh`, avec un avis dans le volet indiquant quel échelon a été utilisé. Si des commandes qui
fonctionnent dans Terminal.app sont « introuvables » dans Corta, vérifiez la valeur de `SHELL` dans l’environnement avec
lequel les *applications graphiques* sont lancées (`launchctl getenv SHELL`) : une valeur définie là s’applique à toutes
les apps et survit à la session qui l’a définie. Lancez `launchctl unsetenv SHELL` puis relancez.

Un **préréglage** (Shell ▸ Nouveau volet avec préréglage) ou `preset.<name>.shell` dans le fichier de configuration
remplace ce choix pour un volet.

### Corta a restauré les fenêtres d’hier et je n’en voulais pas

`restore-windows = false` dans `~/.config/corta/config`, ou décochez-le dans Réglages ▸ Général. Une restauration qui a
fait planter l’app n’est pas retentée : la disposition enregistrée est abandonnée et une seule nouvelle fenêtre s’ouvre.

### Les Réglages indiquent qu’ils ne peuvent pas lire le fichier de configuration

`~/.config/corta/config` existe mais n’est pas du texte UTF-8 — généralement un octet enregistré par un éditeur dans un
autre encodage — ou vous ne pouvez pas le lire. Corta conserve les réglages qu’il a et refuse d’écrire le fichier, car
l’écrire en remplacerait tout le contenu. Réenregistrez le fichier en UTF-8 (ou supprimez la ligne fautive) ; Corta le
prend en compte dès qu’il le relit. L’intégration du shell fait de même pour un fichier rc qu’elle ne peut pas lire : elle
le signale et n’y touche pas.

<a id="settings-says-the-configuration-file-did-not-answer-in-time"></a>

### Le fichier de configuration ne répond pas à temps

Le fichier ou le dossier vers lequel il pointe se trouve sur un disque qui ne répond plus, souvent un volume réseau. Corta attend au plus une seconde, conserve les réglages et refuse d’enregistrer plutôt que d’écraser un fichier illisible. Il réessaie toutes les quelques secondes et signale les modifications de menu non enregistrées. Le retour du disque résout le problème automatiquement.

---

<a id="file-drops"></a>

## Déposer des fichiers

### Un chemin déposé plus tôt n'existe plus

Les fichiers que seule une autre app peut fournir, comme une photo ou une pièce jointe de Mail, arrivent sous forme de copies temporaires. Une copie disparaît à la fermeture de son panneau, y compris avec son onglet ou sa fenêtre, ou quand Corta quitte, et le premier lancement après une mise à jour supprime les copies des anciennes versions. Le chemin ne vaut alors plus nulle part : ni dans un programme en cours, ni là où vous l'avez copié, ni dans l'historique de défilement ou du shell. ⇧⌘T rouvre un panneau sans ses copies. Pour conserver un tel fichier, enregistrez-le d'abord ailleurs. Un fichier déposé depuis le Finder est utilisé là où il se trouve et n'est jamais supprimé.

### Les copies de fichiers déposés occupent de l'espace

**Réglages ▸ Confidentialité et sécurité ▸ Données locales** indique l'espace et propose **Nettoyer maintenant…**, qui ne garde que ce qui est en cours de réception ou d'envoi. Si un autre programme garde un fichier ouvert ou qu'un instantané système existe, l'espace peut ne pas revenir tout de suite.

Si Corta a planté ou a été désinstallé et ne sera plus ouvert, plus rien ne nettoie. Après avoir quitté Corta, vous pouvez supprimer ces dossiers à la main : `~/Library/Application Support/Corta/DroppedFiles/` et `~/Library/Application Support/Corta/SFTPDragStaging/`. Les versions de développement utilisent `~/Library/Application Support/Corta Dev/ApplicationSupport/` à la place du dossier `Corta`.

Pendant l'utilisation, les copies libérées expirent aussi automatiquement après 24 heures (au lancement, toutes les heures en arrière-plan et à chaque nouveau dépôt), et les dossiers vides sont supprimés automatiquement.

### Une copie de fichier distant reste après le nettoyage

Dans Confidentialité et sécurité, actualisez les données locales avec ⌘R. Dépliez les modifications en attente pour vérifier les hôtes et les chemins. L’aperçu indique les copies inutilisées identiques au dernier transfert. La suppression laisse les fichiers du serveur intacts.

<a id="typing-and-rendering"></a>

## Saisie et rendu

### Effacer l’écran ne laisse qu’un curseur, sans invite

Mettez Corta à jour si ⌘K efface une invite en attente. Avec l’intégration du shell et un marqueur de fin d’invite prête,
Effacer l’écran conserve désormais l’invite affichée et la saisie non envoyée, y compris son curseur d’édition. Il n’envoie
ni Retour, ni Contrôle-L, ni aucune autre saisie. Activez l’intégration du shell pour un shell sans marqueurs d’invite ; les
sessions zsh locales standard la chargent automatiquement avec les suggestions fournies. Le réaffichage par Contrôle-L du
shell reste une alternative quand ce shell le configure. Un programme sur l’écran alternatif, ou un éditeur multiligne
dont l’invite est déjà dans l’historique, est volontairement laissé intact.

### Les suggestions de dossiers s’arrêtent après un dossier se terminant par `/`

Seuls les sous-dossiers sont des candidats ; un dossier ne contenant que des fichiers n’a pas de suggestion suivante. Tapez
une partie du nom d’un sous-dossier ou appuyez de nouveau sur Tab quand des candidats sont visibles. Tab insère le chemin sans
l’exécuter ; Retour lance `cd`. Les dossiers cachés demandent un point au début. S’il manque un sous-dossier connu, vérifiez
l’accès à ce dossier et comparez avec la complétion native du shell après avoir désactivé `directory-completion`. Si la
différence persiste, signalez la forme exacte du chemin et le shell.

### L’historique des commandes s’ouvre loin du terminal

Fermez-le puis rouvrez-le dans la version actuelle de Corta. Il s’ouvre centré sur la fenêtre qui l’appelle, dans la
zone utilisable de cet écran ; il n’est pas placé au centre de l’écran entier. À propos de Corta est l’exception voulue :
il s’ouvre au milieu de l’écran, comme la fenêtre À propos des autres apps. Une fenêtre déjà ouverte garde la position
que vous avez choisie.

### Tab ne fait rien dans le menu des commandes slash de Claude Code

Corrigé dans la 1.0.0 (B02) ; la v0.1.1 a le bug. S’il réapparaît sur une version plus récente, signalez-le avec la
version de Claude Code : la correction tient à la façon dont `insertTab(_:)` issu d’une fenêtre de candidats atteint le
programme enfant, et une nouvelle interface de candidats pourrait l’acheminer autrement.

### ⌥ tape `é`, `ø`, `–` au lieu d’agir comme Meta

C’est le comportement par défaut de macOS, et Corta le conserve. Mettez `option-as-meta = true` pour que ⌥ envoie `ESC` +
touche, comme la touche Alt d’un clavier de PC. Les touches spéciales (flèches, touches de fonction) transmettent ⌥ comme
modificateur xterm dans tous les cas.

Avec `left-option = meta` et `right-option = text`, la touche ⌥ droite reste disponible pour les accents. Si la
valeur est `inherit` ou que le côté est inconnu, `option-as-meta` s’applique.

### Un raccourci ne répond pas

Le raccourci global est désactivé par défaut. Ouvrez une fenêtre ordinaire, fermez ses boîtes de dialogue et essayez
un raccourci libre comme `recall-hotkey = alt+space`. Pour une séquence, activez le terminal, terminez la saisie en
cours et tapez la seconde combinaison en moins de 1,25 seconde. Vérifiez les conflits pour les deux combinaisons.

### Des réglages manquent après l’import depuis iTerm2 ou Ghostty

Avec ⇧⌘P, choisissez **Importer les réglages du terminal…** et ouvrez un fichier ordinaire de 1 Mio maximum.
L’aperçu indique les conflits et les éléments ignorés. Corta ignore les commandes shell et les directives
d’inclusion. **Annuler l’importation des réglages du terminal** reste disponible pour le dernier import jusqu’à la
fermeture de Corta ou la modification du fichier. En cas de caractères manquants, lancez **Diagnostic des polices…**
dans le volet concerné.

### Les couleurs ou `TERM` semblent incorrects via ssh

Corta annonce volontairement `TERM=xterm-256color` (`docs/DECISIONS.md` D08). Partager cette valeur de TERM n’implique pas
une compatibilité xterm complète. Vérifiez l’environnement distant avec `printf '%s\n' "$TERM"` et comparez un cas
minimal de reproduction ; [Conformance](../../CONFORMANCE.md#42-external-suites) (en anglais) recense les séquences prises en
charge et les échecs restants.

### Un glyphe est dessiné plus petit que ses voisins

Un caractère absent de la police choisie vient de PingFang SC ou d’Apple Color Emoji. Un glyphe de secours peut être mis à
l’échelle pour rester dans ses cellules de terminal, si bien que sa taille visible peut différer de celle des glyphes
voisins. Ajustez la taille de police dans **Réglages ▸ Apparence** et comparez l’aperçu. Si un glyphe est rogné ou mal
aligné, signalez son texte, la police, la taille de police, l’échelle d’affichage et une capture d’écran.

### La police que j’ai choisie n’est pas celle qui est dessinée

`font-family` désigne une famille, pas un style (`JetBrains Mono`, pas `JetBrainsMono-Regular`). Corta ne l’utilise que si
elle est installée et que ses styles normal, gras et italique avancent de la même largeur sur tout l’ASCII imprimable ;
sinon, il dessine la police système à largeur fixe et **Réglages ▸ Apparence** affiche une ligne État de la police
indiquant quelle vérification a échoué. Une police installée pendant que Corta tourne apparaît aussitôt dans la liste ;
Réessayer revérifie celle qui est configurée.

Du chinois, du japonais ou du coréen dessiné dans une autre police que celle choisie sous **Police CJK**
(`font-family-cjk`) signifie que cette famille n’est pas installée ou n’a pas de caractères CJK ; la ligne sous le menu le
dit, et c’est la police de la langue du système qui dessine à la place. Un caractère absent de la police choisie vient
aussi de la police de la langue du système. La police CJK n’est pas utilisée tant que
**Utiliser d’autres polices pour les caractères manquants** est désactivé.

### Les images de `kitten icat` ne s’affichent pas, ou s’affichent au mauvais endroit

Corta implémente la transmission directe (dans le flux) du protocole graphique de Kitty en RGB, RGBA et PNG. La
transmission par fichier (`t=f`, `t=t`, `t=s`), les images d’animation et le placement par caractères de substitution
Unicode ne sont pas implémentés, et la transmission par fichier ne le sera pas : un flux distant désignant un fichier
local à lire est exactement ce que rejette le modèle de menaces (`SECURITY.md` §1). Essayez
`kitten icat --transfer-mode=stream picture.png` pour demander explicitement la transmission directe. Une image doit
respecter les limites de 8192 pixels par côté et de 16 millions de pixels ; les images invalides ou trop grandes sont refusées.

### Un Retour vide dessine une marque de commande verte ou rouge

Un Retour vide n’est pas une commande, et les hooks d’intégration actuels n’en enregistrent aucune. Un bloc de fichier de
démarrage installé par un Corta plus ancien peut encore en signaler une : ouvrez
**Réglages ▸ Terminal ▸ Intégration du shell**, choisissez **Mettre à jour**, puis ouvrez un nouveau shell. Les shells
existants gardent les anciennes fonctions jusqu’à leur redémarrage, et les marques déjà dessinées restent. Seul le bloc
Corta balisé du fichier de démarrage est mis à jour. Les sessions zsh locales standard utilisant les hooks automatiques
reçoivent la version fournie au démarrage d’un nouveau shell.

---

<a id="behaviour-that-differs-from-other-terminals"></a>

## Comportements différents des autres terminaux

### Une fenêtre privée n’a pas été restaurée

Les fenêtres privées ouvertes avec ⇧⌘N sont exclues de la restauration, de la recherche entre volets et des envois
aux agents. L’édition distante gérée est désactivée car elle nécessite une copie locale persistante. Les
téléchargements explicites, l’historique du shell géré par d’autres outils et les journaux du serveur peuvent
subsister.

### Il manque un arbre de travail ou une sortie de commande

Dans un volet ordinaire, accédez au répertoire de travail local. Attendez que le shell signale ce répertoire avant
de rouvrir ⇧⌘J. Pour un arbre de travail lié, les références Git doivent concorder dans les deux sens. Dans
**Rechercher dans l’espace de travail…**, choisissez **Toutes les fenêtres** et effacez les filtres.

Si ⌘I dans **Échecs récents…** ou les touches `[`, `]` et `o` en mode copie au clavier ne trouvent aucune sortie,
vérifiez l’intégration du shell. Les marqueurs OSC 133 d’invite, de début de sortie et de fin de commande doivent
encore être présents. Échap quitte ce mode sans copier.

### L’ajout au brouillon n’a rien envoyé

Choisissez un agent local dans la même fenêtre. **Corps uniquement** retire uniquement l’en-tête de provenance.
Activez et désactivez le masquage pour comparer avec l’original, masquez un autre chemin si nécessaire et cherchez
les données sensibles oubliées. **Réutiliser un argument récent…** ignore les lignes portant des indices courants
d’identifiants et ajoute un argument entre guillemets au brouillon du volet courant. Relisez le brouillon puis
collez-le avec ⌘Retour.

### Le collage demande toujours confirmation

Vérifiez **Shell ▸ Terminal et connexion ▸ Environnements serveur…**. Dès qu’une règle de production existe, les hôtes de production
correspondants et les destinations distantes non vérifiées exigent une confirmation même avec `paste-warning = off`.
Si la cible ou la tâche au premier plan change, vérifiez la destination avant de réessayer. L’éditeur géré avertit
aussi avant un envoi en production.

### Le téléchargement SFTP d’un dossier s’arrête sur un conflit `.corta-part`

Recherchez un téléchargement partiel local ou deux noms distants tels que `app` et `app.corta-part`. Écraser le
dossier ne résout pas ce conflit. Conservez le fichier partiel et téléchargez séparément le fichier concerné dans un
nouvel emplacement.

### `corta sim list` fonctionne mais la capture échoue

Après avoir activé `simulator-cli`, ouvrez un nouveau shell ordinaire. Dans son volet, utilisez
**Shell ▸ Terminal et connexion ▸ Autorisations du simulateur…** pour accorder ou révoquer l’accès. Les réglages limitent les choix.
L’installation exige aussi le contrôle. Les processus utilisant le même jeton du volet partagent l’autorisation de
15 minutes. Redémarrer le shell y met fin.
Pour une capture, cochez **Inspecter et capturer l’écran**.

### La copie se fait dès que je termine ma sélection

`copy-on-select` et `copy-on-select-local-only` valent `true` par défaut. Réglez le premier sur `false` pour copier
manuellement ou le second sur `false` pour autoriser le presse-papiers universel pour les copies automatiques. Dans
les fenêtres ordinaires, ⌘C utilise le presse-papiers habituel. Les fenêtres privées désactivent la copie
automatique et gardent les copies manuelles sur ce Mac. Les apps locales peuvent toujours les lire.

### Un programme a dit avoir copié dans mon presse-papiers, et rien n’a été copié

Toute sortie du terminal pourrait remplacer le contenu du presse-papiers. L’écriture OSC 52 est donc désactivée par
défaut. Réservez `allow-clipboard-write = true` aux sources fiables. Les fenêtres privées refusent toujours ces
écritures. La lecture OSC 52 est toujours désactivée.

### Fermer une fenêtre me demande si je suis sûr

Quelque chose dans cette fenêtre a encore une tâche au premier plan. `confirm-close = false` désactive la question partout.

### Le badge d’un volet distant indique « Distant : hôte inconnu », ou un `tmux` local « Distant ? »

Le badge tire le nom de l’hôte du rapport `OSC 7` du shell distant lui-même, ou — pour une connexion ouverte depuis la
feuille de connexion — de la destination que vous y avez saisie. Il ne le lit jamais dans une ligne de commande `ssh` tapée
à l’invite (alias, noms de `~/.ssh/config` et chaînes de rebond seraient tous mal lus) ni dans le texte de l’invite. Sans
l’un ou l’autre, un volet `ssh` indique *hôte inconnu*, ce qui est la vérité. Pour obtenir l’hôte, placez aussi le bloc
d’intégration du shell de Réglages ▸ Terminal dans le `~/.zshrc` de la machine distante ; il émet l’`OSC 7` que lit le
badge. Un `tmux` ou un `screen` au premier plan affiche *Distant ?* parce que la session à laquelle il est attaché peut
elle-même se trouver sur une autre machine, et rien ici ne permet de le savoir — c’est une incertitude, pas une accusation.

### Parcourir les fichiers distants… indique un échec d’authentification, mais `ssh` fonctionne dans le volet

La connexion SFTP demande un mot de passe ou une phrase secrète de clé dans une boîte de dialogue sur sa fenêtre ; une
boîte refusée ou annulée aboutit à cette erreur. Vérifiez l’utilisateur et le port dans le formulaire — les `User` et
`Port` propres à un alias ne s’appliquent que si ces champs sont vides — et la clé, si vous en avez choisi une : une clé
choisie est la seule proposée. Si aucune boîte de dialogue n’est apparue, le serveur a refusé toutes les méthodes que ssh
pouvait essayer ; `ssh -v` avec le même utilisateur, le même port et la même clé dans un terminal montre lesquelles.

### Parcourir les fichiers distants… indique qu’une clé d’hôte n’a pas pu être vérifiée

Un hôte vu pour la première fois vous demande de faire confiance à sa clé, dans une boîte de dialogue qui affiche
l’empreinte. Cette erreur signifie que la clé a *changé* depuis que vous lui avez fait confiance — un serveur réinstallé,
ou quelqu’un au milieu. ssh refuse tant que l’ancienne ligne n’est pas retirée de `~/.ssh/known_hosts`
(`ssh-keygen -R <host>`) ; demandez d’abord à l’administrateur du serveur.

### L’historique des commandes affiche « (texte de la commande plus dans l’historique) »

Le texte d’une commande est récupéré dans la grille, pas stocké : une fois sa ligne d’invite sortie au-delà de
`scrollback-lines`, l’entrée garde son heure, son statut et son dossier, mais le texte a disparu, et Remplir et Exécuter
ne sont pas proposés pour elle. Augmentez `scrollback-lines` si cela arrive souvent.

### Je ne peux pas remonter jusqu’au début d’une longue exécution

`scrollback-lines` (10 000 par défaut) est un plafond par session, et il compte les lignes *physiques* — une ligne de
200 colonnes repliée à 100 colonnes en compte deux. La sortie plus ancienne que le plafond est supprimée à mesure qu’elle
arrive ; la pastille en haut indique jusqu’où remonte la vue. Augmentez le plafond (jusqu’à 100 000 ; la mémoire
occupée par l’historique ancien compressé dépend du texte et de la charge). Une cellule stockée fait 16 octets avant
compression, ce qui n’est pas une estimation de la mémoire résidente. Une charge mesurée de 100 000 lignes de 120 colonnes
a ajouté environ 11 Mio de mémoire résidente ; voir
[Performance](../../PERFORMANCE.md#56-numbers-by-release) (en anglais). Exportez la sortie que vous devez conserver au-delà du
plafond configuré.

### La Saisie clavier sécurisée est activée mais mon outil de macros fonctionne encore

Le cadenas dans la barre de titre indique quand elle est *engagée*, ce qui n’est le cas que tant qu’une fenêtre de
terminal Corta est la fenêtre active et que Corta est l’application active. Dans toute autre application, et tant que les
Réglages sont la fenêtre active, les frappes sont transmises normalement — c’est le principe, et c’est pourquoi
l’indicateur suit l’état engagé plutôt que le réglage.

### Une icône de proxy de dossier manque sur un montage réseau

Corta vérifie en arrière-plan le dossier local signalé. Si le montage est lent ou si deux vérifications sont déjà en
attente, il laisse l’icône de proxy absente pour que la sortie et l’interaction au clavier puissent continuer. Vérifiez le
montage séparément ; changer de dossier après son rétablissement déclenche une nouvelle vérification.

### Un volet s’ouvre dans le dossier personnel au lieu d’un dossier réseau

Un nouveau volet, ou une fenêtre restaurée au lancement, ne démarre dans le dossier demandé que si celui-ci répond dans un
court délai. Un volume réseau qui ne répond plus est considéré comme absent, si bien que le volet s’ouvre dans le dossier
personnel plutôt que de figer Corta. Le même délai s’applique au ⌘-clic ou au survol d’une référence `path:line` à cet
endroit : elle n’est pas proposée comme lien. Reconnectez le volume, puis faites `cd` vers lui ou ouvrez-y un nouveau volet.

### L’édition à distance redemande après une demande d’envoi

Le fichier local a changé après la version montrée par la demande initiale. Approuvez explicitement la nouvelle
modification. Une ancienne entrée gérée sans empreinte du contenu distant demande aussi une décision de conflit une fois.
Une comparaison de contenu peut repérer des changements distants même quand la taille et l’horodatage sont inchangés.

### Un envoi d’édition à distance redemande après une longue attente

La connexion s’est bloquée. Une fois connecté, chaque opération d’édition à distance dispose de 120 secondes ; ensuite
Corta ferme la connexion et propose à nouveau l’envoi. Approuvez-le pour réessayer sur une nouvelle connexion. Un très gros
fichier sur un lien lent peut aussi atteindre la limite : copiez-le plutôt avec le navigateur SFTP.

<a id="clicking-a-link-did-nothing"></a>
<a id="a-paste-says-not-pasted--thats-more-than-64-mib"></a>

### Un lien ne s’ouvre pas ou le collage est trop volumineux

Si la sortie a changé la cible de l’infobulle, le clic ne fait que l’actualiser. Vérifiez puis cliquez de nouveau. Un message indiquant plus de 4 MiB signifie que rien n’a été envoyé. Collez par morceaux ou enregistrez le texte dans un fichier que le programme pourra lire. Cette limite est fixe.

<a id="an-ssh-pane-stopped-responding-and-reconnect-is-greyed-out"></a>
<a id="browse-remote-files-stays-on-connecting-then-says-it-could-not-reach-the-host"></a>
<a id="a-transfer-failed-saying-the-disk-did-not-answer"></a>

### Une connexion distante bloque ou le disque du transfert ne répond pas

Tant que `ssh` tourne, la reconnexion ordinaire est désactivée. S’il lit encore les touches, `~.` peut le terminer. Sinon, choisissez **Forcer l’arrêt et se reconnecter à l’hôte…** et confirmez : la connexion est terminée, la même commande relancée et la sortie effacée ; les tâches distantes peuvent s’arrêter. SFTP attend 30 secondes par étape de connexion, hors dialogue d’authentification. Vous pouvez réessayer ensuite ou annuler plus tôt. Vérifiez le réseau ou le VPN et lancez `ssh -v` avec le même utilisateur et le même port. Une vérification de fichier local attend au plus cinq secondes avant le transfert. Rétablissez le disque ou le partage réseau, puis réessayez la ligne.

---

<a id="appearance-and-the-status-bar"></a>

## Apparence et barre d’état

### Le curseur ne clignote pas

Le clignotement est désactivé par défaut : activez **Faire clignoter le curseur** dans Réglages ▸ Apparence ▸ Curseur.
Il s’interrompt quand le volet est inactif, masqué ou remonté dans l’historique. Un programme du terminal peut changer la
forme ou le clignotement pour lui-même avec DECSCUSR ; Réinitialiser le terminal revient au style configuré.

### La barre d’état n’affiche aucun débit réseau, ou le mauvais

Les débits nécessitent deux mesures, laissez donc quelques secondes après avoir activé la barre. `auto` mesure une
interface principale ; quand un VPN ou plusieurs adaptateurs en font la mauvaise, saisissez le nom de l’interface dans
Réglages ▸ Terminal. Une interface explicitement indiquée qui n’existe pas n’affiche aucun débit. La barre rend toujours
compte du Mac local, y compris dans un volet SSH, et les niveaux thermiques sont des classifications de macOS, pas des
températures. Une fenêtre étroite peut tronquer la barre ; cliquez dessus pour voir toutes les valeurs choisies.

### L’éditeur de thème refuse d’enregistrer

Une couleur HEX invalide désactive Enregistrer. Si le thème personnalisé a été modifié dans le fichier de configuration
pendant que l’éditeur était ouvert, fermez et rouvrez l’éditeur avant d’enregistrer, pour ne pas écraser cette modification.

### L’interface est dans la mauvaise langue

Recherchez `app-language` dans Réglages (⌘,). Chaque langue est indiquée dans sa propre langue.
Sélectionnez-la, puis quittez et rouvrez Corta. Si **Suivre le système** est activé, vérifiez Réglages Système ▸
Général ▸ Langue et région ▸ Applications.

---

<a id="mobile-simulators"></a>
## Simulateurs mobiles

**Aperçu vide ou toucher décalé.** Sur Duo, attendez le retour de l’image et vérifiez l’orientation. Si l’iPhone Air reste vide en revenant à **Cadre fin**, essayez **Écran seul**. Sur iPad, vérifiez les coins après rotation. Relevez à nouveau les coordonnées avant de toucher l’écran.

**L’installation est-elle terminée ?** Si vous avez changé d’appareil ou si Android ne reconnaît pas le paquet installé, choisissez **Actualiser la liste des apps** sur l’appareil initial. Une demande déjà transmise peut aboutir. Vérifiez l’identifiant avant de réessayer.

En cas d’échec de l’export depuis la barre latérale, choisissez **Réessayer d’exporter l’enregistrement** sur le même appareil. Pour la CLI, réessayez dans le volet initial. Vérifiez la lecture et la durée, notamment pour le premier enregistrement Android.

Si le Duo est absent, vérifiez les modèles de Xcode avec `xcrun simctl list devicetypes`. La liste contient uniquement les appareils déjà créés. Une fois l’aperçu chargé, cherchez la commande de pliage à côté de la rotation. Si la vue native échoue, choisissez « Écran seul ». Android utilise le cadre intégré si le SDK ne fournit aucun habillage adapté.

Si une commande est introuvable au démarrage, attendez que l’écran se stabilise et vérifiez `source` dans le résultat de `inspect`. La reconnaissance de texte peut mal lire un libellé et ne fournit aucun identifiant. L’enregistrement s’arrête après 170 secondes. Si l’exportation échoue, utilisez `record retry` avec un nouveau nom de fichier dans le même volet.

[Simulateurs mobiles](USER-GUIDE.md#mobile-simulators) · [Configuration et commandes](../../CONFIGURATION.md#simulator-testing)

<a id="updating"></a>

## Mises à jour

Pour [retrouver la disposition des fenêtres de la v1.9.2](USER-GUIDE.md#restore-a-v192-layout), conservez les deux fichiers avant toute désinstallation.

### Rechercher les mises à jour… ne trouve rien

Corta compare des **numéros de build**, pas des chaînes de version, avec `appcast.xml` sur la branche `main`. Une version
étiquetée et en brouillon mais pas encore publiée n’est pas dans le flux ; une fois publiée, la chaîne de publication signe
et vérifie le flux, ouvre une pull request, attend la CI et la fusionne en squash ou active la fusion automatique. Une
vérification du flux en échec ou bloquée peut retarder la livraison, laissez donc un peu de temps après l’apparition de la
version sur GitHub. `update-auto-check = false` ne désactive que la vérification quotidienne en arrière-plan ; l’élément
de menu fonctionne toujours.

---

<a id="going-back-to-your-old-terminal"></a>

## Revenir à votre ancien terminal

[retrouver la disposition des fenêtres de la v1.9.2](USER-GUIDE.md#restore-a-v192-layout)

Quittez Corta avant de supprimer ses fichiers. Examinez les copies gérées de l’édition à distance pour y repérer du travail
non enregistré avant de supprimer les données de l’app :

1. **Intégration du shell**, si vous l’avez installée depuis Réglages ▸ Terminal : supprimez-la là, ou effacez le bloc
   entre `# >>> Corta shell integration >>>` et `# <<< Corta shell integration <<<` dans le fichier de démarrage de votre
   shell — `~/.zshrc` ; pour bash dans `~/.bashrc` et `~/.bash_profile` (ou `~/.bash_login` / `~/.profile`) ; ou
   `~/.config/fish/config.fish`. Rien d’autre dans ce fichier n’appartient à Corta.
2. **La Saisie clavier sécurisée** se libère d’elle-même quand Corta quitte. Si Corta a été forcé à quitter alors qu’une
   fenêtre était active et que la saisie semble bloquée ailleurs, lancez et quittez Corta une fois ; le compteur est
   rééquilibré à la sortie.
3. **Réglages et état** : `~/.config/corta/` (le fichier de configuration) et `~/Library/Application Support/Corta/`
   (disposition des fenêtres, historique des dossiers et copies gérées de l’édition à distance). Ne les supprimez
   qu’après avoir conservé les modifications locales dont vous avez encore besoin. Le moteur de rendu garde aussi des
   fichiers de cache jetables dans `~/Library/Caches/dev.noahqin.Corta/` ; ils peuvent être supprimés.
4. Placez `Corta.app` dans la Corbeille.

Ensuite, si vous le voulez bien, ouvrez une issue avec le formulaire
[**Went back to my old terminal**](https://github.com/noah-qin/Corta/issues/new?template=went_back.yml) et dites ce qui
vous a fait revenir. Aucune reproduction n’est nécessaire. Une fonctionnalité manquante, un bug de rendu et « ça me
semblait simplement plus lent » sont autant de réponses sur lesquelles le projet peut agir.
