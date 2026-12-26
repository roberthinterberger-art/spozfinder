# AGENTS.md – Spozfinder

Anleitung für KI-Agenten und Entwickler, die an diesem Projekt arbeiten. Für Nutzer: [README.md](README.md).

## Was das ist

Spozfinder ist ein Dateimanager für macOS (SwiftUI + AppKit, Swift 5.9, macOS 14+). Ein einziges ausführbares Swift-Paket-Ziel, keine externen Abhängigkeiten, kein Xcode-Projekt.

## Befehle

| Zweck | Befehl |
|---|---|
| Schnell prüfen, ob es kompiliert | `swift build` |
| App bauen (Release, signiert, Universal arm64 + x86_64) | `./scripts/build_app.sh` → `build/Spozfinder.app`; anderer Zielordner mit `SPOZ_BUILD_DIR=/pfad` |
| Starten | `open build/Spozfinder.app` |
| Signatur-Zertifikat einmalig anlegen | `./scripts/setup_signing.sh` |
| Finder-Favoriten übernehmen | `./scripts/sync_favorites.sh`, danach App neu starten |
| Icon neu erzeugen | siehe README, Abschnitt „Icon“ |
| Bildschirmfoto der App | `SPOZ_SNAPSHOT=/tmp/bild.png build/Spozfinder.app/Contents/MacOS/Spozfinder` (optional `SPOZ_SNAPSHOT_SELECT=/pfad/datei`, `SPOZ_SNAPSHOT_DELAY=4`), siehe `App/Snapshot.swift` |
| Update-Ablauf testen | Kopie der App außerhalb des Projekts ablegen, in ihrer `Info.plist` die Version senken, mit „Spozfinder Signatur“ neu signieren, dann `CFFIXED_USER_HOME=<leerer Ordner> SPOZ_UPDATE_AUTOINSTALL=1 <Kopie>/Contents/MacOS/Spozfinder` – prüft sofort, lädt und tauscht ohne Rückfrage; Ablauf steht im Protokoll („Spozfinder-Update:“) |

Es gibt keine Tests. Prüfen heißt: `swift build` ohne Fehler, dann die App bauen und die geänderte Funktion von Hand ausprobieren.

## Aufbau

```
Package.swift
Sources/Spozfinder/
  App/          Einstieg (SpozfinderApp.swift), Menüs und Tastenkürzel (AppCommands.swift)
  Core/         AppState (zentrale Stelle für alle Aktionen), TabState/PaneState, FileItem,
                Lesezeichen, Finder-Favoriten, StateCompat (@ViewState)
  UI/           Hauptfenster, Seitenleiste, Pane, Liste, Symbole, Kontextmenü, Hilfe, Einstellungen
  Features/
    FileOps/    Vorgangs-Warteschlange, Zwischenablage, Drop Stack, Drag & Drop
    Inspector/  Inspector, Quick Look, Ordnergrößen, Speicheranalyse, Spaltenansicht
    Search/     Suche, Stapel-Umbenennen, Duplikate
    DevTools/   Git, Terminal (PTY), Vergleich, Texteditor, Befehlspalette
    Bridge/     Adresse spozfinder:// für Bertfinity (zeigen, hochladen mit Rückfrage)
    Remote/     Server-Bereich im Inspector: FTP/FTPS über /usr/bin/curl, SFTP über /usr/bin/sftp
Resources/      AppIcon (wird ins App-Bundle kopiert)
scripts/        build_app.sh, setup_signing.sh, sync_favorites.sh, make_icon.swift
icon/           Vorlage für das Icon
```

## Regeln, die man kennen muss

- **`@ViewState` statt `@State`.** Die Command Line Tools enthalten kein SwiftUI-Makro-Plugin. `@ViewState` ist in `Core/StateCompat.swift` definiert. Kein `@State`, kein `@Observable`-Makro, keine anderen Makros einführen, sonst bricht der Build ohne Xcode.
- **Kein `dropDestination` an `Table`, `TableRow` oder `List` mit Dateien.** SwiftUI stürzt dort beim Darüberziehen ab („Index out of range“ in `validateDrop`). Ablegen nimmt `TableDropCatcher` (`Features/Remote/RemoteDrag.swift`) an, der als Fläche über der Tabelle liegt.
- **Neue Aktionen laufen über `AppState`.** Menü, Kontextmenü, Tastenkürzel und Befehlspalette rufen dieselben Methoden dort auf. Neue Befehle auch in der Befehlspalette anbieten.
- **Oberfläche ist Deutsch.** Alle sichtbaren Texte auf Deutsch, in einfacher Sprache. Neue Funktionen und Tastenkürzel in `UI/HelpView.swift` und in der README-Tabelle ergänzen.
- **Dateien des Nutzers sind heilig.** Löschen nur in den Papierkorb, Dateioperationen über die Vorgangs-Warteschlange (mit Undo und Konflikt-Dialog), nie direkt überschreiben.
- **Finder-Favoriten:** macOS verbietet normal gestarteten Apps, sie zu lesen. Deshalb gibt es die gespeicherte Kopie (`sync_favorites.sh`) oder den Weg über Festplattenvollzugriff. Nicht „reparieren“, indem man Sandbox oder Rechte umgeht.
- **Server-Zugänge (`Features/Remote/`):** Passwörter nur im Schlüsselbund (Dienst „Spozfinder Server“), nie in UserDefaults, Dateien oder Programmargumenten. curl bekommt alles über `-K -` (Standardeingabe), sftp das Passwort über ein Askpass-Skript und eine Umgebungsvariable. Namen mit Zeilenumbrüchen werden abgelehnt (`rejectLineBreaks`), weil sie sonst Befehle einschleusen könnten. Externe Programme immer über `Process` mit Argument-Liste starten, nie über eine Shell.
- **Bertfinity-Anbindung:** „Claude Code in Bertfinity“ öffnet über die Bundle-ID `com.bertfinity.app`; fehlt Bertfinity, startet Claude in Terminal.app. Umgekehrt steuert Bertfinity Spozfinder über die Adresse `spozfinder://` (`Features/Bridge/`, in `build_app.sh` als `CFBundleURLTypes` eingetragen): `reveal?path=…` zeigt Ordner oder Datei, `upload?path=…[&server=…][&dir=…]` öffnet immer erst das Fenster zum Bestätigen. Diese Adresse kann jede App und jede Webseite aufrufen. Darum nie direkt hochladen, löschen oder Zugangsdaten herausgeben, sondern immer erst nachfragen. Lesen für Claude läuft getrennt über die Kommandozeile `Spozfinder --server list|ls|get` (`Features/Remote/RemoteCLI.swift`): nur Server mit `claudeMayRead`, jeder `ls`/`get` mit Touch ID (LAContext), Sperrliste `blockedReason` für Dateien mit Zugangsdaten, Ordner werden Datei für Datei geladen (damit Gesperrtes draußen bleibt). Kein Schreiben über diesen Weg einbauen.
- **Updates (`Features/Update/`):** Fragt `api.github.com/repos/roberthinterberger-art/spozfinder/releases/latest` (abschaltbar, `checkForUpdates`). Selbst austauschen nur, wenn die geladene App die Designated Requirement der laufenden erfüllt (gleiches Zertifikat), alte App in den Papierkorb. Diese Prüfung nie entfernen oder lockern. Ausnahme von der Shell-Regel: der Neustart wartet per `/bin/sh -c` mit festem Befehlstext, Prozessnummer und Pfad nur als `$1`/`$2`. Selbst gebaute Apps (Package.swift zwei Ebenen über der App) tauschen sich nicht aus. **Releases:** Tag `vX.Y`, Anhang muss `Spozfinder.zip` heißen (darin `Spozfinder/Spozfinder.app`, mit `build_app.sh` gebaut und mit „Spozfinder Signatur“ signiert), Version in `build_app.sh` vorher hochzählen. Release-Apps mit `SPOZ_BUILD_DIR` außerhalb von `build/` bauen: Robert startet Spozfinder aus `build/Spozfinder.app`, das Skript würde seine laufende App ersetzen. Der Build ist Universal (`--arch arm64 --arch x86_64`, geht mit den Command Line Tools ohne Xcode); `arch -x86_64` startet die Intel-Hälfte unter Rosetta zum Testen.
- **Signatur:** Das Zertifikat heißt „Spozfinder Signatur“ und wird auch von Spozfont benutzt. Nicht umbenennen, sonst verlieren beide Apps ihre macOS-Erlaubnisse.

## Bildschirmfotos für README und Releases

Die App fotografiert ihr eigenes Fenster (`App/Snapshot.swift`), dafür braucht es keine Erlaubnis zur Bildschirmaufnahme. Im Foto-Modus zeigt die Seitenleiste nur das Startvolume.
Keine echten Nutzerordner fotografieren: einen Beispielordner wie `/Users/Shared/Beispiel` anlegen, die App mit eigener Bundle-ID starten (sonst erscheinen echte Favoriten und Lesezeichen) und `HOME` sowie `CFFIXED_USER_HOME` auf den Beispielordner setzen. Keine Ordner unter `/tmp` benutzen (Verweis auf `/private/tmp`, dann greift die Auswahl nicht, und der Pfad verrät den Benutzernamen). Quick-Look-Vorschauen bleiben auf solchen Fotos leer, also keine Datei auswählen, deren Vorschau man zeigen will.

## Nicht einchecken

`.build/`, `build/`, `.swiftpm/`, `*.iconset/` (stehen in `.gitignore`).

## Verwandte Projekte

- Spozfont (Schriftverwaltung), gleicher Aufbau und gleiche Signatur: `../Spozfont`
