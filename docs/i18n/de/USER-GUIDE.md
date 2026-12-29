# Benutzerhandbuch

[Dokumentationsindex (Englisch)](../../README.md) · [Projektübersicht](README.md)

🇺🇸 [English](../../USER-GUIDE.md) · 🇨🇳 [简体中文](../zh-CN/USER-GUIDE.md) · 🇭🇰 [繁體中文](../zh-Hant/USER-GUIDE.md) · 🇯🇵 [日本語](../ja/USER-GUIDE.md) · 🇰🇷 [한국어](../ko/USER-GUIDE.md) · 🇩🇪 [Deutsch](USER-GUIDE.md) · 🇫🇷 [Français](../fr/USER-GUIDE.md) · 🇪🇸 [Español](../es/USER-GUIDE.md) · 🇧🇷 [Português](../pt-BR/USER-GUIDE.md)

> Diese Seite ist eine Übersetzung von [USER-GUIDE.md](../../USER-GUIDE.md) mit dem Stand von Commit
> [`68169b9`](https://github.com/noah-qin/Corta/blob/68169b98164d5780f2959377a810eaf1be55e524/docs/USER-GUIDE.md).
> Wurde die englische Fassung seitdem geändert oder weichen die beiden ab, gilt die englische.
> Namen in der Oberfläche folgen Cortas deutscher Oberfläche; Konfigurationsschlüssel, Befehle und Code bleiben im Original.
> Die Änderungen zu Einfügen, Links und Fernzugriff wurden mit diesem englischen Commit abgeglichen: [`6e5f7d5`](https://github.com/noah-qin/Corta/blob/6e5f7d5/docs/USER-GUIDE.md).
> [Arbeitsbereiche · English](../../USER-GUIDE.md#workspaces)
> Die Hinweise zu SFTP-Verbindungen, Teilen, Fortsetzen und zur Rückkehr zum früheren Fensterlayout folgen der englischen Fassung `1ed577c6`.
> App-Sprache · [English `17080fe7`](https://github.com/noah-qin/Corta/blob/17080fe79d85305012bd485831c950ef475c54a0/docs/USER-GUIDE.md#language)
> V2 · [English `1a04fd08`](https://github.com/noah-qin/Corta/blob/1a04fd08358ca0f4c9b386a30958766b843e99c0/docs/USER-GUIDE.md)

Alles, was Corta kann, und wie du es erreichst. Jeder Abschnitt sagt, wo die Funktion zu finden ist – ein Menü, ein
Kurzbefehl, eine Einstellung – und verweist auf die Referenz mit den Details. Die Kurzbefehle sind die Standardwerte,
und alle außer „Nächsten suchen“ und „Vorherigen suchen“ lassen sich ändern ([Tastaturkurzbefehle](#keyboard-shortcuts)).

- [Installieren und aktualisieren](#install-and-update)
- [Von einem anderen Terminal umsteigen](#coming-from-another-terminal)
- [Fenster, Tabs und Bereiche](#windows-tabs-and-panes)
  - [Schnellsprung und Git-Worktrees](#quick-jump-and-git-worktrees)
- [Arbeitsbereiche](#workspaces)
- [Mobile Simulatoren](#mobile-simulators)
- [Text, Schriften und Themen](#text-fonts-and-themes)
- [Private Sitzungen und Teilen](#private-sessions-and-sharing)
- [Das Terminal personalisieren](#personalizing-the-terminal)
- [Wenn eine Sitzung endet](#when-a-session-ends)
- [Verlauf, Suche und Auswahl](#scrollback-search-and-selection)
  - [Fehlgeschlagene Befehle untersuchen](#inspect-a-failed-command)
  - [Kopieren per Tastatur](#keyboard-copy-mode)
  - [Ein kürzlich verwendetes Argument übernehmen](#reuse-a-recent-argument)
- [Links und Dateiverweise](#links-and-file-references)
- [Shell-Integration](#shell-integration)
- [Das Arbeitsverzeichnis](#the-working-directory)
- [Verzeichnisvorschläge (zsh)](#directory-suggestions-zsh)
- [Verlaufsvorschläge (zsh)](#history-suggestions-zsh)
- [Arbeiten aus der Ferne: SSH und SFTP](#remote-work-ssh-and-sftp)
  - [Produktions- und Staging-Server kennzeichnen](#mark-a-production-or-staging-server)
- [Bilder im Terminal](#images-in-the-terminal)
- [Geräte erstellen und Apps finden](#simulators)
- [Die Befehlspalette](#the-command-palette)
- [macOS-Integration](#macos-integration)
- [Geschwindigkeit und Akku](#speed-and-battery)
- [Einstellungen und die Konfigurationsdatei](#settings-and-the-config-file)
- [Tastaturkurzbefehle](#keyboard-shortcuts)
- [Wenn etwas schiefgeht](#when-something-goes-wrong)
- [Status von Coding-Agenten und Programmbenachrichtigungen](#coding-agent-state-and-program-notifications)
- [Programme mit OSC-Erweiterungen](#programs-using-osc-extensions)

<a id="install-and-update"></a>

## Installieren und aktualisieren

Beende Corta vor dem ersten Start von V2 und sichere `~/.config/corta/config` und `~/Library/Application Support/Corta/` einschließlich noch nicht hochgeladener Änderungen. Eigene Kurzbefehle haben Vorrang vor neuen Vorgaben. Ein gespeichertes `copy-on-select-local-only = false` bleibt erhalten.

Für die [Fensteranordnung aus v1.9.2](#restore-a-v192-layout) brauchst du die Sicherung. Bewahre beide Dateien auf, bevor du Corta deinstallierst.

Corta braucht **macOS 26.0 oder neuer**, **Apple Silicon** und eine **Metal-4-fähige GPU**. Eine virtuelle Maschine mit
paravirtualisierter GPU kann das Terminal nicht darstellen. Lade die `.dmg` und ihre `.sha256`-Datei von
[GitHub Releases](https://github.com/noah-qin/Corta/releases/latest) herunter, lege beide in denselben Ordner und prüfe
dort die Prüfsumme, bevor du das Image öffnest (ersetze `x.y.z` durch die heruntergeladene Version):

```sh
shasum -a 256 -c Corta-x.y.z.dmg.sha256
open Corta-x.y.z.dmg
```

Ziehe Corta in „Programme“ und wirf das Image dann aus. Releases ab 1.1.9 sind Disk-Images; 1.1.8 und älter behalten
ihre ursprünglichen ZIPs.

Offizielle Releases sind mit Developer ID signiert und notarisiert. Lehnt macOS einen Download ab, folge der
[Fehlerbehebung](TROUBLESHOOTING.md#installing). Von einem anderen Ort gestartet, bietet Corta an, sich nach
`/Applications` zu verschieben (`suggest-applications-folder`).

**Updates.** **Corta ▸ Nach Updates suchen…** prüft sofort; eine Hintergrundprüfung läuft einmal am Tag, sofern nicht
`update-auto-check = false` gesetzt ist. Ein Update wird nur installiert, wenn du zustimmst.

<a id="coming-from-another-terminal"></a>

## Von einem anderen Terminal umsteigen

Wähle unter **Einstellungen ▸ Allgemein ▸ Konfigurationsdatei** ein iTerm2-Profil, eine Farbpalette oder
eine Einstellungsdatei von iTerm2 oder eine Ghostty-Konfiguration aus. Die Vorschau zeigt Änderungen, Konflikte
und übersprungene Einträge. Erst nach deiner Bestätigung schreibt Corta die unterstützten Einstellungen in
`~/.config/corta/config`. Befehle aus der Quelldatei werden nicht ausgeführt. Den letzten Import kannst du
in der Befehlspalette (⇧⌘P) rückgängig machen, bis du die Konfiguration änderst oder Corta beendest.

Auch **Corta ▸ Terminaleinstellungen importieren…** öffnet Dateien bis 1 MiB. Wähle bei mehreren iTerm2-Profilen eines aus. Corta überspringt eingebundene Dateien und Umgebungsvariablen. **Corta ▸ Import der Terminaleinstellungen rückgängig machen** stellt die letzte Sicherung aus dem Arbeitsspeicher wieder her.

Du kannst dieselbe Datei auch direkt bearbeiten. Die Tabelle ordnet vertrauten Funktionen die passenden
Corta-Schlüssel zu. [Configuration](../../CONFIGURATION.md) (Englisch) beschreibt die Werte und wann sie gelten.

| Wenn du dich verlassen hast auf … | In Corta |
| :--- | :--- |
| ⌥ als Meta / Alt (iTerm2: *Left Option key: Esc+*, Ghostty: `macos-option-as-alt`) | `option-as-meta = true`. Standardmäßig aus, damit ⌥ wie unter macOS `é`, `ø` und `–` tippt. |
| Kopieren beim Auswählen | `copy-on-select = true` · [`copy-on-select-local-only = true`](#private-sessions-and-sharing) |
| Programme, die über `ssh` oder aus `tmux` in die Zwischenablage kopieren (OSC 52) | `allow-clipboard-write = true`. Standardmäßig aus; Lesen der Zwischenablage ist mit keiner Einstellung möglich. |
| Nachfrage vor dem Schließen eines beschäftigten Fensters | `confirm-close`, standardmäßig an. |
| Fenster, die dort wieder aufgehen, wo du sie verlassen hast | `restore-windows`, standardmäßig an. Layouts, Tabs und Arbeitsverzeichnisse kommen zurück; Prozesse und Terminaltext nicht. |
| Dein eigenes Farbschema | Ein in der Datei definiertes Thema (`theme.<name>.*`) oder **Darstellung ▸ Themeneditor…**. [Themen erstellen und bearbeiten](#creating-and-editing-themes). |
| Deine eigenen Tastenbelegungen | `bind.<command> = <shortcut>`. Die Befehlsnamen stehen unter [Tastaturkurzbefehle](#keyboard-shortcuts). |
| Eine Schrift deiner Wahl | **Einstellungen ▸ Erscheinungsbild ▸ Schrift** oder `font-family`. Angeboten werden nur Festbreitenschriften, die Corta in sein Raster setzen kann. |
| Ligaturen, Transparenz oder profilbezogene Einstellungen | Nicht verfügbar; sie werden [nicht ausgeliefert](../../CONFIGURATION.md#6-what-is-deliberately-not-configurable), und jede braucht zuerst eine Entscheidung. Voreinstellungen decken Shell, Verzeichnis und Umgebung ab ([Presets](../../CONFIGURATION.md#4a-presets)). |
| `tmux -CC`-Steuermodus | Nicht unterstützt (D09). Gewöhnliches `tmux` läuft in Corta wie jedes andere Programm. |

**Shell-Integration.** Standardmäßige lokale zsh-Sitzungen laden Cortas Hooks, ohne deine Startdateien anzufassen.
Wenn deine `~/.zshrc`, `~/.bashrc` oder `config.fish` noch die Integration eines anderen Terminals lädt – die von iTerm2,
WezTerm oder Visual Studio Code –, meldet **Einstellungen ▸ Terminal ▸ Shell-Integration** einen möglichen Konflikt;
beide können Prompt-Markierungen ausgeben. Siehe [Shell-Integration](#shell-integration).

**`TERM`.** Corta meldet sich als `xterm-256color` (D08). Ein entfernter Host, der schon mit iTerm2 oder Terminal.app
funktioniert, braucht nichts Neues; einer, der für `xterm-ghostty` oder `xterm-kitty` eingerichtet ist, bekommt
stattdessen den gängigen Wert.

Kleinere Unterschiede im Verhalten – Kopieren, Schließen, Remote-Kennzeichen – sind unter
[Fehlerbehebung → Verhalten, das sich von anderen Terminals unterscheidet](TROUBLESHOOTING.md#behaviour-that-differs-from-other-terminals)
gesammelt.

<a id="windows-tabs-and-panes"></a>

## Fenster, Tabs und Bereiche

Tabs sitzen in der Titelleistenzeile, neben den Tasten zum Schließen, Minimieren und Zoomen des Fensters. Jeder zeigt das
Programm, das sein fokussierter Bereich ausführt – eine dunkle Prompt-Kachel für eine Shell, sonst die eigenen Farben des
Programms –, dann Namen und Verzeichnis, linksbündig. Sein Symbol bekommt ein Programm erst, wenn es das Terminal
übernimmt – eine REPL, ein Editor, ein Agent, ein verbundenes `ssh`; ein Befehl, der nur läuft und ausgibt, wie
`java -version` oder `git status`, behält die Prompt-Kachel. Ein Tab mit geteilten Bereichen stapelt die Symbole der anderen Bereiche
hinter dem vorderen, leicht weggedreht; ein Klick auf einen Bereich holt dessen Programm nach vorn. Zeig auf einen Tab für
seine Schließtaste, zieh ihn zum Umsortieren, doppelklicke ihn zum Umbenennen und öffne mit Rechtsklick Neuer Tab,
Tab umbenennen…, Tab schließen und Andere Tabs schließen. Passen nicht alle Tabs hinein, scrollt die Zeile seitwärts –
wische darauf oder dreh das Mausrad darüber – und folgt dem Tab, den du auswählst.

![Tabs in der Titelleistenzeile mit ihren Programmsymbolen](../../brand/native-tab-icon.png)

| Um … | Verwende |
| --- | --- |
| Ein Fenster / einen Tab öffnen | ⌘N / ⌘T |
| Neues privates Fenster | ⇧⌘N |
| Schnellwechsel… | ⇧⌘J |
| Vorheriger / nächster Tab | ⇧⌘[ / ⇧⌘] oder ⇧⌃Tab / ⌃Tab |
| Tab 1–8 / letzten Tab zeigen | ⌘1–⌘8 / ⌘9 |
| Den aktuellen Tab umbenennen | Doppelklick auf den Tabtitel oder Rechtsklick ▸ Tab umbenennen… |
| Den Bereich nach rechts / unten teilen | ⌘D / ⇧⌘D |
| Den Fokus zwischen Bereichen bewegen | ⌥⌘ + Pfeiltaste |
| Die Größe des fokussierten Bereichs ändern | ⌃⌘ + Pfeiltaste |
| Das Fenster mit einem Bereich füllen und zurück | ⇧⌘↩ (Bereich vergrößern) |
| Alle Bereiche gleich groß machen | Bereiche gleichmäßig aufteilen (Befehlspalette) |
| Bereich, Tab oder Fenster schließen | ⌘W |
| Den gerade geschlossenen Bereich zurückholen | ⇧⌘T |

- Benenne einen Tab direkt in seinem Titel um: per Doppelklick oder mit „Tab umbenennen…“ aus seinem Kontextmenü.
  Return speichert, Esc bricht ab, und ein leerer Name stellt den automatischen Titel wieder her. Eigene Namen
  überstehen Shell-Ausgaben und das Wiederherstellen von Sitzungen. Die Kontextmenüs von Tab und Terminal bieten auch
  „Neuer Tab“, und die Taste **+** in der Symbolleiste öffnet ebenfalls einen;
  die Tabzeile selbst hat kein eigenes **+**.
- **Tabs zwischen Fenstern.** Zieh einen Tab nach unten aus der Zeile und lass los, und er bekommt ein eigenes Fenster;
  auf die Tabzeile eines anderen Fensters gezogen, wandert er dorthin. Seine Bereiche laufen weiter. **Fenster ▸ Tab in
  neues Fenster bewegen** und das Kontextmenü des Tabs tun das Erste, **Fenster ▸ Alle Fenster zusammenführen** sammelt alle
  Tabs im vordersten Fenster. Ein Tab, der an ein Ende einer scrollenden Zeile gezogen wird, nimmt die Zeile mit.
- **Bereich vergrößern** ist vorübergehend: Nichts wird geschlossen, kein Prozess gestört.
- **Geschlossenen Bereich wieder öffnen** stellt Position, Größe und Arbeitsverzeichnis des Bereichs wieder her – nicht
  das Programm, das darin lief.
- Das Schließen eines Bereichs, in dem noch ein Befehl läuft, fragt zuerst nach (`confirm-close`).
- **Fenster wiederherstellen.** Beende Corta und starte es neu, und jedes Fenster kommt mit seinen Tabs, Teilungen,
  Trennlinienpositionen und dem Arbeitsverzeichnis jedes Bereichs zurück (`restore-windows`, standardmäßig an).
  Jeder Bereich startet einen neuen Prozess; Terminaltext und laufende Jobs werden nicht wiederhergestellt.
- **Voreinstellungen.** Eine Voreinstellung ist eine benannte Kombination aus Shell, Verzeichnis und Umgebung, definiert
  in der Konfigurationsdatei. **Shell ▸ Neuer Bereich mit Voreinstellung** öffnet eine; halte ⌥ gedrückt, um sie in
  einem eigenen Fenster zu öffnen ([Presets](../../CONFIGURATION.md#4a-presets)).
- Neue Fenster öffnen sich mit `columns` × `rows` Zellen (standardmäßig 120 × 30).

Lege unter **Einstellungen  ▸ Tastatur & Maus ▸ Globaler Terminalkurzbefehl** eine Kombination mit ⌘ oder ⌃ fest, alternativ ⌥Leertaste (`recall-hotkey = alt+space`). Die Funktion ist standardmäßig aus. Läuft Corta, holt sie das letzte passende normale Fenster zurück, auch ein minimiertes. Private Fenster und Fenster mit offenem Dialog werden übersprungen. Fehlt ein Ziel, öffnet sich nichts. Drücke im selben Fenster erneut, um zur noch laufenden vorherigen App zurückzukehren.

<a id="quick-jump-and-git-worktrees"></a>

### Schnellsprung und Git-Worktrees

Drücke ⇧⌘J oder wähle **Fenster ▸ Schnellwechsel…**. Gib Projekt, Branch, Programm, Verzeichnis oder SSH-Host ein. Wähle mit ↑↓ und bestätige mit Return die rechts angezeigte Aktion. Du kannst einen Bereich fokussieren, zu einem Fehler springen, einen Arbeitsbereich öffnen oder eine Shell im Ordner starten. Esc schließt die Liste.

**Git-Worktrees** zeigt Checkouts aus bestätigten lokalen Arbeitsverzeichnissen laufender Bereiche. Bei losgelöstem HEAD erscheint die kurze Commit-ID. Corta liest nur Metadaten und führt keine Git-Befehle aus. Zuletzt besuchte Ordner erscheinen nur mit aktiviertem Verzeichnisverlauf.

![Die Git-Worktrees main und fix/login im Schnellsprung](../../brand/quick-jump.png)

<a id="workspaces"></a>

## Arbeitsbereiche

Ordne die Tabs und Bereiche eines Projekts in einem Fenster an. Wähle **Ablage ▸ Aktuelles Fenster als Arbeitsbereich sichern …**.
Der Name muss sichtbare Zeichen enthalten. Groß- und Kleinschreibung spielen bei der
Namensprüfung keine Rolle. Prüfe anhand der Nummern in der Skizze, in welchem Ordner
jeder Bereich startet oder was du dort von Hand öffnen möchtest. Corta merkt sich auch
eigene Tabnamen, die Aufteilung, die Fenstergröße, den ausgewählten Tab und den Bereich,
der in jedem Tab zuerst den Fokus erhält. Normale Fenster kannst du parallel verwenden.

<a id="switch-projects"></a>

### Zwischen Projekten wechseln

Drücke **⌥⌘P** oder wähle **Fenster ▸ Arbeitsbereiche**. Das Menü funktioniert auch, wenn
alle Terminalfenster geschlossen sind. Die Taste für Arbeitsbereiche steht standardmäßig neben
„Verbinden“. In schmalen Fenstern siehst du den vollständigen
Namen, wenn du den Zeiger auf die Taste bewegst.

![Die Liste mit zwei geöffneten und drei geschlossenen Arbeitsbereichen](../../brand/workspace-switcher.png)

- **Geöffnet** zeigt die zuletzt verwendeten Fenster zuerst und das aktuelle zuletzt.
  Beim Wechsel bleiben Prozesse, Tab, Eingabefokus, Entwurf, Auswahl und Scrollposition
  erhalten. **⌥⌘B** bringt dich zum vorigen Arbeitsbereich. Drücke den Kurzbefehl erneut,
  um zwischen zwei Projekten zu wechseln. Aus einem normalen Fenster gelangst du zum
  zuletzt benutzten Arbeitsbereich.
- Unter **Geschlossen** stehen die Layouts nach Namen sortiert. Beim Öffnen starten neue
  lokale Shells. Wartet ein Fenster noch auf die Bestätigung zum Schließen, kommst du
  zu dieser Rückfrage zurück.
- Suche nach dem Namen oder einem Teil des gesicherten Pfads. Bei gleichnamigen Ordnern
  siehst du auch übergeordnete Ordner. `+3` bedeutet drei weitere Startordner. Mit ↑ und ↓
  markierst du einen Eintrag, mit der Eingabetaste öffnest du ihn. Sind alle Arbeitsbereiche
  geschlossen und ist das Suchfeld leer, wähle zuerst ein Layout. Auch die Befehlspalette
  (**⇧⌘P**) findet Arbeitsbereiche.
- Esc bricht zuerst die laufende Texteingabe der Eingabemethode ab, leert dann das Suchfeld
  und schließt schließlich die Liste. Ein Klick außerhalb schließt sie ebenfalls. Dieser Klick
  wird nicht ans Terminal weitergegeben.

In der Befehlspalette siehst du, wo ein Agent läuft, etwa **Dev › Build › Bereich 2**.
Bei normalen Fenstern beginnt die Angabe mit dem Tab. Mit **⌥⌘J** wechselst du in der
Reihenfolge der Anfragen zu den Bereichen, die auf dich warten.

<a id="update-or-reopen-a-layout"></a>

### Live-Speicherung und erneutes Öffnen

Geöffnete Arbeitsbereiche werden während der Arbeit automatisch gespeichert (kurz verzögert sowie sofort beim Schließen des Fensters oder Beenden).
Neue oder geschlossene Tabs, Splits, Trennlinienpositionen, Fenstergröße, eigene Tab-Namen, ausgewählter Tab, fokussierter Bereich und bestätigte lokale Arbeitsverzeichnisse (`cd`) bleiben erhalten — ein manueller Aktualisierungsschritt ist nicht nötig.

Wenn das Speichern beim Beenden fehlschlägt oder zu lange dauert, kannst du den Vorgang abbrechen und es erneut versuchen. Beim Beenden können die letzten Änderungen verloren gehen.

- **⌘W** schließt den aktuellen Bereich oder Tab und entfernt ihn aus dem Arbeitsbereich. Beim letzten Bereich wird das Fenster geschlossen und der Bereich bleibt erhalten.
- **⇧⌘W** oder der Schließen-Button legt den gesamten Arbeitsbereich samt allen offenen Tabs ab, damit du ihn über **⌥⌘P** wieder öffnen kannst.
- Remote-Verbindungen und Voreinstellungen bleiben manuell; fehlende Ordner, Einmal-Overrides („Einmalig Benutzerordner verwenden“) und manuell gestartetes `ssh` lassen den gespeicherten Start unverändert.
- Mit **Ablage ▸ Aktuelles Layout sichern unter…** behältst du das bisherige Layout und ordnest das aktuelle Fenster einem neuen Arbeitsbereich zu.

Vor dem Öffnen prüft Corta, ob alle Tabs auf den Bildschirm passen. Bei Platzmangel siehst du
Nummer, Namen und Mindestgröße der betroffenen Tabs. Verkleinere die Schrift oder wechsle
auf einen größeren Bildschirm und versuche es erneut. Fehlt ein Ordner, kannst du es im
betroffenen Bereich erneut versuchen, einen anderen Ordner wählen oder einmalig den
Benutzerordner verwenden. Verbindungen und Voreinstellungen wählst du selbst. In einem
Ersatzordner startet eine lokale Shell. Auch auf der Karte wählst du mit **Tab** und **⇧Tab**
eine Aktion und bestätigst mit der Eingabetaste. Einmalige Auswahlen lassen den gespeicherten Start
unverändert. Offene Entscheidungen bleiben beim Wiederherstellen des Fensters erhalten.

<a id="reuse-a-layout-in-another-folder"></a>

### Layout in einem anderen Ordner verwenden

Wähle im Menü **…** des Arbeitsbereichs **Layout in anderem Ordner verwenden…**. Gib den bisherigen Ordner und einen
bereits vorhandenen Zielordner an. Mit **Änderungen ansehen** prüfst du, wo die einzelnen
Bereiche starten. Die Vorschau verwendet das zuletzt gespeicherte Layout.

**Vorübergehend öffnen** öffnet ein gewöhnliches Fenster. **Als neuen Arbeitsbereich sichern**
legt eine separate Kopie an. Ist das Projekt umgezogen, wähle **Arbeitsbereichspfade ändern…**
und bestätige die neuen Pfade mit **Startordner aktualisieren**.
Prüfe nach dem Verschieben eines Arbeitsbereichsordners den vorgeschlagenen Pfad vor dem Bestätigen.

Prüfe besonders Verknüpfungen und Pfade außerhalb des Projekts. Fehlt ein Ziel, wähle einen
anderen Ordner oder **Später auswählen**. Ein wartender lokaler Bereich bietet nur die Ordnerwahl,
startet nicht im Benutzerordner und behält das unbestätigte Ziel nicht. Corta verschiebt keine Dateien.

<a id="move-tabs-and-manage-saved-layouts"></a>

### Tabs verschieben und Layouts verwalten

Ziehst du einen von mehreren Tabs heraus, erhält er ein normales Fenster. Ziehst du den einzigen
Tab ins Leere, verschiebst du das ganze Fenster. Beim Wechsel in ein anderes Fenster laufen die
Aufgaben weiter. Beide Arbeitsbereiche speichern ihre Tabs automatisch. Verlässt der letzte Tab
das Fenster, schließt es sich und behält sein zuletzt gesichertes Layout.

**Fenster ▸ Alle Fenster zusammenführen** behält den aktuellen Tab ausgewählt und überspringt Fenster mit
angehängten Dialogen. Sind Arbeitsbereiche beteiligt, prüfe das Zielfenster und die Liste der
Arbeitsbereiche, die geschlossen werden. Sind beide Fensterarten offen, kannst du aus einem
normalen Fenster **Nur normale Fenster zusammenführen** wählen. Der Zielarbeitsbereich speichert die übernommenen Tabs. Geschlossene Arbeitsbereiche behalten ihr Layout.

Über **…** in der Zeile oder **Fenster ▸ Arbeitsbereiche ▸ Arbeitsbereiche verwalten …** kannst du das Layout und die
vollständigen Pfade prüfen (⌘I), den Arbeitsbereich umbenennen (⌘R) oder entfernen (⌘Delete).
Unter **Einstellungen ▸ Datenschutz & Sicherheit ▸ Lokale Daten** kannst du die Anzahl und die Liste prüfen und alle
Arbeitsbereiche löschen. Geöffnete Fenster laufen als normale Fenster weiter. Projektdateien,
Fensterwiederherstellung, Verlauf und lokale Kopien von entfernten Dateien bleiben erhalten.
Namen und bestätigte lokale Pfade stehen im Klartext in `workspaces.json`.

**Fensterlayout vor dem Upgrade.** Bevor V2 eine lesbare `state.json` im alten Format zum ersten Mal ersetzt,
sichert Corta das Layout in `state.pre-v2.json`. Hat eine vorhandene Kopie einen anderen Inhalt,
bleiben beide Dateien unverändert.

Wenn du alle Arbeitsbereiche löschst, entfernst du nur die gespeicherten Layouts und die zugehörigen
Ordnerlesezeichen (`workspace-folders.plist`). Schaltest du `restore-windows` aus, löscht Corta beim nächsten
Speichern des Fensterlayouts oder beim Beenden die aktuelle `state.json` und die Markierungsdatei `restore-in-progress`.
In beiden Fällen bleiben `state.pre-v2.json`, `state.failed-restore.json` und `state.unread.json` erhalten.
Diese Sicherungskopien können vertrauliche Pfade enthalten und haben kein Ablaufdatum.

<a id="restore-a-v192-layout"></a>

**Manuell zu v1.9.2 zurückkehren.** Diese Version überspringt Fenster, die im Format 3 oder 4 gespeichert wurden.
Beende Corta und öffne `~/Library/Application Support/Corta/`. Fahre nur fort, wenn `state.pre-v2.json` vorhanden ist.
Sichere diese Datei und die aktuelle `state.json` getrennt. Verschiebe die aktuelle `state.json` an einen
anderen Ort und kopiere `state.pre-v2.json` unter dem Namen `state.json` in den ursprünglichen Ordner.
Starte v1.9.2 mit aktiviertem `restore-windows`. So kannst du nur das frühere Fensterlayout wiederherstellen.
Arbeitsbereiche aus V2 werden nicht konvertiert und zuvor laufende Prozesse nicht wiederhergestellt.

<a id="mobile-simulators"></a>
## Mobile Simulatoren

[Geräte erstellen und Apps finden](#simulators) · [Simulatorberechtigungen](#simulator-cli-permissions)

Klicke auf das Telefonsymbol und wähle ein Gerät oder „Neuer Simulator“. iOS braucht eine passende Xcode-Laufzeit, Android das SDK, den Emulator und ein Systemabbild. Mit einer kompatiblen Xcode-Version bietet der Geräterahmen des iPhone Duo die Originalsteuerung von Apple zum Drehen, Zuklappen, teilweisen Öffnen und Aufklappen. Ohne Rahmen stehen „Aufklappen“ und „Zuklappen“ zur Verfügung. Beende die Aufnahme vor dem Displaywechsel und starte danach eine neue.

Die vier Duo-Tasten sind gleich breit. Ihre Symbole bleiben aufrecht. Zeige auf den Gerätenamen, um den Status zu sehen. Orange bedeutet, dass das Gerät startet oder das erste Bild aussteht. Bei unterstützten Pixel- oder Launcher3-Startbildschirmen schließt ein kurzer, schneller Wisch nach unten bei 1× die App-Übersicht. Außer im Energiesparmodus nutzt die Vorschau zusätzliche Bildpunkte für kleine Schrift.

Bei kompatiblen Versionen erscheint das zugeklappte Gerät größer. Die Auflösung von Bildschirmfotos bleibt gleich. Unter iOS 27.3 kann der Bildschirm beim Wechsel kurz schwarz werden. Nach dem Zuklappen im Querformat kann der Inhalt zunächst auf dem Kopf stehen. Warte vor dem Tippen oder Aufnehmen, bis der Text lesbar ist. Nach zwei Drehungen kann der Inhalt beim Zuklappen seitlich ausgerichtet bleiben.

Rufen Sie nach dem Drehen oder Falten mit `find` die aktuelle Position des Steuerelements ab. Die CLI verwendet für Tipp- und Wischgesten die linke obere Ecke des sichtbaren Displays als Ursprung.

Wenn du die Seitenleiste ausblendest, läuft das Gerät weiter. **Ausschalten** stoppt es für alle Fenster und Apps. Schließe den Export deiner Aufnahmen ab, bevor du ein Gerät neu startest, löschst oder seine Daten entfernst. Ändert sich die Auswahl vor der Bestätigung, aktualisiere die Liste und prüfe das Ziel erneut. Corta lässt Android-Disk-Images unverändert, wenn sich das Ausschalten oder die Übereinstimmung von Index, Verzeichnis und Geräte-ID nicht bestätigen lässt. Verwalte AVDs mit benutzerdefiniertem Speicherort in Android Studio.

Android fordert standardmäßig 2 GiB Gast-RAM an und behält Auflösung und Bildwiederholrate bei. Für Skripte und KI-Agenten aktiviere das standardmäßig ausgeschaltete `simulator-cli` und öffne einen neuen Bereich.

Wenn `corta sim capabilities` den Eintrag `pinch` enthält, vergrößert `corta sim pinch out` die Ansicht in der iOS-App und `corta sim pinch in` verkleinert sie. Auf dem Trackpad zoomt die Geste die Vorschau.

Bei Android-Geräten mit Scharniersensor lassen sich in den Anzeigeoptionen Faltposition und Winkel wählen. Drehen behält die Rotationssperre bei. Ziehen mit der Wahltaste simuliert zwei Finger.

Zum Vergrößern mit gedrückter Befehlstaste doppelklicken oder zwei Finger auf dem Trackpad auseinanderziehen. Ein Klick auf den Zoomfaktor oben setzt die Ansicht zurück. Die Android-Vorschau lädt bei Bedarf mehr Pixel bis zur Auflösung des aktiven Displays. Screenshots behalten die Geräteauflösung.

Frage im selben Bereich `corta sim status --json` ab. Mit `--expect-udid` + `--selection-epoch` lassen sich Änderungen der Auswahl erkennen. Prüfe bei `DEVICE_CHANGED` das Ziel erneut. Für Zwischenwinkel am Duo mit `corta sim hinge` brauchst du den optionalen [Test-Runner](../../../scripts/simulator-runner/README.md) für iOS 27.3 oder neuer.

[Konfiguration und Befehle](../../CONFIGURATION.md#simulator-testing) · [Messwerte](../../PERFORMANCE.md#android-emulator-measurements)

<a id="text-fonts-and-themes"></a>

## Text, Schriften und Themen

- **Schrift.** Einstellungen ▸ Erscheinungsbild ▸ Schrift listet System (monospaced) (Standard) und jede installierte
  Festbreitenschrift, die Corta in sein Raster setzen kann, in zwei Gruppen: Apple-Schriften (mit macOS ausgeliefert
  oder Apples bei Bedarf geladene Schriften, sobald sie in der Schriftsammlung heruntergeladen sind) und Von dir
  installiert. Die Zeile unter dem Menü sagt, woher die gewählte Schrift stammt und ob sie eigene CJK-Zeichen mitbringt –
  eine solche Schrift zeichnet auch Buchstaben und Symbole in ihrem CJK-Design, etwa eine erhöhte `~`. `font-family` in
  der Konfigurationsdatei ist dieselbe Einstellung. `font-size` ist standardmäßig 13 pt, 10–24 pt in ganzen Punkten.
  Die Seite zeigt eine Vorschau von Schrift, Farben und Cursor.
- **Schriftstärke und Zeilenabstand.** Die Schriftstärke ist Leicht, Normal (Standard) oder Mittel; eine Schrift ohne
  diese Stärke verwendet ihre normale, und fetter Text ist immer der eigene Fettschnitt der Schrift. Der Zeilenabstand
  beträgt das 1,0- bis 1,4-Fache der Schriftgröße, standardmäßig 1,18; eine Schrift, die eine höhere Zeile braucht,
  behält sie, damit nichts abgeschnitten wird. Jedes Zeichen in jeder Sprache teilt eine Zellgröße und eine Grundlinie.
- **Zeichen, die der Schrift fehlen.** Chinesisch, Japanisch und Koreanisch kommen aus macOS’ eigenen Schriften: Han-Zeichen
  je nach Systemsprache aus PingFang SC, PingFang TC, Hiragino Sans oder Apple SD Gothic Neo, Kana aus Hiragino Sans und
  Hangul aus Apple SD Gothic Neo, unabhängig von der Sprache. Um sie in einer eigenen Schrift zu zeichnen – etwa Menlo für
  Buchstaben und Sarasa Gothic oder LXGW WenKai für Chinesisch –, wähle sie unter **CJK-Schrift** (`font-family-cjk`).
  Jede installierte Schrift mit chinesischen, japanischen oder koreanischen Zeichen wird aufgeführt, ob festbreit oder
  nicht: Sie zeichnet nur diese Zeichen, zentriert in ihren zwei Zellen, und die Hauptschrift behält die Zellgröße.
  Emoji kommen aus Apple Color Emoji – oder, wenn Emoji auf „Wenn möglich einfarbig“ steht, als Textglyphe, sofern
  Apple Symbols oder Menlo eine hat. Ein breites Zeichen wird in seinen zwei Zellen zentriert. Schalte
  **Fehlende Zeichen aus anderen Schriften** aus, um nur die gewählte Schrift zu sehen, mit einem Kästchen, wo ihr
  eine Glyphe fehlt.
- **Zeichen mit mehrdeutiger Breite.** Einstellungen ▸ Terminal ▸ Zeichen mit mehrdeutiger Breite macht `±`, `§`,
  Griechisch, Kyrillisch und die übrigen „East Asian Ambiguous“-Zeichen zwei Zellen breit, für Software, die für
  CJK-Terminals geschrieben wurde. Das gilt für danach geschriebene Ausgabe; eine Shell oder ein Editor, der Text selbst
  vermisst, zählt sie womöglich weiterhin als eine Zelle.
- **Unterstreichungen.** Programme können einfache, doppelte (`SGR 21` oder `4:2`) und gewellte (`SGR 4:3`, Neovims
  Diagnosen) Unterstreichungen zeichnen; gepunktete und gestrichelte werden einfach gezeichnet. Blinkender Text
  (`SGR 5`) bleibt erhalten, wird aber nicht animiert.
- **Zoom.** ⌘= / ⌘− / ⌘0 oder eine Zoomgeste machen den Text größer, kleiner oder wieder so groß wie konfiguriert –
  nur im aktuellen Fenster. Zoomen ändert nie die Konfigurationsdatei. Schriftänderungen verschieben das Fenster nie und
  ändern nie seine Größe: Die sichtbaren Zeilen und Spalten passen sich ihm an, und was von einer Zelle übrig bleibt,
  erscheint als Hintergrund unter der letzten Zeile.
- **Thema.** Drei eingebaute Themen, `corta`, `solarized` und `mono`, jeweils mit heller und dunkler Variante;
  `appearance = auto` folgt macOS beim Umschalten. Heller und dunkler Modus wählen ihr Thema getrennt unter
  Einstellungen → Themen – ein helles Solarized neben einem dunklen Corta ist `theme = light:solarized,dark:corta`.
  Ein Wechsel blendet das Fenster sanft in seine neuen Farben über. Über **Darstellung ▸ Themeneditor…** oder in der
  Konfigurationsdatei kannst du ein eigenes Thema definieren oder von einem erben und ein paar Farben ändern
  ([Themes](../../CONFIGURATION.md#4-themes)).
- **Schaltflächen.** Primäre Aktionen verwenden die Akzentfarbe von macOS. Corta wählt je nach Hintergrund eine helle oder dunkle Beschriftung. Ein Wechsel des Terminalthemas ändert die Akzentfarbe der Schaltflächen nicht. In einem inaktiven Fenster kann eine verfügbare Schaltfläche grau erscheinen. Wenn die Glastönung verschwindet, passen sich ausgewählte Segmente und Symbole dem hellen oder dunklen Fenster an.
- **Unicode.** Chinesischer, japanischer und koreanischer Text belegt zwei Spalten und richtet sich mit allem anderen aus;
  Emoji, kombinierende Zeichen, Flaggen und Emoji-Sequenzen sind jeweils ein Cluster. Zeichen, die der Schrift fehlen,
  kommen aus den Ersatzschriften des Systems. Standardisierte Emoji-Darstellungssequenzen (ein Textzeichen gefolgt von
  VS16, wie ⚠️ oder ✍️) belegen zwei Spalten; die Textdarstellung bleibt schmal.
- **Eingabemethoden.** Pinyin, Kana, Hangul und jede andere Eingabemethode von macOS setzen direkt an Ort und Stelle
  zusammen, mit dem Kandidatenfenster neben dem Cursor.
- **Echtfarben.** 24-Bit-Farbe, die 256-Farben-Palette, fett, kursiv, unterstrichen, durchgestrichen, gedimmt und invertiert.
- **⌥ als Meta.** Standardmäßig aus, damit ⌥ die Zeichen der Tastaturbelegung tippt. Setze `option-as-meta = true` für
  Meta-Tasten im Emacs-Stil.
- **Signalton.** Ein Aufblitzen des Bereichs (`bell = visual`) oder ein Ton (`bell = audible`).

Unter **Einstellungen  ▸ Tastatur & Maus** folgen beide ⌥-Tasten mit `inherit` dem standardmäßig ausgeschalteten `option-as-meta`. Mit `left-option = meta` sendet die linke ein vorangestelltes Esc. Mit `right-option = text` tippst du rechts Akzente.

**Darstellung ▸ Schriftdiagnose…** zeigt Zellgröße, tatsächlich verwendete Schriften und fehlende Glyphen für acht Beispiele im aktiven Bereich. Geprüft werden lateinische Zeichen, Han, Kana, Hangul, Emoji und drei Symbole aus Nerd Fonts. Zellübergreifende Ligaturen werden nicht unterstützt.

<a id="private-sessions-and-sharing"></a>

## Private Sitzungen und Teilen

Wähle **Ablage ▸ Neues privates Fenster** (⇧⌘N). Neue Tabs und geteilte Bereiche bleiben privat. Corta lässt sie beim Wiederherstellen, Speichern von Layouts, erneuten Öffnen, übergreifenden Suchen und bei letzten Fehlern aus. Verzeichnis- und SSH-Verlauf, Programmmeldungen, Agentenübertragungen und Simulator-CLI-Zugangsdaten entfallen. Corta bittet die Shell, den Verlauf nicht zu speichern. Eigene Skripte und entfernte Dienste können weiterhin mitschreiben.

**Entfernte Projekte…** öffnet sich aus einem privaten Fenster in einem eigenen Panel. SSH und SFTP bleiben privat. Bewusstes Speichern oder Löschen ändert die gemeinsame Projektliste. Die verwaltete Fernbearbeitung ist deaktiviert. Downloads und Exporte bleiben erhalten.

Auch im separaten SFTP-Browser eines privaten Fensters kannst du Dateien selbst hoch- und herunterladen,
in der Übersicht öffnen und teilen. Wenn du das Fenster schließt, bleiben die Kopien anderer Apps erhalten.

**Einstellungen  ▸ Datenschutz & Sicherheit ▸ Automatische Kopien nur auf diesem Mac behalten**

Automatische Kopien bleiben in normalen Fenstern standardmäßig auf diesem Mac. Mit `copy-on-select = false` kopierst du nur noch manuell. `copy-on-select-local-only = false` erlaubt dafür die universelle Zwischenablage. Privat sind automatische Kopien und Schreibzugriffe durch Programme auch mit `allow-clipboard-write = true` gesperrt. ⌘C kopiert lokal. Andere lokale Apps können die Kopie lesen.

Wähle unter **Shell ▸ Befehle und Ausgabe** entweder **Auswahl an Agentenbereich senden** oder **Ausgabe des letzten Befehls an Agentenbereich senden** und einen lokalen Agenten im selben Fenster. Die Vorschau maskiert gängige Passwörter, Tokens, URLs mit Zugangsdaten, private Schlüssel und Pfade im Benutzerordner lokal. Du kannst die Quelle weglassen, einen weiteren Pfad wörtlich maskieren oder die Maskierung einmalig abschalten. Prüfe alles auf übersehene Daten. Bestätigen ergänzt nur den Entwurf, ohne ihn abzuschicken.

![Vorschau des Agentenentwurfs mit maskiertem Beispieltoken](../../brand/agent-draft.png)

<a id="simulator-cli-permissions"></a>

**Simulatorberechtigungen**

Die Seitenleiste funktioniert auch ohne CLI (standardmäßig aus). Lege unter **Einstellungen ▸ Simulatoren** die Grenzen fest und aktiviere die CLI im Assistenten. Aufnahme, Steuerung und Installation sind standardmäßig freigebbar, Ausschalten ist deaktiviert. Überspringe optionale KI-Regeln, um keine Dateien der Tools zu ändern. Prüfe Geräteerkennung und eingeschränkten Status in einem neuen normalen Bereich mit `corta sim status --json`. Für `run --app` sind Steuerung und Installation nötig.
Gib den absoluten Pfad zu einer vorhandenen `.app` für den iOS-Simulator oder einer Android-`.apk` an.

Wähle im betreffenden Bereich unter **Shell ▸ Terminal und Verbindung ▸ Simulatorberechtigungen…** die Rechte und dann **15 Minuten erlauben**. Dort siehst du die Restzeit und kannst **Zugriff entziehen** wählen. Die Einstellungen begrenzen die Auswahl. Alle Prozesse mit den Zugangsdaten des Bereichs teilen die Freigabe. Eine neue Shell benötigt eine neue Freigabe.

<a id="personalizing-the-terminal"></a>

## Das Terminal personalisieren

<a id="cursor-appearance"></a>

### Aussehen des Cursors

Öffne Einstellungen (⌘,) → Erscheinungsbild → Cursor. Wähle Block, Strich oder Unterstrich und aktiviere bei Bedarf
„Cursor blinken lassen“. Standard ist **Block, Blinken aus**. Die drei Formen und der unabhängige Schalter ergeben sechs
Kombinationen. In der Konfigurationsdatei heißen sie `cursor-shape` und `cursor-blink`. Änderungen gelten für offene
Bereiche. Terminalprogramme können über DECSCUSR vorübergehend eine eigene Form und ein eigenes Blinken wählen;
Parameter 0 oder ein Terminal-Reset kehrt zu deinen konfigurierten Standardwerten zurück. Das Blinken pausiert, solange
ein Bereich inaktiv, verborgen ist oder den Verlauf zeigt.

<a id="input-source-indicator"></a>

### Eingabequellenanzeige

Das fokussierte Terminal zeigt ein kleines Kennzeichen in der Symbolleiste oben rechts im Fenster: `A` für bestätigte
direkte Eingabe, `中` für Chinesisch, `あ` für Japanisch und `한` für Koreanisch. Andere Quellen zeigen ihren Sprachcode.
Fahre mit dem Zeiger darüber, um den vollständigen Namen der Quelle zu sehen. Ein neutrales Kennzeichen steht für Quellen,
deren internen Eingabemodus macOS nicht meldet, darunter IMEs von Drittanbietern mit eigenem Englisch-Umschalter.
Corta errät diesen Modus nie aus getipptem Text und ändert nie die Eingabequelle.

Einstellungen ▸ Tastatur & Maus ▸ Eingabequellenanzeige wählt **Automatisch** (Standard), **Immer im aktiven Bereich**
oder **Aus**. Der Standard zeigt die Anzeige nur bei Nutzern mit einer aktivierten nicht-lateinischen Tastaturbelegung
oder einem IME; rein lateinische Setups bleiben aufgeräumt. Beim Zurückschalten auf eine lateinische Belegung bleibt ein
dezentes `A` auf blassem Hintergrund – grau in der Symbolleiste, in der eigenen Textfarbe des Themas neben dem Prompt.
Neben dem Prompt verwenden nicht-lateinische Belegungen und eingebaute IME-Modi einen sanften Indigoton; in der
Symbolleiste ist jede Eingabequelle grau, das Zeichen selbst unterscheidet sie. Neben
dem Prompt folgen die Farben der Helligkeit des Terminalthemas statt der von macOS. In der Symbolleiste bleibt das
Kennzeichen, während ein Programm läuft – Claude Code, ein Editor –, da es keine Ausgabe verdeckt. Am rechten Rand der
Befehlszeile blendet die Shell-Integration es im Modus **Automatisch** während der Befehlsausführung aus. **Immer** kann
es während der Befehlsausgabe behalten. Beide Prompt-Modi blenden es aus, während du im Verlauf liest oder ein Programm
mit alternativem Bildschirm verwendest.

Die Einstellung **Position** wählt **Fenster-Symbolleiste** (Standard) oder **Rechter Rand der Befehlszeile**. Das
Kennzeichen in der Symbolleiste steht unabhängig von den Tasten zum Verbinden und für einen neuen Tab und bleibt an seinem Platz, wenn
Befehle länger werden oder umbrechen. Ausschalten oder die Platzierung an der Befehlszeile entfernt seinen Platz und
seinen Abstand in der Symbolleiste. An der Befehlszeile verschieben lange Befehle das Kennzeichen nach unten in freien
Platz, am rechten Rand; es verschwindet, wenn keine sichere Zeile bleibt, und fügt nie eine Zeile ein oder lässt das
Kindprogramm scrollen. Farben für direkte Eingabe und IME akzeptieren Hex-Werte; leere ein Feld für die dezente Standardgestaltung.

[Kennzeichen für chinesische Eingabequelle](../../brand/input-source-indicator.png) ·
[Ausweichen bei langen Befehlen](../../brand/input-source-long-command.png)

<a id="optional-local-system-status"></a>

### Optionaler lokaler Systemstatus

Öffne Einstellungen (⌘,) → Erscheinungsbild, aktiviere unter Untere Statusleiste die Option Systemstatus anzeigen und wähle die Messwerte, die du sehen willst:
CPU-Auslastung, Systemlast, Speichernutzung, Netzwerkraten, freier Speicherplatz und Wärmezustand. Sie ist standardmäßig
aus; jeder Messwert hat einen eigenen Schalter. Klicke auf die Leiste, um Namen, macOS-Version, Chip, Kernanzahl und
Gesamtspeicher des lokalen Hosts zu sehen. Die Leiste zeigt auch in einem SSH-Bereich „Lokal“; sie überwacht keinen
entfernten Server. In schmalen Fenstern klickst du für alle gewählten Messwerte.

Die Netzwerkschnittstelle ist standardmäßig automatisch. Gemessen wird eine primäre Schnittstelle, sodass VPN-Verkehr
nicht zum physischen Verkehr addiert wird. Gib in den Einstellungen einen bestimmten Schnittstellennamen ein, um
stattdessen diesen zu messen. Die Abtastung stoppt, solange jede aktivierte Leiste verborgen ist. Der Wärmezustand ist
eine vierstufige Meldung von macOS, keine Gradzahl.

Die Werte stehen als Gruppe mittig unter dem Terminal, Download und Upload in getrennten Spalten. Bei Platzmangel verschwinden der Reihe nach
Last, freier Speicherplatz, beide Netzwerkraten zusammen, Speicher, CPU und Wärmezustand. „Lokal“ bleibt sichtbar.
Die Anzeigen für CPU und Speicher sind unter 75 % grau, ab 75 % orange und ab 90 % rot. Der Tooltip, VoiceOver
und die Hostdetails enthalten alle ausgewählten Messwerte.

<a id="creating-and-editing-themes"></a>

### Themen erstellen und bearbeiten

Einstellungen → Themen → Neu, neben Heller Modus oder Dunkler Modus, öffnet einen grafischen Editor; was du sicherst,
wird das Thema dieses Modus. Benenne deine Kopie, wechsle zwischen
dunkler und heller Variante und ändere Farben mit Farbwählern oder HEX-Werten. Die Vorschau aktualisiert sich, ohne die
Terminalfenster zu ändern. „Thema speichern“ aktiviert es und speichert es dauerhaft; „Abbrechen“ behält dein bisheriges
Thema. Eigene Themen bieten „Thema bearbeiten“. „Quellfarben wiederherstellen“ setzt die aktuelle Variante zurück. Du kannst
dieselbe Konfigurationsdatei weiterhin von Hand bearbeiten. Ändert sich dieses eigene Thema außerhalb des Editors, öffne
den Editor vor dem Speichern erneut.

Darstellung → Themeneditor öffnet die grafische Farbbearbeitung direkt. Darstellung → Lokale Hostdetails zeigt die
Hostkonfiguration, ohne die optionale Statusleiste zu brauchen. Dieselbe Taste für Hostdetails gibt es unter
Einstellungen → Terminal. Die Vorschauen im Erscheinungsbild folgen ausdrücklichen Moduswechseln sofort und zeigen die
gewählte Cursorform und den Blinkstatus. Terminalprogramme können den Cursorstil weiterhin vorübergehend überschreiben.

<a id="compact-tab-indentation-zsh"></a>

### Kompakte Tab-Einrückung (zsh)

Standardmäßige lokale zsh-Sitzungen laden die mitgelieferten Hooks automatisch, wenn die Verzeichnisvorschläge
oder die Verlaufsvorschläge aktiviert sind (beide standardmäßig an). Du musst deine Startdateien nicht ändern. Wenn du eigene zsh-Argumente verwendest oder diesen
automatischen Start abgeschaltet hast, installiere oder aktualisiere die Shell-Integration unter Einstellungen →
Terminal und öffne dann eine neue Shell. Mit geladenen Hooks fügt Tab in einer Befehlszeile, die nur Leerraum enthält,
vier Leerzeichen ein. Tab nach Befehlstext behält die bestehende Vervollständigung. Das ist ein ZLE-Widget; die
Tabstopps der Terminalausgabe bleiben bei acht Spalten, und Vollbildprogramme erhalten weiterhin die Tab-Taste.
Ohne die Integration behält die Shell ihr eigenes Tab-Verhalten.

<a id="language"></a>

### Sprache

Hilfe und „Über Corta“ öffnen das englische Handbuch von `main`. Wähle oben eine Übersetzung. Die Website verlinkt die Anleitung zur Veröffentlichung separat, wenn sie im jeweiligen Tag vorliegt.

Unter **Einstellungen ▸ Allgemein ▸ App-Sprache** stehen Englisch, vereinfachtes und traditionelles Chinesisch,
Japanisch, Koreanisch, Deutsch, Französisch, Spanisch und brasilianisches Portugiesisch zur Wahl.
**Systemeinstellung folgen** übernimmt die von macOS für Corta gewählte Sprache. Beende Corta und öffne die App
erneut, um die Änderung zu übernehmen. Die Region in macOS und die Spracheinstellungen der Shell bleiben unverändert.

<a id="when-a-session-ends"></a>

## Wenn eine Sitzung endet

Ein Bereich behält seine Ausgabe, nachdem die Shell beendet wurde: Die Ausgabe wird leicht abgedunkelt, und ein Feld
sagt in einem Satz, was wie geendet hat – mit dem Exit-Code oder dem Signal, das es beendet hat. Der Cursor verschwindet,
aber Scrollen, Auswählen, Kopieren und die Suche mit ⌘F funktionieren rund um das Feld weiter. **Neue Sitzung** startet
die Shell oder Vorgabe im Bereich neu; **Bereich schließen** schließt ihn. Eine direkt verbundene SSH-Sitzung nennt den
Host, mit dem sie verbunden war, und bietet **Neu verbinden** für eine neue Verbindung; den Exit-Code 255 von ssh erklärt
sie als abgerissenes Netzwerk oder einen Host, der nicht mehr antwortet. Beide Tasten löschen die Ausgabe darüber – das
Feld sagt es –, und die neue Sitzung beginnt in der Größe und Schriftgröße des Bereichs. Wer Python oder ein anderes
Programm verlässt und in eine laufende Shell zurückkehrt, beendet die Terminalsitzung nicht.

Scheitern Ein- oder Ausgabe einer Sitzung oder zeichnet ein Bereich nicht mehr, bietet dasselbe Feld **Erneut versuchen**
oder, bei einer Verbindung, **Neu verbinden**; der Fehlertext des Systems steht unter **Details**.

![Beendete Sitzung mit ihrer letzten Ausgabe und Aktionen zur Wiederherstellung](../../brand/session-ended.png)

<a id="scrollback-search-and-selection"></a>

## Verlauf, Suche und Auswahl

- **Scrollen.** Trackpad oder Mausrad, oder ⇧Bild↑ / ⇧Bild↓, ⇧Pos1 / ⇧Ende. Jede Sitzung behält `scrollback-lines`
  Zeilen Verlauf (10.000).
- **Suche.** ⌘F öffnet die Suchleiste über dem Verlauf; ⌘G und ⇧⌘G springen zum nächsten und vorherigen Treffer.
  **Groß-/Kleinschreibung** und **`*`** (regulärer Ausdruck) werden dort umgeschaltet und merken sich ihren Zustand in der
  Konfigurationsdatei (`search-case-sensitive`, `search-regex`). Die Leiste sitzt oben rechts im Bereich und wandert nach
  unten, solange der Cursor oder der aktuelle Treffer darunter läge; in einer schmalen Teilung wird sie schmaler, statt
  den Bereich zu verdecken. Jeder Bereich hat seine eigene Leiste.
- **Auswählen.** Ziehen zum Auswählen, Doppelklick für ein Wort, Dreifachklick für eine Zeile. In normalen Fenstern wird eine fertige Auswahl
  sofort kopiert (`copy-on-select`); ⌘C kopiert ebenfalls. Eine Kopie bestätigt ein Lichtband, das einmal
  über den kopierten Text gleitet (ein einzelnes sanftes Aufleuchten bei Bewegung reduzieren), oder ein Hinweis, wenn der Text
  aus dem Blick gescrollt ist. In einem Programm, das die Maus verwendet – `vim`, `htop` –,
  halte ⌥ beim Beginn des Ziehens gedrückt, um trotzdem Text auszuwählen (`mouse-override-modifier`).
- **Einfügen.** ⌘V. Eingefügter Text wird als Einfügung markiert (Bracketed Paste), sodass eine Shell, die das unterstützt –
  zsh, fish, bash 5.1 oder neuer –, einen eingefügten Befehl einsetzt, ohne ihn auszuführen, bis du Return drückst. Ein Programm kann Bracketed Paste einschalten, ohne es zu verstehen. Corta warnt vor dem Einfügen
  von Text, der einen Zeilenumbruch enthält, ob der Modus an ist oder nicht. Corta warnt außerdem vor einer Pipe in eine Shell
  (oder `bash <(curl …)` und Verwandten), sudo, erzwungenem rekursivem Löschen, einer Fortsetzung mit Backslash oder
  unsichtbaren / bidirektionalen Zeichen. Prüfe die Risikohinweise und die Textvorschau, bevor du **Einfügen** oder
  **Abbrechen** wählst; versteckte Zeichen erscheinen als Codes wie `⟦U+202E⟧`. **Für diesen Bereich nicht mehr warnen**
  gilt, bis dieser Bereich geschlossen wird. Standard ist `paste-warning = dangerous`. Das ältere `always` wirkt genauso. `off` schaltet nur normale Warnungen aus. Für Produktion bleibt die Bestätigung erforderlich. Das sind vorsichtige Muster, kein Shell-Parser und keine Garantie, dass anderer Text sicher ist.
  Eine große Einfügung, die die Shell noch abarbeitet, lässt sich mit ⌃C abbrechen: Der noch nicht gesendete Teil wird
  verworfen, und der Interrupt geht direkt durch.

  Einfügevorgänge über 64 KiB werden im Hintergrund geprüft; das Fenster bleibt bedienbar. Erneutes Einfügen ersetzt den noch geprüften Text. Über 4 MiB wird nichts gesendet und Corta meldet dies.
- **Dateien ablegen.** Lege Dateien oder von anderen Apps bereitgestellte Dateien auf einem Bereich ab, um ihre Pfade in Anführungszeichen über den Einfügekanal einzutragen, ohne Return. Beim Überfahren beginnt kein Download. Der Empfang läuft asynchron und wartet höchstens 120 Sekunden; Fehler erscheinen im Bereich. Ändert sich währenddessen die Sitzung oder die Vordergrund-Prozessgruppe, verwirft Corta das Ablegen.

  **Eine Datei aus dem Finder wird dort verwendet, wo sie liegt, und Corta entfernt sie nie. Eine Datei, die nur eine andere App liefern kann, etwa aus Fotos oder ein Mail-Anhang, kommt als temporäre Kopie an:** Sichere sie an anderer Stelle, wenn du sie behalten willst. Die Kopie verschwindet, wenn ihr Bereich geschlossen wird, auch mit seinem Tab oder Fenster, oder wenn Corta endet. Ein danach noch laufendes Programm kann sie nicht mehr lesen, und ein anderswohin kopierter Pfad gilt nicht mehr. Das gilt auch für alte Pfade im Verlauf und in der Shell-Historie, und ⇧⌘T bringt einen Bereich ohne seine Kopien zurück. Beim Verschieben des Bereichs in einen anderen Tab oder ein anderes Fenster bleiben sie erhalten. Hält ein anderes Programm eine Datei offen oder gibt es einen System-Snapshot, wird der Platz eventuell erst später frei. **Einstellungen ▸ Datenschutz & Sicherheit ▸ Lokale Daten** zeigt den Platz und bietet **Jetzt entfernen …**.
- **Rechtsklick.** Der angeklickte Bereich bietet Suchen … und Befehlsausgabe kopieren für den abgeschlossenen Befehl,
  dessen Ausgabe die angeklickte Zeile enthält; das Kopieren ist auf Prompts, auf dem alternativen Bildschirm
  (Vollbildprogramme) und ohne Shell-Integration deaktiviert. Auf einem Link bietet er Link öffnen und Link kopieren, auf
  einem `path:line:column`-Verweis Pfad öffnen und Pfad kopieren. Geöffnet wird mit denselben Linkprüfungen, demselben
  eingestellten Editor und derselben Bestätigung für entfernte Hosts wie beim Klicken. Programme mit Mausmeldungen
  erhalten Rechtsklicks weiterhin selbst.
- **Text exportieren …** (⇧⌘S) sichert die Auswahl – oder, ohne Auswahl, den gesamten Verlauf und Bildschirm – in eine Datei.
- **Löschen.** Drei Befehle, weil sie Verschiedenes verwerfen:

  | Befehl | Bildschirm | Verlauf | Modi und Farben |
  | --- | --- | --- | --- |
  | Bildschirm löschen (⌘K) | gelöscht; bereiter Shell-Prompt und Eingabe bleiben | behalten | behalten |
  | Verlauf löschen | behalten | verworfen | behalten |
  | Terminal zurücksetzen | gelöscht | verworfen | zurückgesetzt |

  Mit Shell-Integration verschiebt Bildschirm löschen den bereiten Prompt samt vollständiger Eingabe nach oben und behält
  Bearbeitungscursor, Umbrüche, Farben und breite Zeichen. Es sendet keine Tasten und führt die Eingabe nie aus. Ein Prompt,
  der noch ausgegeben wird, ein laufender Befehl oder eine Shell ohne Markierungen für einen bereiten Prompt behalten das
  gewöhnliche Löschen mit Sprung nach oben links. Programme auf dem alternativen Bildschirm wie vim bleiben unverändert;
  ebenso ein Editor, dessen Prompt bereits in den Verlauf gescrollt ist, damit kein Teil seiner Eingabe verloren geht.

  Verlauf löschen und Terminal zurücksetzen fragen zuerst und sagen, wie viele Zeilen sie verwerfen würden – außer
  der Verlauf ist leer oder `confirm-close = false` schaltet die Frage ab.

<a id="inspect-a-failed-command"></a>

### Fehlgeschlagene Befehle untersuchen

Wähle unter **Fenster ▸ Zuletzt fehlgeschlagene Befehle…** mit ↑↓ einen Befehl. ⌘I (**Fehler prüfen**) gruppiert wiederholte Fehler nach Datei mit Zeile und Spalte. Return springt zum Befehl. **Im Editor öffnen** nutzt `open-file-command`. Relative Pfade beziehen sich auf den ursprünglichen lokalen Ordner. Entfernte Dateien erfordern einen absoluten Pfad und dieselbe aktive Hostverbindung. **Kontext kopieren** kopiert nur auf diesen Mac. **Zum KI-Entwurf …** zeigt den maskierten Ausschnitt, Bereichsnamen und Exit-Status vor dem Hinzufügen zum Entwurf.

<a id="keyboard-copy-mode"></a>

### Kopieren per Tastatur

Beende die Zeicheneingabe und schließe **Text verfassen…**. Wähle **Bearbeiten ▸ Tastatur-Kopiermodus umschalten**. Pfeile oder `hjkl` bewegen den Cursor, `w b` springen wortweise, `0 $` zum Zeilenrand, `g G` zum Dokumentrand, Bild auf/ab seitenweise. `v` oder Leertaste, ⇧V und ⌃V wählen Zeichen, logische Zeilen oder Rechtecke. `t` markiert URL, Dateiverweis oder Wort. `[`, `]` und `o` wählen die vorige, nächste oder aktuelle abgeschlossene Befehlsausgabe. `y` oder Return kopiert und beendet, Esc oder `q` beendet ohne Kopie. Scrollposition und noch vorhandene Auswahl werden wiederhergestellt.

<a id="reuse-a-recent-argument"></a>

### Ein kürzlich verwendetes Argument übernehmen

Filtere unter **Bearbeiten ▸ Letztes Argument wiederverwenden …** Pfade, Git-Hashes und Branches, Container, Pods, Ports sowie Anfrage- und Trace-IDs im aktuellen Bereich. Prüfe die Anführungszeichen. **Zum Entwurf hinzufügen** hängt ein Argument an den Entwurf an. Es erfolgt weder eine Shell-Eingabe noch ein eigener Verlauf. Zeilen mit üblichen Hinweisen auf Zugangsdaten entfallen.

Beide Prüfungen lesen auf Abruf bis zu 2.048 physische Zeilen und 384.000 Zellen. Unvollständige logische Zeilen und solche über 4.096 UTF-8-Bytes entfallen. Die Liste enthält bis zu 100 Diagnosen oder 80 verschiedene Argumente. Wähle bei geänderter Quelle oder Sitzung erneut.

<a id="links-and-file-references"></a>

## Links und Dateiverweise

- **URLs** zeigen beim Darüberfahren ihr Ziel und den Hinweis auf ⌘-Klick und öffnen sich mit ⌘-Klick; setze
  `link-activation = click`, um sie stattdessen mit einem einfachen Klick zu öffnen. Halte ⌘ über einem Link – auch einem,
  den ein Programm ausdrücklich markiert (OSC 8, wie es `ls --hyperlink` ausgibt) –, um ihn zu unterstreichen und sein
  echtes Ziel als Tooltip zu sehen, bevor du klickst; der Klick selbst öffnet ihn sofort.
- **Dateiverweise.** Ein `path:line:column` in der Programmausgabe – ein Compilerfehler, ein fehlgeschlagener Test –
  öffnet sich per ⌘-Klick in deinem Editor. Sag Corta mit `open-file-command`, welcher Editor, beginnend mit seinem
  vollständigen Pfad, zum Beispiel
  `open-file-command = /usr/local/bin/code --goto {file}:{line}:{column}`
  ([Following a file reference](../../CONFIGURATION.md#following-a-file-reference)).

Das Öffnen eines Dateiverweises setzt ein konfiguriertes `open-file-command` voraus. Corta öffnet aus der Ausgabe
abgeleitete Dateien nie in ihrer Standard-App des Systems: Manche Dateitypen führen beim Öffnen Code aus.

Ein Klick öffnet nur das im Tooltip genannte Ziel. Hat neue Ausgabe den Text unter dem Zeiger verändert, aktualisiert der Klick nur den Tooltip. Prüfe ihn und klicke erneut. Dateiverweise wie `path:line:column` erfordern bei beiden Einstellungen von `link-activation` weiterhin ⌘-Klick.

<a id="shell-integration"></a>

## Shell-Integration

Mit der Shell-Integration sieht Corta, wo jeder Befehl beginnt und endet. Installiere sie über
**Einstellungen ▸ Terminal ▸ Shell-Integration**: Sie fügt einen markierten Block in die Startdatei deiner Shell ein –
`~/.zshrc`; für bash sowohl `~/.bashrc` als auch `~/.bash_profile` (oder welche Login-Datei bash auch liest); oder
`~/.config/fish/config.fish` –, und **Entfernen** nimmt genau diesen Block wieder heraus. Der Block in der Startdatei
wird nur installiert, wenn du die Taste drückst. Standardmäßige lokale zsh-Sitzungen laden Cortas mitgelieferte Hooks
außerdem automatisch, ohne deine Startdateien zu bearbeiten, wenn **Verzeichnisvorschläge (zsh)** oder
**Verlaufsvorschläge (zsh)** aktiviert ist (Standard). Eigene zsh-Argumente, bash, fish und entfernte Shells nutzen diesen automatischen Start nicht. Installiere in
diesen Shells kompatible Hooks, um dort Befehlsgrenzen zu erhalten.

Meldet die Einstellung eine veraltete Integration, wähle **Aktualisieren** und öffne eine neue Shell. Nur die App zu
aktualisieren ersetzt einen früher installierten Block in der Startdatei nicht.

Mit geladenen Hooks, ob automatisch oder über die Startdatei:

- **Prompt-Markierungen.** Eine dünne Linie links neben jedem Prompt, grün bei Erfolg des Befehls und rot bei Fehlschlag.
  Ein leeres Return zeichnet keine Linie und erzeugt keinen abgeschlossenen Eintrag im Befehlsverlauf.
- **Springen.** ⌘↑ / ⌘↓ springen zwischen Befehlen und halten auch an Markierungen, die ein Programm mit iTerm2s
  `OSC 1337;SetMark` setzt; ⇧⌘↑ / ⇧⌘↓ springen zwischen den fehlgeschlagenen. Exit-Status 130 gilt als abgebrochen, nicht als fehlgeschlagen.
- **Die Ausgabe eines Befehls.** Aus der Befehlspalette: **Ausgabe des letzten Befehls kopieren**,
  **Schnappschuss der laufenden Befehlsausgabe** (was ein Build bisher ausgegeben hat), **Befehlsausgabe exportieren…**
  in eine Datei und **Dateiverweis in Befehlsausgabe öffnen**, der das letzte ausgegebene `path:line` öffnet.

<a id="search-output-across-windows"></a>

### Ausgaben in mehreren Fenstern suchen

Der Schnellwechsel findet Bereiche und Projekte, der Befehlsverlauf Befehle. ⌘F durchsucht den Verlauf des aktuellen Bereichs.

- **Im Arbeitsbereich suchen.** Wähle in einem Terminalfenster **Fenster ▸ Im Arbeitsbereich suchen…**. Ein gespeicherter
  Arbeitsbereich durchsucht seine laufenden Bereiche; ein normales Fenster durchsucht seine eigenen Tabs. Gib den genauen Text
  ein und drücke Return. Die Suche ignoriert Groß- und Kleinschreibung, folgt weichen Zeilenumbrüchen und funktioniert auch ohne
  gemeldeten Exit-Status. Die Zeilennummer unterscheidet identische Zeilen im selben Bereich. Jede Trefferzeile erscheint einmal.
  Klicke sie an oder nutze ↑, ↓ und Return, um den letzten Treffer auszuwählen. Esc schließt das Fenster.

  Jede Seite zeigt bis zu 100 Zeilen. **Ältere Einträge suchen** ersetzt die aktuelle Seite durch ältere Treffer. Klicke auf
  **Suchen**, um neu zu beginnen. Bereiche, die auf den Start warten, werden übersprungen. Ein Bereich im alternativen Bildschirm
  bleibt vorgemerkt und wird von **Ältere Einträge suchen** erneut geprüft, sobald die Shell zurückkehrt. Übersprungene überlange
  Zeilen werden ebenfalls gemeldet. Hat sich der ursprüngliche Text geändert oder ist er abgelaufen, suche erneut. Ein Suchverlauf
  wird nicht gespeichert.

  **Alle Fenster** schließt weitere Fenster ein. Private Bereiche bleiben ausgeschlossen. Mehrere Wörter filtern Host, Ordner und Vordergrundprogramm. **Fehlgeschlagene Befehle** und **Letzter Befehl** brauchen erhaltene Markierungen für Prompt, Ausgabebeginn und Abschluss. Ohne Ausgabegrenzen bleibt der Text unter **Alle Ausgaben** auffindbar. Die Kopiertaste am Treffer kopiert die zugehörige Ausgabe vollständig auf diesen Mac.

- **Zuletzt fehlgeschlagene Befehle.** Wähle **Fenster ▸ Zuletzt fehlgeschlagene Befehle…** oder suche die Aktion in der
  Befehlspalette. Jede Zeile zeigt Arbeitsbereich (falls vorhanden), Tab, Bereich, gemeldeten Exit-Status und Uhrzeit. Teilen zwei
  Tabs im selben Fenster denselben Titel, unterscheidet sie die Tab-Nummer. Klicke auf eine Zeile oder nutze ↑, ↓ und Return, um
  den Befehl in seinem aktuellen Tab einzublenden. Der Befehl bleibt im Scrollback; Corta sendet weder Text noch Return an die
  Shell. Mit ⌘R aktualisierst du die Liste, Esc schließt sie.

  Die Ansicht prüft die letzten 512 gespeicherten Einträge pro laufendem Bereich (begrenzt durch das Verlaufslimit) und listet
  die neuesten 100 Fehlschläge auf. Exit-Status 130 zählt als abgebrochen, ein fehlender Status als unbekannt. Die Übersicht
  zählt laufende Befehle separat und markiert Bereiche ohne Verlauf. Eine leere Liste kann bedeuten, dass die Shell keinen Status
  gemeldet hat. Einträge verfallen nach einem Leeren, einem Sitzungsneustart oder Verdrängung aus dem Scrollback. Ein alternativer
  Bildschirm muss geschlossen werden, bevor du zu einem Prompt dahinter zurückkehren kannst. ⌥⌘J springt weiterhin **Zum nächsten
  wartenden Bereich**.

  ![Zwei fehlgeschlagene Befehle in getrennten Arbeitsbereichen mit Tabs namens Build](../../brand/recent-failures.png)
- **Befehlsverlauf.** **Befehlsverlauf durchsuchen…** listet jeden Befehl mit Zeit, Exit-Status und Verzeichnis;
  **Einfügen** setzt einen zurück an den Prompt, und **Ausführen** führt ihn erneut aus (`command-history-limit`). Ein
  Befehl, den die Liste nicht vollständig zeigen kann – mehrzeilig, am Zeilenrand abgeschnitten oder mit einem
  Tabulator –, oder einer, dessen Text sich geändert hat, seit die Liste ihn zeigte, wird eingefügt statt ausgeführt,
  sodass er vollständig am Prompt steht und auf dein Return hin läuft.
- **Verlaufs- und Infofenster.** Der Befehlsverlauf öffnet zentriert über dem aufrufenden Fenster und bleibt im nutzbaren
  Bereich seines Bildschirms; **Corta ▸ Über Corta** öffnet wie die Infofenster anderer Apps in der Mitte dieses
  Bildschirms. Ein bereits offenes Fenster bleibt dort, wohin du es geschoben hast.
  Die feste Größe des Befehlsverlaufs hält die Suche und die Filter für Verzeichnis / Projekt / Status / Host sichtbar;
  ein leeres Ergebnis zeigt **Keine Befehle** und die Anzahl der Treffer.
- **Benachrichtigungen bei langen Aufgaben.** Mit `notify-on-long-task = true` meldet sich ein Befehl, der länger als
  `notification-threshold` Sekunden (30) lief, beim Abschluss mit einer Mitteilung, **wenn sein Fenster nicht das
  Hauptfenster ist** – vorausgesetzt, macOS hat Corta die Erlaubnis für Mitteilungen erteilt. Aktiviere das unter
  Einstellungen ▸ Allgemein und prüfe dort den Status der Erlaubnis. Klicke auf die Mitteilung, um zum Befehl zu springen.

Ohne Shell-Integration sind diese Befehle deaktiviert, statt stillschweigend nichts zu tun, und Mitteilungen greifen auf
eine Schätzung anhand von Eingabe und Ausgabe zurück.

<a id="the-working-directory"></a>

## Das Arbeitsverzeichnis

Corta kennt das Verzeichnis, in dem deine Shell ist, wenn die Shell es meldet (die Shell-Integration tut das).
Aus der Befehlspalette:

- **Arbeitsverzeichnis im Finder anzeigen** und **Pfad des Arbeitsverzeichnisses kopieren**.
- **In übergeordnetes Verzeichnis wechseln** und **In Projekt-Stammverzeichnis wechseln** (der nächste Ordner mit `.git`)
  tippen das `cd` für dich – nur, wenn kein Befehl läuft und der Prompt leer ist.
- **Übergeordnetes Verzeichnis in neuem Bereich öffnen** und **Projekt-Stammverzeichnis in neuem Bereich öffnen** teilen
  den Bereich mit einer dort gestarteten Shell.

Das Ordnersymbol in der Titelleiste steht ebenfalls für das Verzeichnis: Ziehe es oder ⌘-klicke darauf, um den Pfad zu
sehen. Ist `directory-history` an (Standard), merkt sich Corta die lokalen Verzeichnisse, in denen deine Befehle liefen.
Mit ⇧⌘J findest du die letzten Verzeichnisse. **Einstellungen ▸ Datenschutz & Sicherheit ▸ Verlauf** zeigt, wie viele es sind,
und löscht sie.

<a id="directory-suggestions-zsh"></a>

## Verzeichnisvorschläge (zsh)

Corta bringt Verzeichnisvorschläge mit, die in standardmäßigen lokalen zsh-Sitzungen aktiviert sind. Tippe `cd `, um die
Ordner im aktuellen Verzeichnis in einem kompakten Feld neben deiner Eingabe zu sehen. Es erscheint unter der Eingabe,
wenn Platz ist, oder darüber nahe dem unteren Rand des Bereichs. Eine abgerundete Glaskapsel mit getöntem Hintergrund und
Rand hebt es von früherer Ausgabe ab; es kann einen kleinen Teil dieser Ausgabe vorübergehend verdecken und belegt keine
Terminalzeilen. Tippe weiter, um die Ordner zu filtern;
neben dem Cursor erscheint ein blasses Suffix. So kann `cd De` zum Beispiel `Developer/` vorschlagen. Vorschläge sind
Vorschauen: Sie gehören nicht zu deinem Befehl, bevor du sie übernimmst.

![Feld mit Verzeichniskandidaten neben cd, mit Markierungen für erfolgreiche, fehlgeschlagene und abgebrochene Befehle](../../brand/directory-suggestions.png)

Solange ein Vorschlag sichtbar ist:

| Taste | Aktion |
| --- | --- |
| Links / Rechts | Den vorherigen / nächsten Ordner wählen, statt den Eingabecursor zu bewegen. |
| Tab | Das gewählte Verzeichnis in die Eingabe übernehmen; nicht ausführen. Ersetzt die native Tab-Vervollständigung, solange Vorschläge sichtbar sind. |
| Esc | Die Vorschläge für die aktuelle Eingabe schließen. Drücke Esc, bevor du mit Links / Rechts den Befehl bearbeitest, oder noch einmal für die eigene Esc-Aktion der Shell. Mit `bindkey -v` wechselt derselbe Druck auch in den Befehlsmodus. |
| Hoch / Runter | Die normale Navigation im Befehlsverlauf der Shell beibehalten. |
| Umschalt+Tab | An die in der Shell konfigurierte Belegung durchreichen. |
| Return | Nur die tatsächliche Eingabe ausführen; nie automatisch einen blassen Vorschlag übernehmen. |

Du kannst relative Pfade, Unterverzeichnisse und `~/`-Pfade filtern. Nachdem Tab einen Ordner mit `/` am Ende
eingefügt hat, werden seine Unterverzeichnisse die nächsten Kandidaten; wiederhole das für einen tieferen Pfad und drücke
Return, wenn du `cd` ausführen willst. Angeboten werden nur Ordner, ein Ordner mit nur Dateien hat also keine weiteren
Kandidaten. Versteckte Ordner erscheinen, wenn du einen Punkt
voranstellst. Komplexe Shell-Ausdrücke behalten die native Vervollständigung. Bash und fish behalten ihre eigene
Vervollständigung; Vorschläge erscheinen nur in einer Shell, die Corta mit seinen automatischen zsh-Hooks gestartet hat,
nie auf entfernten Rechnern oder in eigenen Shell-Befehlen, selbst bei installierter Shell-Integration.

**Optional: ausschalten.** Schalte in **Einstellungen ▸ Terminal ▸ Shell** die Option **Verzeichnisvorschläge (zsh)**
aus oder setze in deiner Konfigurationsdatei:

```ini
directory-completion = false
```

Das deaktiviert Cortas Vorschläge und das Abfangen von Tasten sofort, und das native Bearbeiten und Vervollständigen der
Shell steht wieder zur Verfügung. Öffne die Shell neu, nachdem du es wieder aktiviert hast. Für die automatischen lokalen
Hooks gibt es keinen Block in einer Startdatei zu löschen. Hast du die Shell-Integration zusätzlich manuell installiert,
entfernt ihre Taste **Entfernen** diesen separaten Block; zum Abschalten der Verzeichnisvorschläge ist das nicht nötig.

<a id="history-suggestions-zsh"></a>

## Verlaufsvorschläge (zsh)

Wenn du in einer standardmäßigen lokalen zsh-Sitzung den Anfang eines früheren Befehls tippst, erscheint sein Rest blass
hinter dem Cursor. Der jüngste passende einzeilige Befehl gewinnt. Nach `git status` schlägt `git st` zum Beispiel `atus`
vor. Der Hinweis ist nur eine Vorschau, bis du ihn übernimmst.

![Ein Rest aus dem lokalen zsh-Verlauf, blass hinter dem Cursor](../../brand/history-suggestions.png)

| Taste | Wirkung, solange der Hinweis sichtbar ist |
| --- | --- |
| Rechts / Ende | Den vorgeschlagenen Rest ans Ende der Eingabe anhängen, ohne auszuführen. |
| Esc | Den Hinweis schließen, bis sich die Eingabe ändert. Mit `bindkey -v` wechselt derselbe Druck auch in den Befehlsmodus. |
| Tab / Shift+Tab / Hoch / Runter | Die normale Vervollständigung und Verlaufsbelegung der Shell behalten. |
| Return | Nur die tatsächliche Eingabe ausführen. |

Leere Eingabe, ein Cursor mitten in der Zeile und mehrzeilige Verlaufseinträge zeigen keinen Hinweis. Bei `cd ` bleiben
die Verzeichnisvorschläge, solange sie an sind; sind sie aus, erscheinen Verlaufshinweise. Während der Eingabe über eine
Eingabemethode verschwinden die Hinweise, damit deren eigene Kandidaten verfügbar bleiben. Ist zsh-autosuggestions geladen,
überlässt Corta ihm die Verlaufsvorschläge. Bash, fish, entfernte Shells und eigene Startbefehle behalten ihre Bearbeitung.

Standardmäßig an. Schalte **Einstellungen ▸ Terminal ▸ Shell ▸ Verlaufsvorschläge (zsh)** aus oder setze
`history-suggestions = false`, um Hinweise sofort auszublenden und die normalen Tasten wiederherzustellen. Öffne die Shell
nach dem Einschalten neu. Die Verzeichnisvorschläge haben einen eigenen Schalter. Beide nutzen temporäre Start-Wrapper und
lassen deine Startdateien unverändert. Corta nutzt den Verlauf im Speicher von zsh, liest nie `HISTFILE` und protokolliert
oder speichert vorgeschlagenen Text nie. Reste mit mehr als 128 Unicode-Zeichen werden weggelassen.

<a id="remote-work-ssh-and-sftp"></a>

## Arbeiten aus der Ferne: SSH und SFTP

Corta verwendet das OpenSSH des Systems – deine `~/.ssh/config`, Schlüssel, Agent und `ProxyJump` gelten alle – und hat
keine eigene SSH-Implementierung.

<a id="preview-or-share-an-sftp-file"></a>

### Eine SFTP-Datei ansehen oder teilen

Wähle eine einzelne reguläre Datei aus. Die Leertaste öffnet die **Übersicht**. Zum Teilen wähle **Teilen …**
im Kontextmenü. In beiden Fällen lädt Corta eine temporäre Kopie über die Warteschlange herunter. Prüfe zuerst
die Dateigröße und mit wem du die Datei teilst. Du kannst den Download in der Übertragungsliste abbrechen.

Schließt du die Übersicht, gibt Corta die Vorschaukopie frei. Brichst du die Auswahl des Dienstes ab,
gibt Corta nur die zum Teilen geladene Kopie frei. Der gewählte Dienst kann die Datei noch lesen,
nachdem du den SFTP-Browser geschlossen hast. Meldet er kein Ergebnis, kann die temporäre Kopie länger
erhalten bleiben. Corta kann bereits beim Empfänger gespeicherte Kopien nicht zurückholen.

<a id="mark-a-production-or-staging-server"></a>

### Produktions- und Staging-Server kennzeichnen

Trage unter **Shell ▸ Terminal und Verbindung ▸ Serverumgebungen…** etwa `production:api, staging:preview` ein oder nutze `server-environments` (Standard `none`). Pro Hostname oder SSH-Alias gilt eine exakte Regel ohne Beachtung von Großschreibung, Benutzer und Port. Von Corta gestartete Verbindungen können rot für Produktion oder orange für Staging markiert sein.

Bestätige jedes Einfügen in Produktion, auch bei abgeschalteten normalen Warnungen. Mit einer Produktionsregel gilt das auch für ungeklärte entfernte Ziele, etwa manuell gestartetes SSH. Wechselt das geschützte Ziel oder die Vordergrundprozessgruppe, wird das Einfügen abgebrochen. Der verwaltete Remote-Editor warnt vor Produktionsuploads und wählt standardmäßig Abbrechen. Direkte Eingaben und Skripte sind ausgenommen.

Beim Ausführen aus dem Verlauf und beim Überschreiben oder Löschen im SFTP-Browser gibt es keine zusätzliche Produktionswarnung. Prüfe selbst das Ziel.

<a id="link-a-remote-project"></a>

### Ein entferntes Projekt verknüpfen

1. Wähle **Fenster ▸ Entfernte Projekte…** oder das Menü neben einem gespeicherten Arbeitsbereich. Prüfe den Namen. **Startordner auf diesem Mac** zeigt die lokalen Pfade im gespeicherten Layout.
2. Gib einen Host ein oder wähle einen SSH-Alias. Ein eingetippter Name, der noch in der SSH-Konfiguration steht, gilt als dieser Alias. Lass Benutzer und Port leer, um deine SSH-Konfiguration zu verwenden. Gib einen absoluten **entfernten Ordner** ein, etwa `/srv/My Project`. **Link sichern** speichert diese Angaben auf diesem Mac. Beim erneuten Öffnen des Arbeitsbereichs bleibt die Verbindung manuell.
3. Wähle **SFTP öffnen…** oder **SSH öffnen…** und prüfe das Ziel. Mit Abbrechen kannst du die Felder ändern oder einen anderen Host wählen. Du kannst ein Ziel ausprobieren, bevor du es sicherst. Wurde ein Alias umbenannt, lade die Liste neu und wähle den Ersatz.
4. SFTP öffnet den gewünschten Ordner und kann eine bestehende Verbindung wiederverwenden. Prüfe den angezeigten Pfad, wenn ein Ordner verschoben wurde oder der Zugriff fehlt. Über **Ziel bearbeiten…** auf der Fehlerseite kannst du den Ordner korrigieren. SSH öffnet ein eigenes Terminal. Melde dich selbst an und wechsle das Verzeichnis.

![Ein lokaler Arbeitsbereich, verknüpft mit einem entfernten Projektordner](../../brand/remote-projects.png)

**Kopien prüfen** vergleicht lokale Dateien mit den zuletzt bekannten entfernten Versionen. Die Prüfung läuft offline und erkennt keine neuere Serveränderung. Eine übersprungene Übertragung kann weiterhin lokale Änderungen enthalten. Eine Datei in Verwendung kann bereits der letzten Kopie entsprechen. Die Liste kennzeichnet nicht prüfbare Kopien, Konflikte und Übertragungen getrennt. Entscheide in den normalen Hinweisen der entfernten Bearbeitung, was hochgeladen wird. Prüfe nach Änderungen erneut.
Pro Prüfung können insgesamt 256 MiB für das Projekt gelesen werden. Kopien, die das verbleibende Limit überschreiten, können ungeprüft bleiben.

**Link entfernen…** vergisst nur diese Zuordnung. Links sind unabhängig von gespeicherten Layouts, daher kannst du einen Link auch nach dem Löschen des Arbeitsbereichs entfernen. Du erreichst sie unter **Einstellungen ▸ Arbeitsbereiche ▸ Entfernte Projekte…**.

- **Das Host-Kennzeichen.** Ein Bereich, der mit einem anderen Rechner verbunden ist, zeigt *Entfernt:* am Anfang des
  Fenstertitels. Es nennt Host und Ordner, wenn die entfernte Shell sie meldet (dort ist die Shell-Integration
  installiert), und das von dir eingegebene Ziel, wenn die Verbindung aus dem Verbindungsdialog kam; sonst sagt es, dass
  der Bereich entfernt ist, ohne zu wissen, welcher Host.
- **Neu verbinden.** Endet eine `ssh`- oder `mosh`-Sitzung, führt **Erneut mit Host verbinden** denselben Befehl als neue
  Verbindung noch einmal aus.
- **Verbinden.** Die Globustaste der Symbolleiste öffnet **Mit Host verbinden**, einen Dialog mit einem Umschalter
  **Terminal / Dateien (SFTP)**: ein Terminal über SSH oder der Datei-Browser. Tippe den Host – einen Namen, eine Adresse,
  `user@host` oder einen SSH-Alias. Hostfeld, Modusschalter, Vorschläge und Tasten nutzen abgerundete Glasflächen. Nur die
  Hostliste scrollt. In einem kleinen Fenster wird sie kürzer, wenn du **Erweitert** öffnest, um Benutzer, Port oder einen privaten
  Schlüssel einzutragen. Leer entscheiden deine
  `~/.ssh/config` und die Standardwerte von OpenSSH. Ein gewählter Schlüssel wird zuerst angeboten, und andere Schlüssel
  im `ssh-agent` werden nicht versucht. Der Dialog listet jüngste Verbindungen und die `Host`-Namen aus deiner `~/.ssh/config`.
  Jede jüngste Verbindung zeigt das Ziel samt eingegebenem Benutzer und Port, und wenn vorhanden den Schlüsselnamen und die letzte
  Nutzung. Fahre über eine Zeile, um die Standardwerte zu sehen. Hosts, die nur Git annehmen (`github.com`
  oder ein `Host` mit `User git`), fehlen, und die Liste sagt, welche. Tippe, um die Liste einzugrenzen, klicke auf einen
  Eintrag (oder nutze ↑ und ↓ im Host-Feld), um die Felder zu füllen, und doppelklicke oder drücke Return, um zu
  verbinden. Eine Terminalverbindung kommt erst in die Liste, wenn sie steht – ein Host, der dich abweist oder keine
  Shell hat, nicht. Fahre mit dem Zeiger über einen jüngsten Host und klicke ✕, oder rechtsklicke ihn, um ihn zu
  vergessen; Einstellungen ▸ Datenschutz & Sicherheit ▸ Zuletzt verbundene Hosts löscht alle.
- **Dateien dieses Bereichs.** Aus einem Bereich geöffnet, der mit einem anderen Rechner verbunden ist, bietet der Dialog
  zuerst die Dateien dieses Hosts an; drücke Return oder **Dateien durchsuchen**, um sie zu öffnen.
- **Entfernte Dateien durchsuchen …** öffnet einen SFTP-Browser für den Host des Bereichs: auflisten, hochladen,
  herunterladen, umbenennen und löschen. Die erste Verbindung zu einem Host bittet dich, den Hostnamen zu bestätigen.
  Unterbrochene Übertragungen kannst du fortsetzen. Vor dem Überschreiben einer Datei fragt Corta nach.
  Ein Ordner-Download stoppt, wenn ein Name mit einer `.corta-part`-Zwischendatei kollidiert, und bewahrt die vorhandene
  Datei. Wähle ein anderes Ziel oder kläre diese Datei einzeln; ein ordnerweites Überschreiben kann keine Teildatei verschlucken.
- **Im Browser**, wie im Finder: ⌘[ und ⌘] gehen zurück und vor, ⌘↑ zum übergeordneten Ordner, ⌘R aktualisiert,
  ⇧⌘G (oder ein Klick auf den Pfad) tippt einen Pfad, ⇧⌘N legt einen Ordner an und ⇧⌘. zeigt unsichtbare Dateien.
  Klicke auf einen Spaltentitel zum Sortieren. Rechtsklicke eine Zeile für ihre Aktionen; doppelklicke einen Ordner, um
  ihn zu öffnen. Lege Dateien aus dem Finder auf der Liste ab – oder auf einer Ordnerzeile –, um sie hochzuladen; beim Ziehen wird die Liste (oder die Zeile) umrandet und nennt das Ziel. Ziehe eine Datei in den Finder, um sie herunterzuladen. Übertragungen findest du unter der Pfeiltaste der
  Symbolleiste, mit Geschwindigkeit, Restzeit und „Im Finder zeigen“.
  Mit ⌘F filterst du alle geladenen Dateinamen im SFTP-Verzeichnis. Nach der Übertragung kannst du übersprungene Dateien prüfen.
  Esc im Filterfeld führt ohne neue Serveranfrage zur vorherigen Seite zurück. Alles auswählen gilt nur für die aktuelle Seite. Bei Ordnern siehst du getrennte Zahlen für übertragene, vorhandene und übersprungene Dateien sowie Beispiele für die Gründe.
- **Eine entfernte Datei bearbeiten.** **Bearbeiten** im Browser – oder ein ⌘-Klick auf ein `path:line` in einem
  entfernten Bereich – lädt eine Kopie herunter und öffnet sie in deinem Editor. Lege zuerst
  **Einstellungen ▸ Terminal ▸ Datei öffnen mit** fest, mit einem absoluten Pfad zum Editor und den Platzhaltern
  `{file}`, `{line}`, `{column}` ([Beispiele](../../CONFIGURATION.md#following-a-file-reference)). Das Hochladen deiner
  Änderungen ist ein eigener, ausdrücklicher Schritt, und Corta prüft zuerst, ob sich die entfernte Datei inzwischen
  geändert hat. Dateien über 64 MiB werden nicht auf diese Weise kopiert; lade sie über den Browser herunter, der den
  Fortschritt zeigt und abbrechen kann. Eine Kopie, die 30 Tage lang niemand geöffnet oder geändert hat, wird bei der
  nächsten Nutzung der Remote-Bearbeitung entfernt; eine mit Änderungen, die du weder hochgeladen noch verworfen hast, bleibt.
- **Namen.** Ein entfernter Name mit Steuerzeichen, Rechts-nach-links- oder Nullbreitenzeichen zeigt diese als `�`, und
  ein Download speichert sie als `_`, damit ein Name nicht als ein anderer durchgehen kann.

Fragt der Server nach einem Passwort, einer Schlüssel-Passphrase oder einem Einmalcode, oder ist ein Host neu und sein
Schlüssel braucht deine Entscheidung, fragt der Browser in einem Dialog auf seinem Fenster und reicht deine Antwort an
OpenSSH weiter; nichts wird gespeichert, sodass ein erneutes Verbinden wieder fragt. **Verbindung abbrechen** im
Passwortdialog beendet nur den aktuellen Verbindungsversuch dieses Fensters und führt dich zurück zum Host-Feld.
In anderen Fenstern bleiben die Anmeldedialoge auch bei demselben Host geöffnet.
**Abbrechen** bei der Passphrase eines Schlüssels überspringt nur diesen Schlüssel, und ssh versucht die
nächste Anmeldeart. Der Hostschlüssel-Dialog zeigt den Fingerabdruck und hat „Abbrechen“ als Standard. Ein Schlüssel im
`ssh-agent` oder im Schlüsselbund, oder eine bestehende `ControlMaster`-Verbindung aus deinem Terminal, meldet sich ohne
Nachfrage an.

Scheitert eine Verbindung, sagt sie in einem Satz, warum – Passwort oder Schlüssel nicht angenommen, Host antwortet
nicht, Hostschlüssel unbekannt oder geändert, der Server bietet kein SFTP –, mit den Worten von ssh unter **Details**,
und bietet **Erneut versuchen** oder **Verbindung bearbeiten**.

Uploads aus der Remote-Bearbeitung vergleichen neben Größe und Änderungszeit auch den entfernten Inhalt und senden den
privaten Schnappschuss, den du bestätigt hast. Sicherst du nach der Bestätigung eine weitere lokale Änderung, fragt Corta
erneut nach einer Entscheidung; Sicherungen während eines Uploads bleiben ausstehend. Nach einem Verbindungsfehler
verbindet die nächste Bearbeitung oder der nächste Upload neu, und ein fehlgeschlagener Upload behält seine ausstehende
Entscheidung. Ist die Verbindung aufgebaut, wird ein Vorgang, der nach 120 Sekunden nicht fertig ist,
abgebrochen und der Upload erneut angeboten – eine hängende Verbindung hält eine Bearbeitung nicht ewig fest. Bewahre unentschiedene lokale Änderungen auf, bevor du App-Daten löschst. Siehe die
[Richtlinie zu gespeicherten Daten](../../SECURITY.md#5-data-at-rest) (Englisch).

**Eine hängende Verbindung.** Nach einem Netzausfall kann `ssh` weiterlaufen; normales Wiederverbinden ist dann nicht verfügbar. **Beenden und erneut mit Host verbinden…** im Menü und in der Befehlspalette fragt nach Bestätigung, beendet die alte Verbindung und startet denselben Befehl erneut. Entfernte Aufgaben können dabei enden, und die Ausgabe im Bereich wird gelöscht.

Bei `ProxyJump` oder `ProxyCommand` kann ein Zwischenhost fragen. Der Dialogtitel weist darauf hin, und der Hinweis zum Hostschlüssel sagt, dass der Fingerabdruck nicht zum Ziel gehört. Prüfe den Fragesteller, bevor du das Passwort des Ziels eingibst. Jeder Verbindungsschritt hat 30 Sekunden Zeit; die Anzeige eines Anmeldedialogs zählt nicht mit. Danach ist ein neuer Versuch möglich.

Du kannst eine Übertragung auch während der Zielprüfung abbrechen. Brichst du eine fortgesetzte Übertragung ab,
bleibt die Teildatei (`.corta-part`) erhalten. Klickst du in der Zeile auf **Wiederholen**, vergleicht Corta
die gespeicherten Bytes mit dem Anfang der Quelldatei, bevor es Daten anhängt. Bei großen Dateien kann das dauern.
Bei einem Upload muss Corta dazu unter Umständen die Teildatei auf dem Server lesen.
Weichen die Daten voneinander ab, bleibt die Teildatei unverändert. Starte die Übertragung erneut und wähle
**Beide behalten**, um die Datei unter einem neuen Namen zu speichern, oder **Ersetzen**, um die Teildatei zu
ersetzen und von vorn zu beginnen.

Schlagen beim Hochladen sowohl das Ersetzen der Zieldatei als auch das Wiederherstellen der alten Datei fehl,
prüfe die in der Fehlermeldung genannten Pfade der alten (`.corta-old-…`) und der neuen Datei (`.corta-part`).
Sichere beide vor einem erneuten Versuch getrennt. Lösche oder überschreibe keine der beiden Dateien.

Antwortet die lokale Festplatte bei der Prüfung nicht binnen fünf Sekunden, schlägt diese Zeile mit Wiederholungsmöglichkeit fehl; das Fenster bleibt bedienbar. Ein fehlgeschlagener erneuter Download meldet den Fehler und bietet die Konfliktentscheidung wieder an, ohne die lokale Kopie zu ändern. Während des Downloads gespeicherte Änderungen bleiben erhalten und benötigen eine neue Freigabe.

<a id="images-in-the-terminal"></a>

## Bilder im Terminal

Programme, die das **Kitty-Grafikprotokoll** sprechen, können Bilder direkt im Text zeigen:

```sh
kitten icat --transfer-mode=stream picture.png
```

Bilder scrollen mit dem Text, bleiben im Verlauf und werden zusammen mit dem umgebenden Text durch „Bildschirm löschen“
oder „Verlauf löschen“ entfernt. Innerhalb des Scrollbereichs eines Programms – etwa im Bereich eines Vollbildprogramms –
bewegt sich ein Bild mit dem Text des Bereichs und wird abgeschnitten, wo es über dessen Rand hinausscrollt. Ein Bild darf
bis zu 8192 Pixel pro Seite und insgesamt 16 Millionen Pixel groß sein. Andere Werkzeuge, die das Protokoll unterstützen,
etwa `timg` oder `chafa`, funktionieren ebenfalls, solange sie das Bild selbst senden: Corta weigert sich bewusst, einen
von einem Programm genannten Dateipfad zu lesen, und Animation wird nicht unterstützt. Ein Bild, das größer als der
Bereich ist, wird passend skaliert.

<a id="simulators"></a>

<a id="simulatoren"></a>

## Geräte erstellen und Apps finden

**Prüfe das Ziel.** Jedes Fenster hat seine eigene Geräteauswahl. Beim Wechsel startet das bisherige Gerät weiter. Ziehe eine Simulator-`.app` oder Android-`.apk` auf die passende Vorschau. Corta installiert die App und versucht, sie zu starten. Prüfe vor der Deinstallation Name, Kennung und Gerät. Die App-Daten werden ebenfalls gelöscht.

Teste Darstellung, Textgröße oder einen simulierten Standort im **Inspektor**. Warte das Ergebnis ab und prüfe es auf dem Gerät. Fehlgeschlagene Vorgänge lassen sich wiederholen.

Für ein iPad muss das ausgewählte Xcode eine installierte iOS-Laufzeit und ein damit kompatibles iPad-Modell anbieten.

Wähle im Menü „Darstellung“ den Eintrag **Simulator-Seitenleiste ein-/ausblenden**. Wähle ein Gerät oder **Neuer Simulator**. Prüfe bei Android die API-Stufe, die Architektur und die Variante des Systemabbilds.

Öffne auf dem laufenden Gerät **Installierte Apps** und gib einen Teil des Namens oder der Kennung ein. Nach dem Leeren bleibt der Fokus im Suchfeld. Wähle nach einer Installation **App-Liste aktualisieren**.

<a id="the-command-palette"></a>

## Die Befehlspalette

⇧⌘P öffnet die Befehlspalette: jeden Befehl, den Corta hat, nach Namen durchsuchbar, mit seinem Kurzbefehl daneben.
Tippe ein paar Buchstaben und drücke Return. Buchstaben passen in ihrer Reihenfolge, nicht unbedingt zusammenhängend
(`spr` findet Split Pane Right); auch der Name einer Gruppe (`panes`) oder der Konfigurationsname eines Befehls
(`new-tab`) findet ihn. Kürzlich ausgeführte Befehle stehen oben. Ein Klick auf ein anderes Fenster schließt die Palette
und lässt dieses Fenster vorne. Sie ist der schnellste Weg zu den Befehlen ohne Standard-Kurzbefehl.

Die Überschriften gliedern die Treffer. Wenn du mit den Pfeiltasten die Auswahl änderst, fordert Corta VoiceOver auf, den neuen Eintrag und den zugewiesenen Kurzbefehl vorzulesen. Der Fokus bleibt im Suchfeld.

<a id="macos-integration"></a>

## macOS-Integration

- **Kurzbefehle.** Zwei Aktionen: **Corta-Fenster öffnen** (optional in einem Ordner) und **Corta-Fenster in den Vordergrund**.
  Keine davon führt einen Befehl in einer Shell aus.
- **Dienste.** Ausgewählter Terminaltext wird dem Menü **Dienste** angeboten.
- **Sichere Tastatureingabe.** **Shell ▸ Sichere Tastatureingabe** hindert andere Apps daran, deine Tastenanschläge zu
  lesen, während Corta vorne ist – zum Eintippen von Passwörtern. Ein Schloss in der Titelleiste zeigt, wann sie
  tatsächlich aktiv ist.
- **VoiceOver** liest den Text des Terminals vor und folgt dem fokussierten Bereich.
- **Zwischenablage aus Programmen.** Standardmäßig aus. Mit `allow-clipboard-write = true` darf ein Programm – auch eines
  in `tmux` oder über `ssh` – Text in deine Zwischenablage legen (OSC 52). Nichts darf ihn zurücklesen.

<a id="speed-and-battery"></a>

## Geschwindigkeit und Akku

Corta tut von selbst das Schnelle; nichts hier braucht eine Einstellung. Das ist es, was es tut, damit du weißt, was du
erwarten kannst.

- **Beim Tippen fordert Corta die maximale Bildwiederholrate an.** Während du tippst, einfügst oder mit einer
  Eingabemethode zusammensetzt, fordert Corta die maximale Bildrate des Displays an – 120 Hz auf einem ProMotion-Display –
  und lässt sie eine Sekunde nach der letzten Taste wieder sinken. Stromsparmodus, ein inaktives Fenster und thermische
  Last senken die Obergrenze wieder, wenn du nicht tippst; kritische thermische Last tut das immer.
- **Vollbild mit einem Bereich kann die Latenz unter macOS 27 oder neuer senken.** Corta stellt seine Frames dann direkt
  auf dem Display dar und überspringt den Compositor des Fensterservers: etwa ein Frame weniger vom Tastendruck bis zum
  Bildschirm auf dem gemessenen Mac. Eine Teilung, die Suchleiste oder irgendetwas anderes, das über dem Text gezeichnet
  wird, holt den Compositor zurück, solange es sichtbar ist. Unter macOS 26 nutzt jedes Fenster den Kopierpfad über die
  klassische Queue als Kompatibilitätsmaßnahme gegen einen WindowServer-Absturz (#380); die obigen Latenzwerte wurden auf
  diesem System nicht gemessen. (`CORTA_DIRECT_FULLSCREEN=0` in der Startumgebung deaktiviert die Vollbild-Änderungen,
  aber nicht den Kompatibilitätspfad für macOS 26.)
- **Lesen und Anzeigen laufen getrennt.** Der PTY-Leser analysiert weiter, während das Display den aktuellen Stand anzeigt. [Performance §5.33](../../PERFORMANCE.md#533-terminal-v2-measurements) trennt die V2-Messungen für Parser, PTY-Eingabe und Darstellung.
- **Scrollen und Vollbildprogramme zeichnen nur neu, was sich geändert hat.** vim, less, tmux und eine Statuszeile
  scrollen, indem sie bereits Gezeichnetes verschieben.
- **Der Verlauf wird im Speicher komprimiert.** Beim Wechsel von 120 auf 140 Spalten bei 100.000 Zeilen sank fünf Sekunden nach der erneuten Komprimierung der Median des physischen Speicherbedarfs des Benchmark-Prozesses von 277,0 auf 10,7 MiB. Der Bedarf hängt von Text und Fenstergröße ab.
- **Leerlauf heißt Leerlauf.** Ein blinkender Cursor wird von macOS animiert statt von Corta neu gezeichnet, eine Shell im
  Leerlauf verursacht keine periodischen Aufwachvorgänge, und ein verdecktes oder minimiertes Fenster hört ganz auf zu zeichnen.
- **Verborgene Bereiche treten zurück.** Zwei Sekunden, nachdem ein Bereich verborgen wurde – ein anderer Tab, ein
  minimiertes Fenster –, wird seine Ausgabe mit Hintergrundpriorität gelesen, damit sie nicht mit dem konkurriert, was du
  gerade ansiehst. Nichts geht verloren, und Tippen oder Einfügen darin stellt sofort die volle Priorität wieder her.

[Performance](../../PERFORMANCE.md) (Englisch) enthält die Messungen und wie sie entstanden sind.

<a id="settings-and-the-config-file"></a>

## Einstellungen und die Konfigurationsdatei

Suche in den Einstellungen nach einem Schlüssel, einem Kurzbefehl oder einer Beschriftung auf Englisch oder in vereinfachtem Chinesisch. Ein Treffer führt zum passenden Eintrag. Wie `dangerous` warnt auch die ältere Einstellung `paste-warning = always` bei mehrzeiligem oder riskantem Einfügen.

Alle Einstellungen stehen in einer Textdatei, `~/.config/corta/config`. **Corta ▸ Einstellungen …** (⌘,) bearbeitet
dieselbe Datei, und das Bearbeiten der Datei von Hand wird genauso unterstützt:

Die Einstellungen sind eine Seitenleiste mit Kategorien, aufgebaut wie die Systemeinstellungen:

- **Allgemein** ([App-Sprache](#language) · `app-language`) – die Größe neuer Fenster, Fenster wiederherstellen, Schließen bestätigen, Benachrichtigungen bei langen
  Aufgaben und Updates.
- **Erscheinungsbild** — Hell oder Dunkel, Schriftart, Größe, Live-Vorschau, Cursorform und Blinken, untere Statusleiste und Hostdetails.
- **Themen** — Themen für jeden Modus und grafischer Editor.
- **Terminal** — Scrollback, Befehlsverlauf, Zeichenbreite, Signalton, Suche, Shell-Vorschläge und Markierungen, Dateiaufruf und Shell-Integration.
- **Tastatur & Maus** – Wahltaste als Meta, wie Links sich öffnen, die Sondertaste, die Text auswählt, während ein
  Programm die Maus belegt, Kopieren beim Auswählen sowie Modi und Farben der Eingabequellenanzeige.
- **Tastaturkurzbefehle** – die Taste jedes Befehls; neben einer geänderten erscheint ein Pfeil zum Zurücksetzen.
- **Verbindungen** – Mit Host verbinden und gespeicherte Vorgaben.
- **Arbeitsbereiche** — Gespeicherte Layouts und Remote-Projekte.
- **Simulatoren** — Android-Ressourcenprofil, Grenzen für CLI-Berechtigungen und optionale Agentenregeln.
- **Datenschutz & Sicherheit** – Schreiben in die Zwischenablage durch Programme (OSC 52), Sichere Tastatureingabe, der
  Verzeichnisverlauf und zuletzt verbundene Hosts.

Diese Bedienelemente bearbeiten dieselbe Konfigurationsdatei. Farben eigener Themen lassen sich grafisch oder über die
Datei bearbeiten.

Die Globustaste in der Symbolleiste des Fensters verbindet mit einem Host, für ein Terminal oder für seine Dateien: ein
Dialog auf dem Fenster mit dem Host – er darf ein Alias aus der Konfiguration sein – und Benutzer, Port und privatem
Schlüssel unter **Erweitert**; er schlägt zuletzt verwendete und konfigurierte Hosts vor, und ein leerer Benutzer, Port
oder Schlüssel folgt der OpenSSH-Konfiguration. Aus einem entfernten Bereich bietet er zuerst die Dateien dieses Hosts an
([Arbeiten aus der Ferne](#remote-work-ssh-and-sftp)).

```ini
theme = corta
appearance = auto
font-size = 14
scrollback-lines = 20000
notify-on-long-task = true
bind.equalize-panes = ctrl+cmd+e
```

Die meisten Einstellungen gelten sofort; einige wenige (Fenstergröße, Länge des Verlaufs) gelten für das nächste Fenster
oder die nächste Sitzung. [Configuration](../../CONFIGURATION.md) (Englisch) listet jeden Schlüssel, seinen Standardwert und
wann er wirksam wird.

<a id="keyboard-shortcuts"></a>

## Tastaturkurzbefehle

Ändere jeden Kurzbefehl mit `bind.<command>` in der Konfigurationsdatei; ein leerer Wert entfernt ihn, und der
Tastenanschlag erreicht dann das Programm im Terminal:

```ini
bind.equalize-panes = ctrl+cmd+e
bind.close =
```

Mit `sequence.split-right = ctrl+cmd+k > r` drückst du im Terminal ⌃⌘K und binnen 1,25 Sekunden R. Esc bricht ab. Die erste Kombination muss frei sein und ⌘ enthalten. ⌘D bleibt aktiv. Laufende Zeicheneingabe und der Tastaturkopiermodus haben Vorrang.

**Hilfe ▸ Tastaturkürzel** zeigt die geltenden Kurzbefehle in ausgerichteten Spalten; Befehle ohne Belegung sind mit
**Nicht festgelegt** beschriftet. Das Kontextmenü des Terminals zeigt dieselben konfigurierten Kurzbefehle.

Das Menü **Shell** hält Teilen, Wiederöffnen und Bildschirm löschen direkt bereit. Andere Werkzeuge sind unter
**Fokus verschieben**, **Befehle und Ausgabe**, **Arbeitsverzeichnis**, **Bereichslayout** und
**Terminal und Verbindung** gruppiert.

Die Standardwerte, Stand dieser Version – [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (Englisch) ist die
maßgebliche Liste:

| Befehl | Kurzbefehl |
| --- | --- |
| Neues Fenster / Neuer Tab | ⌘N / ⌘T |
| Neues privates Fenster | ⇧⌘N |
| Schnellwechsel… | ⇧⌘J |
| Zum nächsten wartenden Bereich springen | ⌥⌘J |
| Schließen | ⌘W |
| Bereich nach rechts / unten teilen | ⌘D / ⇧⌘D |
| Fokus verschieben | ⌥⌘ + Pfeil |
| Bereichsgröße ändern | ⌃⌘ + Pfeil |
| Bereich vergrößern | ⇧⌘↩ |
| Geschlossenen Bereich wieder öffnen | ⇧⌘T |
| Größer / Kleiner / Originalgröße | ⌘= / ⌘− / ⌘0 |
| Suchen … / Nächsten suchen / Vorherigen suchen | ⌘F / ⌘G / ⇧⌘G (Nächsten und Vorherigen suchen sind fest) |
| Kopieren / Einfügen / Alles auswählen | ⌘C / ⌘V / ⌘A |
| Eine Seite scrollen / ganz nach oben oder unten | ⇧Bild↑, ⇧Bild↓ / ⇧Pos1, ⇧Ende |
| Vorheriger / Nächster Befehl | ⌘↑ / ⌘↓ |
| Vorheriger / Nächster fehlgeschlagener Befehl | ⇧⌘↑ / ⇧⌘↓ |
| Text exportieren … | ⇧⌘S |
| Bildschirm löschen | ⌘K |
| Einstellungen … | ⌘, |
| Arbeitsbereich wechseln … | ⌥⌘P |
| Zum vorherigen Arbeitsbereich wechseln | ⌥⌘B |
| Befehlspalette … | ⇧⌘P |

Jeder andere Befehl – Bereiche gleichmäßig aufteilen, Verlauf löschen, Terminal zurücksetzen, Entfernte Dateien
durchsuchen …, die Befehle zu Befehlsausgabe und Arbeitsverzeichnis – hat keine Standardtaste und ist in der
Befehlspalette nur eine Suche entfernt. [Keyboard shortcuts](../../CONFIGURATION.md#5-keyboard-shortcuts) (Englisch) hat die
vollständige Tabelle mit dem `bind.`-Namen jedes Befehls.

<a id="when-something-goes-wrong"></a>

## Wenn etwas schiefgeht

Die [Fehlerbehebung](TROUBLESHOOTING.md) behandelt, was du siehst, wenn etwas fehlschlägt, und wie du es behebst – ein
Download, den macOS nicht öffnet, eine abgelehnte Schrift, ein Kurzbefehl, der nichts tut.
[Features and limitations](../../FEATURES.md) (Englisch) listet, was Corta noch nicht kann. Melde alles andere über
[GitHub Issues](https://github.com/noah-qin/Corta/issues/new/choose). Für Fragen zur Nutzung geh zu
[Discussions → Q&A](https://github.com/noah-qin/Corta/discussions/categories/q-a) oder frag in `#help` im
[Discord](https://discord.gg/QNdWfdwr7j).

<a id="coding-agent-state-and-program-notifications"></a>

## Status von Coding-Agenten und Programmbenachrichtigungen

Wähle im Shell-Menü die Auswahl oder die letzte Befehlsausgabe für den Agentenbereich. „Body only“ entfernt die voreingestellte Kopfzeile mit der Quelle. Pfade im Text bleiben erhalten. Mit Return fügst du den Text dem Entwurf hinzu, mit ⌘Return der Eingabe des Agenten. Sende ihn dort ab.

Wenn du das Einfügen abbrichst oder die Warteschlange den Text ablehnt, öffne das Eingabefeld im selben Bereich erneut. Hänge den ungesendeten Text bei Bedarf an den neuen Entwurf an und prüfe ihn vor dem nächsten Versuch mit ⌘Return.

**Claude Code ist derzeit das einzige Kommandozeilenwerkzeug mit einer eigenen Integration des Aufgabenstatus.** Es wurde
mit dem installierten **Claude Code 2.1.310** unter macOS arm64 entwickelt und abgenommen; das ist keine
Kompatibilitätsgarantie für alle Claude-Versionen. Codex, Gemini CLI, pi, Kimi, Grok Build, Qwen Code, OpenCode und Aider
haben in Corta keinen eigenen Adapter für den Aufgabenstatus. Allgemeine Protokolle für Benachrichtigungen und Fortschritt
stehen jedem Programm offen; eine Prozesserkennung ist keine vollständige Agent-Integration. Siehe
[Umfang der Kompatibilität und Grenzen der Prüfung](../../CONFORMANCE.md#cli-signal-compatibility) (Englisch).
Im Test meldete Codex 0.166.0 seinen Zustand über den allgemeinen Parser.

Standardmäßig unterscheiden Agent-Bereiche auf ihrem Tab In Arbeit (Akzentfarbe), Wartet auf dich (orange), Fertig
(grün), Fehlgeschlagen (rot), Untätig (grau) und Status unbekannt (hohler grauer Punkt). Untätig heißt, dass kein laufender
Durchgang gemeldet ist – auch vor Beginn oder nach dem Ende der Arbeit; nur ein ausdrückliches `done` bedeutet Abschluss. Ein
Fortschrittsring folgt Meldungen über OSC 7501 oder OSC 9;4. Das Dock zählt wartende Bereiche und zeigt den Gesamtfortschritt.
Öffne die Befehlspalette oder **Fenster → Agenten**, um jeden Agent-Bereich in allen Fenstern zu finden; ein Eintrag fokussiert
ihn. In der Palette stehen die Agenten beim Stöbern zuerst und beim Suchen nach den passenden Befehlen; Return führt weiterhin
den markierten Befehl aus – wechsle mit den Pfeiltasten zu einem Agenten, um zu ihm zu springen. Mehrere Agenten in einem
Bereich werden mit ihrem dringendsten Status gezeigt. Status und App-Namen meldet das Programm selbst; es sind keine
geprüften Identitäten. Allgemeine OSC-21337-Metadaten können den aktuellen Status mit einer Anzeigefarbe und einer
Statusbezeichnung ergänzen, wenn der Aufgabentitel leer ist. Ohne Aufgabenstatus bleibt die Bezeichnung Status unbekannt.
`status-color` wird nur als Metadaten aufbewahrt; Text in nativen Tabs und Menüs nutzt die Systemfarbe. Claude Code 2.1.310
aktiviert diesen Metadatenkanal nicht.

Die Statusabfrage von Claude Code über OSC 7501 braucht in einer gewöhnlichen interaktiven Sitzung keine Einstellung. Sie
erfordert Claude Code 2.1.295 oder neuer; Cortas geprüfte Referenz ist 2.1.310, nicht dieser ganze Versionsbereich. Mit
`allow-passthrough` gelangt der Status nicht durch tmux: Claude prüft tmux selbst. Claudes Hintergrundsitzungen melden auch
im angehängten Zustand kein OSC 7501; das unterscheidet sich von einem verborgenen Corta-Bereich mit einer interaktiven
Sitzung. Entferne `CLAUDE_CODE_DISABLE_TERMINAL_TITLE`, um Abfrage und Meldung zu erlauben. Siehe
[Anthropics Anforderungen an das Terminal](https://code.claude.com/docs/en/terminal-config#see-session-status-in-your-terminal).
Wenn ein verborgener Corta-Bereich um Erlaubnis bittet, eine Frage stellt oder eine Anmeldung braucht, sendet Corta eine
feste Nachricht. Für den eigenen Nachrichtentext von Claude Code setze dessen `preferredNotifChannel` in Claudes
`settings.json` oder unter `/config` → Local notifications auf `ghostty` (OSC 777), `iterm2` (OSC 9) oder `kitty` (OSC 99).
`auto` wählt für Corta keinen Nachrichtenkanal. `terminal_bell` sendet BEL, `iterm2_with_bell` ergänzt OSC 9 um BEL, und
`notifications_disabled` schaltet Claudes eigenen Benachrichtigungskanal ab, nicht aber Cortas 7501-Hinweise. Corta weist
sich weiterhin als Corta aus. Diese Claude-spezifischen Protokolldetails beruhen auf der geprüften Referenzversion; ob sie
verfügbar sind, hängt von der installierten Claude-Version ab. Claudes ausdrückliche Erlaubnishinweise kommen meist nach
etwa sechs Sekunden ohne Tippen; Erinnerungen an den Abschluss warten meist etwa 60 Sekunden und setzen voraus, dass kein
Hintergrund-Agent läuft. Sie sind von den sofortigen Statusmeldungen getrennt. Siehe
[zeitlicher Ablauf der Benachrichtigungen](https://code.claude.com/docs/en/hooks#notification). Dass Corta OSC 9;4 versteht,
heißt nicht, dass Claude in Corta Fortschritt sendet: Der Fortschrittskanal von 2.1.310 braucht `terminalProgressBarEnabled`
und ein Terminal, das er als fortschrittsfähig erkennt; Cortas normale Kennung gehört nicht dazu.

Programme ohne Statusunterstützung erkennt Corta am Namen des Vordergrundprozesses (claude, claude-code, codex, gemini,
aider, opencode); weitere Namen fügst du mit `agent-processes = my-agent,another-agent` hinzu. Solche Bereiche zeigen
Status unbekannt, solange der Prozess aktiv ist: Ausgabe und neu gezeichnete Prompts beweisen nicht, dass eine Aufgabe
läuft. Die Rückkehr zur Shell oder ein sauberes Prozessende bedeutet Untätig, nicht Fertig; ein bekannt fehlgeschlagenes
Ende bedeutet Fehlgeschlagen. Benachrichtigungen und BEL bitten um Aufmerksamkeit, ohne den Aufgabenstatus zu ändern. Stille
allein bedeutet keinen Abschluss. Die bisherige Einstellung für BEL (hörbar / sichtbar / stumm) bleibt unverändert. Eine
gemeldete Befehlsgrenze der Shell beendet veralteten Status und Fortschritt auch dann, wenn ein abgestürztes Werkzeug kein
Zurücksetzen mehr senden kann. Exit-Status 130 (oder eine direkt gestartete Sitzung, die durch SIGINT endet) bedeutet
unterbrochen / Untätig, nicht Fertig; andere bekannte Exit-Status ungleich null bedeuten Fehlgeschlagen. Ein neu gemeldeter
Befehl löscht die alte Zusammenfassung. Ohne Shell-Grenze oder Sitzungsende kann Corta einen stillen Absturz nicht allein an
der Ausgabe erkennen.

`agent-status = false` blendet Statusanzeigen und Liste aus. `notify-from-programs = false` schaltet Programm- und
Agent-Hinweise ab. Programmnachrichten erscheinen als Nachrichten des Bereichs unter Cortas Bereichsnamen, gekürzt und
bereinigt, und werden je Bereich zu höchstens einer Zustellung alle fünf Sekunden zusammengefasst. Solange ein Bereich in
einem gemeldeten blockierten Zustand bleibt, alarmiert ein verspäteter Programmhinweis nicht erneut für eine bereits
angekündigte Wartezeit. Ein Hinweis, der vor der ersten Zustellung eintrifft, kann stattdessen seine Nachricht liefern. Die
Mitteilungsberechtigung von macOS ist nötig; für die Zahl im Dock aktiviere in den Mitteilungseinstellungen der App
**Kennzeichen für App-Symbol**. Die Mitteilungszentrale kann Nachrichtentext aufbewahren und auf dem Sperrbildschirm zeigen.
Ein Klick fokussiert den Bereich; Schließen oder Neustarten des Bereichs bricht wartende Programmhinweise ab. Das Verlassen
eines blockierten Abschnitts bricht dessen festen Hinweis ab, während unabhängige Programmnachrichten ihre eigene Lebensdauer
behalten. BEL kann wartenden Programmtext nicht ersetzen und eine angekündigte Wartezeit nicht erneut melden. Die
Sichtbarkeit wird vor dem Absenden erneut geprüft; die Zustellung danach liegt bei macOS.

<a id="programs-using-osc-extensions"></a>

## Programme mit OSC-Erweiterungen

Mit iTerm2s `imgcat picture.png` (oder einem animierten GIF) zeigst du ein eingebettetes Bild an; GIFs zeigen ihr erstes
Bild. Größen in Zellen, Pixeln, Prozent und automatisch werden akzeptiert, das Seitenverhältnis bleibt standardmäßig
erhalten. Bilder scrollen mit dem Text; Verlauf löschen entfernt die im Verlauf. Dateidownloads werden abgelehnt.

Die Shell-Integration von VS Code nutzt dieselben Prompt- und Befehlsaufzeichnungen wie Cortas Hooks. Host- und
Verzeichnismeldungen von iTerm2 sind für entfernte Hosts nur informativ. kitty-Programme können Farben und Zeigerformen
setzen; über Links bleibt der Zeiger eine Hand. Schreiben in die Zwischenablage über OSC 52, iTerm2 Copy oder kittys
reine Textvariante von OSC 5522 erfordert jeweils `allow-clipboard-write = true`; Lesen wird immer abgelehnt.

`printf '\e]1337;RequestAttention=once\a'` lässt das Dock-Symbol hüpfen, wenn Corta nicht aktiv ist. `yes` fordert weiter
Aufmerksamkeit an, bis Corta aktiviert wird, `no` bricht ab, und `fireworks` verhält sich wie `once`. Programme können das
Fenster nicht nach vorn holen. Die [OSC-Entscheidungstabelle](../../CONFORMANCE.md#osc-verdict-table) (Englisch) verzeichnet
jede unterstützte, ignorierte und abgelehnte Familie.
