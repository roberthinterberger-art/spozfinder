# Spozfinder 🐦

Ein Dateimanager für macOS. Native SwiftUI/AppKit-App, macOS 14+.

![Spozfinder mit zwei Fensterhälften, Git-Markierungen und Inspector](docs/bildschirmfoto.png)

## Herunterladen

Die fertige App gibt es unter [Releases](https://github.com/roberthinterberger-art/spozfinder/releases): `Spozfinder.zip` laden, entpacken, `Spozfinder.app` in den Ordner „Programme“ ziehen.

Spozfinder ist nicht bei Apple beglaubigt. Beim ersten Start blockiert macOS deshalb die App. Dann: *Systemeinstellungen › Datenschutz & Sicherheit* › ganz unten **Dennoch öffnen**. Das ist nur einmal nötig.

Voraussetzung: macOS 14 (Sonoma) oder neuer. Ab Version 1.4 läuft Spozfinder auf Macs mit Apple-Chip und mit Intel-Prozessor (Universal-App).

## Selbst bauen

```bash
./scripts/build_app.sh          # erzeugt build/Spozfinder.app (Apple-Chip + Intel)
open build/Spozfinder.app       # oder nach /Programme ziehen
```

Es werden nur die Command Line Tools gebraucht, kein Xcode.
Hinweis: Die CLT enthalten kein SwiftUI-Makro-Plugin. Deshalb steht im Code **`@ViewState`** statt `@State` (siehe `Core/StateCompat.swift`).

**Icon:** Die Vorlage liegt in `icon/spozfinder.png`. Nach einer Änderung neu erzeugen:
```bash
swift scripts/make_icon.swift icon/spozfinder.png /tmp/AppIcon.iconset Resources/AppIcon.png
iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
```
Das Skript macht den weißen Hintergrund transparent und setzt das Icon ins macOS-Raster.

## Finder-Favoriten übernehmen

macOS verbietet einer normal gestarteten App, die Finder-Favoriten zu lesen. Spozfinder nutzt daher eine gespeicherte Kopie. Nach Änderungen im Finder:
```bash
./scripts/sync_favorites.sh      # danach Spozfinder neu starten
```
Alternativ: Spozfinder den *Festplattenvollzugriff* erlauben und in den Einstellungen „Finder-Favoriten direkt lesen“ einschalten, dann wird automatisch abgeglichen.

## Signatur

Einmalig `./scripts/setup_signing.sh` ausführen. Es legt das Zertifikat „Spozfinder Signatur“ im Schlüsselbund an. `build_app.sh` signiert damit, sodass macOS-Erlaubnisse auch nach neuem Bauen gültig bleiben.

## Funktionen

| Bereich | Was es kann |
|---|---|
| Browser | Zwei Fensterhälften, Tabs, Liste/Symbole/Spalten, Pfadleiste (klick-, zieh- und editierbar), Verlauf, Filter, unsichtbare Dateien, Ordner zuerst, Auto-Refresh |
| Seitenleiste | Favoriten, AirDrop, Lesezeichen (Ordner hineinziehen), Geräte mit Auswerfen, zuletzt besucht |
| AirDrop | Rechtsklick „Mit AirDrop senden …“ oder Dateien auf „AirDrop“ in der Seitenleiste ziehen; Klick darauf öffnet das AirDrop-Fenster des Finders |
| Dateioperationen | Kopieren/Bewegen im Hintergrund mit Fortschritt, Konflikt-Dialog, Undo, Duplizieren, ZIP packen/entpacken, Drag & Drop, ⌘C/⌘X/⌘V |
| Drop Stack | Ablage zum Sammeln von Dateien, danach gesammelt kopieren/bewegen |
| Inspector | Quick-Look-Vorschau, Infos, Rechte (rwx), Tags, EXIF/Medien/PDF-Infos, MD5/SHA-Prüfsummen |
| Quick Look | Leertaste |
| Speicheranalyse | Treemap + Liste, hineinzoomen, löschen |
| Suche | Name (Wildcard/Regex), Inhalt, Spotlight, Filter |
| Stapel-Umbenennen | Verkettbare Regeln mit Live-Vorschau und Konfliktprüfung |
| Duplikate | Größe → Teil-Hash → SHA-256, automatisch markieren |
| Vergleichen | Ordner-Sync und Text-Diff nebeneinander |
| Server | FTP, FTPS und SFTP im Inspector: hoch- und herunterladen (auch per Ziehen in beide Richtungen, ohne .DS_Store), Passwörter im Schlüsselbund, Freigabe per Mac-Passwort/Touch ID |
| Terminal | Echtes eingebettetes Terminal (PTY), synchron zum Ordner |
| Claude Code | Rechtsklick „Claude Code in Bertfinity“; ohne Bertfinity startet Claude in Terminal.app |
| Bertfinity | Bertfinity kann Ordner und Dateien in Spozfinder zeigen und Hochladen auf einen Server anstoßen (Spozfinder fragt immer nach, Passwörter bleiben hier). Wenn du es beim Server erlaubst, darf Claude dort auch lesen, jedes Mal mit Touch ID |
| Git | Branch, ahead/behind, Datei-Status-Badges |
| Texteditor | Zeilennummern, Suchen, Encoding-Erkennung |
| Befehlspalette | ⌘K: unscharfe Suche über alle Befehle, Pfade, Dateien |
| Updates | Sieht einmal am Tag auf GitHub nach (abschaltbar) und tauscht sich auf Wunsch selbst aus, nur wenn die neue Version mit demselben Zertifikat signiert ist |
| Hilfe & Über | ⌘? öffnet die Hilfe mit allen Funktionen und Tastenkürzeln; „Über Spozfinder“ im App-Menü (Angaben in `UI/AboutView.swift` → `AppInfo`) |

## Wichtige Tastenkürzel

⌘K Befehlspalette · ⌘T Tab · ⌥Tab Seite wechseln · F5/F6 in anderes Fenster kopieren/bewegen ·
⌘1/2/3 Ansicht · ⇧⌘. Unsichtbare · ⇧⌘G Gehe zu · ⌘↑ Hoch · ⌘↓ Öffnen · ↩ Umbenennen ·
⌘⌫ Papierkorb · ⌘D Duplizieren · ⌘F Suchen · ⌘J Terminal · ⌥⌘S Drop Stack · ⌥⌘I Inspector · Leertaste Quick Look

## Aufbau

```
Sources/Spozfinder/
  App/        Einstieg + Menüs
  Core/       AppState (alle Aktionen), TabState/PaneState, FileItem, Lesezeichen
  UI/         Hauptfenster, Seitenleiste, Pane, Liste, Symbole, Kontextmenü
  Features/
    FileOps/    Vorgangs-Warteschlange, Zwischenablage, Drop Stack
    Inspector/  Inspector, Quick Look, Ordnergrößen, Speicheranalyse, Spaltenansicht
    Search/     Suche, Stapel-Umbenennen, Duplikate
    DevTools/   Git, Terminal, Vergleich, Editor, Befehlspalette
    Bridge/     Adresse spozfinder:// für Bertfinity
    Remote/     Server-Bereich (FTP/FTPS über curl, SFTP über sftp)
```

## Verwandte Projekte

Spozfont (Schriftverwaltung) lag früher als zweites Programm in diesem Paket und ist seit Dezember 2026 ein eigenes Projekt: `../Spozfont`.

Für Agenten und Entwickler: siehe [AGENTS.md](AGENTS.md).

## Mit Claude Code nachbauen

Auf einem anderen Mac mit Claude Code reicht:

> Hol dir https://github.com/roberthinterberger-art/spozfinder, lies AGENTS.md und bau die App.

Voraussetzung: macOS 14 oder neuer und die Command Line Tools (`xcode-select --install`).

## Datenschutz

Spozfinder sammelt keine Daten: keine Statistik, keine Konten, keine Werbung.
Einmal am Tag fragt Spozfinder bei GitHub nach, ob es eine neue Version gibt. Dabei wird nur die Versionsnummer abgerufen, nichts über dich oder deine Dateien übertragen. Wie bei jedem Abruf einer Webseite sieht GitHub dabei deine IP-Adresse (siehe [GitHub-Datenschutzerklärung](https://docs.github.com/de/site-policy/privacy-policies/github-general-privacy-statement)). Abschalten: *Einstellungen › Updates*. Eine neue Version wird nur geladen, wenn du *Jetzt aktualisieren* klickst.
Alle anderen Netzwerkverbindungen entstehen nur, wenn du selbst eine aufbaust: zu einem Server im Bereich „Server“ (FTP/SFTP) oder über Git und das Terminal.

Was Spozfinder auf deinem Mac speichert:
- Einstellungen, Lesezeichen und zuletzt besuchte Ordner in den macOS-Einstellungen der App (`local.spozfinder.app`)
- Server-Zugänge in den Einstellungen, die **Passwörter nur im macOS-Schlüsselbund**
- ein kleines Hilfsskript für SFTP in `~/Library/Application Support/Spozfinder/`

## Wie es entstanden ist

Spozfinder wurde von Robert Hinterberger mit [Claude Code](https://claude.com/claude-code) entwickelt, einem KI-Werkzeug von Anthropic. Ideen, Gestaltung und Tests kommen von Robert, große Teile des Codes von Claude. Die Datei [AGENTS.md](AGENTS.md) erklärt KI-Agenten, wie das Projekt aufgebaut ist.

## Lizenz und Haftung


Spozfinder ist kostenlos und bleibt es. Jeder darf es nutzen, auch beruflich und in Firmen, und für sich anpassen. Nicht erlaubt ist, Spozfinder oder eine umgebaute Fassung als eigenes, konkurrierendes Produkt anzubieten, zu verkaufen oder unter anderem Namen zu verbreiten. Rechtlich gilt die [PolyForm Shield License 1.0.0](LICENSE); früher veröffentlichte Versionen bleiben unter MIT. Name und App-Symbol sind gesondert geschützt. Es ist ein kostenloses Hobbyprojekt ohne Gewähr: Spozfinder arbeitet mit deinen echten Dateien, also mach Sicherungen (z. B. Time Machine). 

Finder, macOS und AirDrop sind Marken von Apple. Spozfinder ist ein unabhängiges Projekt und steht in keiner Verbindung zu Apple.

Das App-Icon wurde mit ChatGPT erzeugt.
