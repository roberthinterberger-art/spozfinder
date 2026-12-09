import SwiftUI

// MARK: - Datenmodell

struct HelpShortcut: Hashable {
    let keys: String
    let action: String
}

enum HelpBlock: Hashable {
    case text(String)              // Markdown erlaubt (**fett**, `code`)
    case heading(String)
    case bullets([String])
    case shortcuts([HelpShortcut])
    case tip(String)
}

struct HelpTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let blocks: [HelpBlock]

    /// Volltext für die Suche
    var searchText: String {
        var parts = [title]
        for b in blocks {
            switch b {
            case .text(let s), .heading(let s), .tip(let s): parts.append(s)
            case .bullets(let l): parts += l
            case .shortcuts(let l): parts += l.flatMap { [$0.keys, $0.action] }
            }
        }
        return parts.joined(separator: " ")
    }
}

// MARK: - Fenster

struct HelpView: View {
    @AppStorage("helpTopic") private var selection = "start"
    @ViewState private var query = ""

    private var topics: [HelpTopic] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return HelpContent.topics }
        return HelpContent.topics.filter { $0.searchText.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(selection) }, set: { selection = $0 ?? "start" })) {
                ForEach(HelpContent.groups, id: \.0) { group, ids in
                    let items = topics.filter { ids.contains($0.id) }
                    if !items.isEmpty {
                        Section(group) {
                            ForEach(items) { t in
                                Label(t.title, systemImage: t.icon).tag(t.id)
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
            .searchable(text: $query, placement: .sidebar, prompt: "Hilfe durchsuchen")
        } detail: {
            if let topic = HelpContent.topics.first(where: { $0.id == selection }) {
                HelpTopicView(topic: topic, highlight: query)
                    .id(topic.id)
            } else {
                ContentUnavailableView("Thema wählen", systemImage: "questionmark.circle")
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
}

struct HelpTopicView: View {
    let topic: HelpTopic
    var highlight: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(topic.title, systemImage: topic.icon)
                    .font(.largeTitle.bold())
                    .padding(.bottom, 4)
                ForEach(Array(topic.blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func blockView(_ block: HelpBlock) -> some View {
        switch block {
        case .text(let s):
            Text(md(s)).fixedSize(horizontal: false, vertical: true)
        case .heading(let s):
            Text(s).font(.title3.bold()).padding(.top, 8)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(md(item)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .shortcuts(let list):
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(list, id: \.self) { s in
                    GridRow {
                        Text(s.keys)
                            .font(.system(.callout, design: .rounded).weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.quaternary, in: .rect(cornerRadius: 5))
                            .gridColumnAlignment(.trailing)
                        Text(s.action)
                    }
                }
            }
        case .tip(let s):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                Text(md(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.yellow.opacity(0.10), in: .rect(cornerRadius: 8))
        }
    }

    private func md(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: - Inhalte

enum HelpContent {
    static let groups: [(String, [String])] = [
        ("Grundlagen", ["start", "window", "views", "navigation", "sidebar"]),
        ("Dateien", ["files", "copymove", "dropstack", "tags", "undo"]),
        ("Informationen", ["inspector", "quicklook", "diskusage"]),
        ("Werkzeuge", ["search", "rename", "duplicates", "compare", "remote", "terminal", "claude", "git", "editor", "palette"]),
        ("Referenz", ["shortcuts", "settings", "troubleshooting"]),
    ]

    static let topics: [HelpTopic] = [
        HelpTopic(id: "start", title: "Willkommen", icon: "hand.wave", blocks: [
            .text("**Spozfinder** ist ein Dateimanager für macOS, der den Finder ergänzt – mit zwei Fenstern nebeneinander, Tabs, einem integrierten Terminal und vielen Profi-Werkzeugen."),
            .heading("Das Wichtigste in Kürze"),
            .bullets([
                "**Zwei Fensterhälften:** links und rechts je ein Ordner – ideal zum Kopieren und Bewegen.",
                "**Tabs** in jeder Hälfte, wie im Browser.",
                "**Drei Ansichten:** Liste, Symbole, Spalten.",
                "**Drop Stack:** Dateien sammeln und gesammelt ablegen.",
                "**Inspector** rechts: Vorschau, Infos, Rechte, Tags, Prüfsummen.",
                "**Werkzeuge:** Suche, Stapel-Umbenennen, Duplikate, Speicheranalyse, Vergleichen, Texteditor.",
                "**Für Entwickler:** echtes Terminal und Git-Status direkt an den Dateien.",
                "**Befehlspalette (⌘K):** jede Funktion per Tastatur finden.",
            ]),
            .tip("Drück **⌘K** und tipp los – so findest du jede Funktion, ohne die Menüs zu kennen."),
        ]),

        HelpTopic(id: "window", title: "Fenster & Tabs", icon: "rectangle.split.2x1", blocks: [
            .heading("Zwei Fensterhälften"),
            .text("Spozfinder zeigt zwei Ordner nebeneinander. Die **aktive** Hälfte hat oben einen blauen Strich – alle Befehle wirken auf sie."),
            .bullets([
                "Zweite Hälfte ein/aus: **⇧⌘U** oder Symbol in der Symbolleiste.",
                "Aktive Hälfte wechseln: **⌥Tab** oder einfach hineinklicken.",
                "Seiten tauschen: Menü *Darstellung → Seiten tauschen*.",
                "Andere Hälfte auf denselben Ordner: **⌥⌘=**.",
            ]),
            .heading("Tabs"),
            .bullets([
                "Neuer Tab: **⌘T** oder **+** in der Tab-Leiste.",
                "Tab schließen: **⌥⌘W** oder das **×** am Tab.",
                "Ordner in neuem Tab: Rechtsklick → *In neuem Tab öffnen*.",
                "Dateien auf einen Tab ziehen legt sie in dessen Ordner ab.",
            ]),
            .heading("Unteres Panel"),
            .text("Unten lassen sich **Terminal** (⌘J), **Drop Stack** (⌥⌘S) und **Vorgänge** einblenden. Die Größe änderst du am Trennstrich."),
            .tip("Spozfinder merkt sich beim Beenden, welche Ordner links und rechts offen waren."),
        ]),

        HelpTopic(id: "views", title: "Ansichten", icon: "square.grid.2x2", blocks: [
            .bullets([
                "**Liste (⌘1):** Spalten für Name, Änderungsdatum, Größe, Art, Erstellt. Klick auf den Spaltenkopf sortiert.",
                "**Symbole (⌘2):** große Vorschaubilder; Größe mit dem Schieberegler unten.",
                "**Spalten (⌘3):** wie im Finder – jeder Ordner öffnet rechts eine neue Spalte, Dateien zeigen eine Vorschau.",
            ]),
            .heading("Anzeige-Optionen"),
            .bullets([
                "**Unsichtbare Dateien** ein/aus: **⇧⌘.**",
                "**Ordner zuerst** sortieren: Rechtsklick auf freie Fläche.",
                "**Filtern:** Suchfeld oben rechts filtert den aktuellen Ordner sofort.",
                "**Ordnergrößen** in der Liste: in den Einstellungen aktivieren.",
            ]),
            .text("Ausgeschnittene und unsichtbare Dateien werden halb transparent dargestellt. Farbige Punkte zeigen Finder-Tags, ein Buchstabe rechts den Git-Status."),
        ]),

        HelpTopic(id: "navigation", title: "Navigation", icon: "arrow.triangle.turn.up.right.circle", blocks: [
            .bullets([
                "**Doppelklick** öffnet Ordner und Dateien.",
                "**Zurück / Vorwärts:** ⌘[ und ⌘] – jeder Tab hat seinen eigenen Verlauf.",
                "**Übergeordneter Ordner:** ⌘↑ (der vorige Ordner bleibt markiert).",
                "**Öffnen:** ⌘↓",
                "**Gehe zu Ordner:** ⇧⌘G – Pfad eintippen, `~` wird unterstützt.",
            ]),
            .heading("Pfadleiste"),
            .text("Unter den Tabs steht der Pfad als klickbare Brotkrumen. **Doppelklick** oder der Stift rechts macht daraus ein Eingabefeld. Dateien kannst du direkt auf einen Pfadteil ziehen, und jeden Ordner der Pfadleiste kannst du auch wegziehen, z. B. ins Terminal oder in eine andere App."),
            .heading("Schnellzugriff"),
            .shortcuts([
                HelpShortcut(keys: "⇧⌘H", action: "Benutzerordner"),
                HelpShortcut(keys: "⇧⌘D", action: "Schreibtisch"),
                HelpShortcut(keys: "⌥⌘L", action: "Downloads"),
                HelpShortcut(keys: "⇧⌘A", action: "Programme"),
            ]),
        ]),

        HelpTopic(id: "sidebar", title: "Seitenleiste & Favoriten", icon: "sidebar.left", blocks: [
            .bullets([
                "**Favoriten:** dieselben wie in deiner Finder-Seitenleiste, in gleicher Reihenfolge (siehe unten: *Favoriten abgleichen*).",
                "**Orte:** AirDrop, iCloud Drive und Papierkorb. Klick auf *AirDrop* öffnet das AirDrop-Fenster des Finders (Geräte in der Nähe, wer dich sehen darf). Dateien auf *AirDrop* ziehen sendet sie.",
                "**Lesezeichen:** eigene Lesezeichen von Spozfinder – Ordner einfach hineinziehen. Reihenfolge per Ziehen ändern, Rechtsklick → Entfernen.",
                "**Geräte:** interne und externe Laufwerke, mit Auswerfen-Knopf.",
                "**Zuletzt besucht:** die letzten Ordner.",
            ]),
            .text("Dateien auf einen Eintrag der Seitenleiste ziehen legt sie dort ab. Rechtsklick bietet *In neuem Tab* und *Im anderen Fenster öffnen*."),
            .heading("Favoriten abgleichen"),
            .text("Aus Datenschutzgründen darf eine normal gestartete App die Finder-Favoriten nicht lesen. Spozfinder verwendet deshalb eine gespeicherte Kopie. Nach Änderungen im Finder im **Terminal** ausführen:"),
            .text("`/Applications/Spozfinder.app/Contents/MacOS/Spozfinder --sync-favorites`"),
            .text("(bzw. den Pfad, unter dem Spozfinder liegt) – danach Spozfinder neu starten."),
            .tip("Alternativ Spozfinder unter *Systemeinstellungen → Datenschutz & Sicherheit → Festplattenvollzugriff* erlauben – und unter *Einstellungen (⌘,) → Finder-Favoriten direkt lesen* einschalten – dann werden Änderungen automatisch übernommen."),
        ]),

        HelpTopic(id: "files", title: "Dateien bearbeiten", icon: "doc.badge.gearshape", blocks: [
            .shortcuts([
                HelpShortcut(keys: "⇧⌘N", action: "Neuer Ordner"),
                HelpShortcut(keys: "⌥⌘N", action: "Neue (leere) Datei"),
                HelpShortcut(keys: "↩", action: "Umbenennen direkt in der Zeile (eine Datei)"),
                HelpShortcut(keys: "Klick … Klick", action: "Ausgewählten Namen nochmal anklicken, kurz warten → umbenennen (Esc bricht ab)"),
                HelpShortcut(keys: "⇧⌘↩", action: "Umbenennen – bei mehreren: Stapel-Umbenennen"),
                HelpShortcut(keys: "⌘D", action: "Duplizieren („Name Kopie“)"),
                HelpShortcut(keys: "⌘⌫", action: "In den Papierkorb"),
            ]),
            .heading("Kontextmenü (Rechtsklick)"),
            .bullets([
                "**Öffnen mit** – alle passenden Programme.",
                "**Im Texteditor bearbeiten** – Textdateien direkt in Spozfinder.",
                "**Komprimieren** (ZIP) und **Entpacken** (zip, tar, gz, bz2, xz).",
                "**Pfad kopieren**, **Im Finder zeigen**, **Terminal hier öffnen**.",
                "**Claude Code in Bertfinity** – öffnet den Ordner in Bertfinity und startet dort Claude; bei einer Datei wird ihr Ordner geöffnet und die Datei als @Verweis eingefügt.",
                "**Zum Drop Stack hinzufügen**, **Tags**, **Vergleichen** (bei zwei Objekten).",
                "**Mit AirDrop senden** – öffnet das AirDrop-Fenster von macOS, dort das Gerät auswählen.",
            ]),
            .text("Rechtsklick auf eine freie Fläche bietet: Neuer Ordner, Neue Datei, Einsetzen, Hier suchen, Speicherplatz-Analyse und mehr."),
        ]),

        HelpTopic(id: "copymove", title: "Kopieren & Bewegen", icon: "doc.on.doc", blocks: [
            .heading("Zwischen den Fensterhälften"),
            .shortcuts([
                HelpShortcut(keys: "F5", action: "Auswahl in die andere Hälfte kopieren"),
                HelpShortcut(keys: "F6", action: "Auswahl in die andere Hälfte bewegen"),
            ]),
            .heading("Zwischenablage"),
            .shortcuts([
                HelpShortcut(keys: "⌘C", action: "Kopieren"),
                HelpShortcut(keys: "⌘X", action: "Ausschneiden (Dateien werden halb transparent)"),
                HelpShortcut(keys: "⌘V", action: "Einsetzen – nach ⌘X wird bewegt, sonst kopiert"),
            ]),
            .text("Die Zwischenablage ist mit dem Finder kompatibel: In Spozfinder kopieren, im Finder einsetzen – und umgekehrt."),
            .heading("Ziehen & Ablegen"),
            .bullets([
                "Auf **demselben Laufwerk** wird **bewegt**, auf ein anderes Laufwerk **kopiert**.",
                "Mit gedrückter **⌥-Taste** wird immer kopiert.",
                "Ablegen auf einen Ordner, einen Tab, die Pfadleiste oder die Seitenleiste.",
            ]),
            .heading("Konflikte"),
            .text("Gibt es am Ziel schon eine Datei gleichen Namens, fragt Spozfinder: **Ersetzen**, **Beide behalten** („Name 2“), **Überspringen** oder **Abbrechen** – auf Wunsch *für alle*. Beim Ersetzen landet die alte Datei im Papierkorb."),
            .heading("Vorgänge"),
            .text("Alle Vorgänge laufen im Hintergrund. Im Panel **Vorgänge** siehst du Fortschritt, Geschwindigkeit und Restzeit und kannst abbrechen."),
        ]),

        HelpTopic(id: "dropstack", title: "Drop Stack", icon: "tray.full", blocks: [
            .text("Der Drop Stack ist eine **Ablage zum Sammeln**: Dateien aus verschiedenen Ordnern hineinlegen, dann zum Ziel navigieren und alle auf einmal kopieren oder bewegen."),
            .bullets([
                "Einblenden: **⌥⌘S** oder das Ablage-Symbol in der Symbolleiste.",
                "Hinzufügen: Dateien hineinziehen oder Rechtsklick → *Zum Drop Stack hinzufügen*.",
                "**Alle hierher kopieren / bewegen** legt alles im aktiven Ordner ab.",
                "Dateien lassen sich auch wieder **herausziehen** – in Spozfinder, den Finder oder jede App.",
                "Der Inhalt bleibt nach einem Neustart erhalten.",
            ]),
        ]),

        HelpTopic(id: "tags", title: "Tags", icon: "tag", blocks: [
            .text("Spozfinder verwendet die **Finder-Tags** (Rot, Orange, Gelb, Grün, Blau, Lila, Grau). Sie sind mit dem Finder identisch."),
            .bullets([
                "Setzen/Entfernen: Rechtsklick → *Tags* oder im Inspector.",
                "Tags erscheinen als farbige Punkte neben dem Dateinamen.",
            ]),
        ]),

        HelpTopic(id: "undo", title: "Rückgängig", icon: "arrow.uturn.backward", blocks: [
            .text("Die meisten Dateiaktionen lassen sich widerrufen – über den Knopf **Rückgängig** im Panel *Vorgänge* oder die Befehlspalette (*Letzten Vorgang widerrufen*)."),
            .bullets([
                "Umbenennen, Bewegen, Papierkorb (die Datei wird zurückgeholt)",
                "Kopieren, Duplizieren, Neuer Ordner/Datei, Komprimieren, Entpacken (das Ergebnis wandert in den Papierkorb)",
            ]),
            .tip("Beim *Ersetzen* überschriebene Dateien liegen im Papierkorb und lassen sich von dort wiederherstellen."),
        ]),

        HelpTopic(id: "inspector", title: "Inspector", icon: "info.circle", blocks: [
            .text("Die rechte Seitenleiste (**⌥⌘I**) zeigt Details zur Auswahl – oder zum aktuellen Ordner, wenn nichts ausgewählt ist."),
            .bullets([
                "**Vorschau** mit Quick Look (ein-/ausklappbar).",
                "**Allgemein:** Art, Größe (auch von Ordnern), Daten, Pfad, Standard-Programm.",
                "**Rechte:** Besitzer, Gruppe und Lesen/Schreiben/Ausführen per Häkchen ändern.",
                "**Tags** an- und abschalten.",
                "**Medien:** Bildgröße, Kamera und Belichtung (EXIF), GPS; Dauer und Codecs bei Audio/Video; Seitenzahl bei PDFs; Zeilen/Wörter bei Text.",
                "**Prüfsummen:** MD5, SHA-1, SHA-256 auf Knopfdruck.",
                "Bei **Mehrfachauswahl:** Anzahl, Gesamtgröße, Arten.",
                "Darunter der Bereich **Server** für FTP und SFTP (siehe *Server*).",
            ]),
        ]),

        HelpTopic(id: "quicklook", title: "Quick Look", icon: "eye", blocks: [
            .bullets([
                "**Leertaste** (oder ⌘Y) öffnet die Vorschau der Auswahl, nochmal Leertaste schließt sie.",
                "Mit den **Pfeiltasten** blätterst du durch mehrere ausgewählte Dateien.",
                "Ist Quick Look offen, folgt es automatisch der Auswahl.",
            ]),
        ]),

        HelpTopic(id: "diskusage", title: "Speicherplatz-Analyse", icon: "chart.pie", blocks: [
            .text("Zeigt, **was wie viel Platz belegt** (⌥⌘U, oder Rechtsklick auf einen Ordner)."),
            .bullets([
                "**Treemap** links: je größer die Fläche, desto größer die Datei/der Ordner; Farben nach Dateityp.",
                "**Liste** rechts: nach Größe sortiert, mit Balken und Prozent.",
                "**Klick auf einen Ordner** zoomt hinein, die Brotkrumen oben führen zurück.",
                "Aktionen: Im Finder zeigen, In Spozfinder öffnen, In den Papierkorb.",
            ]),
        ]),

        HelpTopic(id: "search", title: "Suche", icon: "magnifyingglass", blocks: [
            .text("**⌘F** öffnet die Suche im aktuellen Ordner. Für einen schnellen Filter des aktuellen Ordners reicht das Suchfeld oben rechts."),
            .heading("Suchmodi"),
            .bullets([
                "**Name:** enthält, Platzhalter (`*.pdf`, `Rechnung_??`) oder regulärer Ausdruck.",
                "**Inhalt:** sucht Text in Dateien und zeigt die gefundene Zeile.",
                "**Spotlight:** die schnelle Systemsuche, auch für Inhalte.",
            ]),
            .heading("Filter"),
            .text("Art (Ordner, Bilder, Videos, Audio, Dokumente, Code, Archive), Größe, Änderungsdatum, unsichtbare Dateien, Pakete, maximale Tiefe."),
            .text("**Doppelklick** auf einen Treffer zeigt ihn in Spozfinder. Rechtsklick bietet Öffnen, Im Finder zeigen, Pfad kopieren, Drop Stack, Papierkorb."),
        ]),

        HelpTopic(id: "rename", title: "Stapel-Umbenennen", icon: "character.cursor.ibeam", blocks: [
            .text("Viele Dateien auf einmal umbenennen (**⌥⌘R**). Ohne Auswahl werden alle Dateien des Ordners genommen."),
            .heading("Regeln (beliebig kombinierbar)"),
            .bullets([
                "**Ersetzen** – Text oder regulärer Ausdruck",
                "**Text einfügen** – vorne, hinten oder an Position",
                "**Nummerieren** – Start, Schritt, führende Nullen",
                "**Datum einfügen** – Änderungs- oder Erstelldatum",
                "**Groß-/Kleinschreibung**",
                "**Zeichen entfernen**",
                "**Erweiterung ändern/entfernen**",
                "**Leerzeichen** trimmen oder ersetzen",
            ]),
            .text("Die **Vorschau** zeigt Alt → Neu. Probleme (doppelte Namen, vorhandene Dateien, ungültige Zeichen) werden **rot** markiert – dann ist Umbenennen gesperrt. Mit *Erweiterung schützen* bleibt `.jpg` usw. unangetastet."),
        ]),

        HelpTopic(id: "duplicates", title: "Duplikate finden", icon: "doc.on.doc.fill", blocks: [
            .text("Findet **inhaltlich identische Dateien** – unabhängig vom Namen."),
            .bullets([
                "Prüfung in drei Stufen: Größe → Anfang der Datei → vollständige Prüfsumme (SHA-256). Dadurch sicher und schnell.",
                "Ergebnis nach **verschwendetem Platz** sortiert.",
                "**Automatisch markieren:** behält die älteste, neueste oder die mit dem kürzesten Pfad.",
                "Pro Gruppe bleibt **immer mindestens eine Datei** erhalten.",
                "Markierte wandern in den **Papierkorb** (nicht endgültig gelöscht).",
            ]),
        ]),

        HelpTopic(id: "compare", title: "Vergleichen", icon: "rectangle.split.2x1", blocks: [
            .text("**⌥⇧⌘C** vergleicht: zwei ausgewählte Objekte, die Auswahl links und rechts – oder die beiden Ordner der Fensterhälften."),
            .heading("Ordner"),
            .bullets([
                "Kategorien: **nur links**, **nur rechts**, **unterschiedlich**, **gleich**.",
                "Pfeile **→ / ←** kopieren einzelne Dateien auf die andere Seite.",
                "**Alle neueren synchronisieren** bringt beide Seiten auf den neuesten Stand.",
                "Optional Inhaltsvergleich per Prüfsumme.",
            ]),
            .heading("Dateien"),
            .text("Textdateien werden **nebeneinander** mit farbig markierten Unterschieden angezeigt (⌥⌘↑/↓ springt zum nächsten Unterschied). Andere Dateien werden per Prüfsumme als *identisch* oder *verschieden* erkannt."),
        ]),

        HelpTopic(id: "remote", title: "Server (FTP/SFTP)", icon: "server.rack", blocks: [
            .text("Unten im Inspector (**⌥⌘I**) liegt der Bereich **Server**. Damit lädst du Dateien auf deine Webseite oder einen anderen Server und holst sie wieder herunter – ohne eigenes FTP-Programm."),
            .heading("Server anlegen"),
            .bullets([
                "**+** bzw. **Server hinzufügen …**: Name, Protokoll (**FTP**, **FTP mit TLS (FTPS)** oder **SFTP (SSH)**), Server, Port, Benutzer, Passwort und optional einen Startordner eintragen.",
                "Das Passwort liegt im **macOS-Schlüsselbund**, nicht in Spozfinder. Bei SFTP ohne Passwort wird dein SSH-Schlüssel benutzt.",
                "**Zertifikat nicht prüfen** (nur FTPS) nur einschalten, wenn der Webhoster es verlangt.",
            ]),
            .heading("Arbeiten"),
            .bullets([
                "**Verbinden**, dann mit Doppelklick durch die Ordner gehen.",
                "**Hochladen:** links Dateien auswählen und auf *Hochladen* klicken – oder Dateien auf die Server-Liste ziehen. Legst du sie direkt auf einen Server-Ordner, landen sie darin.",
                "**Laden:** Server-Dateien auswählen und in den gerade aktiven Ordner laden – oder sie nach links in einen Ordner ziehen.",
                "Mac-Hilfsdateien wie *.DS_Store* und der Projektstand von Bertfinity (*.bertfinity*) werden nicht mit hochgeladen.",
                "**Claude darf lesen:** Schaltest du das beim Server ein, kann Claude in Bertfinity dort Ordner ansehen und Dateien herunterladen – nie hochladen oder löschen. Jedes Mal fragt macOS nach Touch ID oder dem Mac-Passwort. Dateien mit Zugangsdaten (z. B. *wp-config.php*, *.env*, Schlüssel) bleiben gesperrt.",
                "Rechtsklick: *Umbenennen*, *Neuer Ordner*, *Adresse kopieren*, *Löschen*. Achtung: Auf dem Server gibt es **keinen Papierkorb**.",
            ]),
            .heading("Schutz"),
            .bullets([
                "Bevor gespeicherte Server geöffnet oder bearbeitet werden, fragt macOS nach deinem **Mac-Passwort oder Touch ID**.",
                "**Aus Bertfinity hochladen:** Bertfinity (oder Claude darin) kann Dateien schicken. Dann erscheint das Fenster *Auf Server hochladen*: Server und Zielordner wählen, *Weiter*, prüfen, was ersetzt wird, und erst dann *Hochladen* klicken. Bertfinity bekommt dabei keine Passwörter.",
                "Wie lange die Freigabe gilt, stellst du in den Einstellungen ein. Nach einem Neustart von Spozfinder wird immer neu gefragt.",
            ]),
        ]),

        HelpTopic(id: "terminal", title: "Terminal", icon: "terminal", blocks: [
            .text("Ein **echtes Terminal** im unteren Panel (**⌘J**) – mit deiner Shell, Farben und Prompt."),
            .bullets([
                "**Mit Ordner synchronisieren:** wechselst du in Spozfinder den Ordner, folgt das Terminal automatisch (nur wenn gerade nichts läuft).",
                "Dateien ins Terminal ziehen fügt ihren Pfad ein.",
                "**⌘V** fügt ein, **Ctrl+C** bricht ab.",
                "Knöpfe: Leeren, Neu starten, In Terminal.app öffnen.",
                "Die Sitzung läuft weiter, wenn das Panel geschlossen wird.",
            ]),
            .tip("Vollbild-Programme wie `vim` oder `top` laufen nur eingeschränkt – dafür *In Terminal.app öffnen* verwenden."),
        ]),

        HelpTopic(id: "claude", title: "Claude Code", icon: "sparkles", blocks: [
            .text("Startet **Claude Code** direkt in einem Ordner – ohne den Ordner erst ins Terminal zu ziehen und `claude` einzutippen."),
            .heading("So geht’s"),
            .bullets([
                "**Rechtsklick auf einen Ordner** → **Claude Code in Bertfinity**: öffnet den Ordner als Projekt in Bertfinity.",
                "**Rechtsklick auf eine Datei** → **Claude Code in Bertfinity**: öffnet ihren Ordner und fügt die Datei als @Verweis bei Claude ein (noch nicht abgeschickt).",
                "**Rechtsklick auf eine freie Fläche** → **Claude Code in Bertfinity**: öffnet den gerade angezeigten Ordner.",
                "Oder über die **Befehlspalette** (⌘K): *Claude Code in Bertfinity*. Ist Bertfinity nicht installiert, startet Claude in Terminal.app.",
            ]),
            .heading("Was passiert"),
            .bullets([
                "**Terminal.app** öffnet ein neues Fenster, wechselt in den Ordner und startet `claude`.",
                "Beendest du Claude (z. B. mit `/exit`), bleibt das Fenster offen – du bist weiter im Ordner und kannst normal weiterarbeiten.",
                "Ordnernamen mit Leerzeichen oder Sonderzeichen sind kein Problem.",
            ]),
            .tip("Voraussetzung: Claude Code ist installiert (Befehl `claude`). Wird er nicht gefunden, zeigt das Terminal einen Hinweis."),
        ]),

        HelpTopic(id: "git", title: "Git", icon: "arrow.triangle.branch", blocks: [
            .text("Liegt ein Ordner in einem Git-Repository, zeigt Spozfinder automatisch:"),
            .bullets([
                "**Branch** sowie ↑ ahead / ↓ behind in der Statuszeile.",
                "Einen **Buchstaben** neben jeder Datei: **M** geändert, **A** hinzugefügt, **D** gelöscht, **?** neu/unversioniert, **R** umbenannt, **U** Konflikt.",
                "Ordner erben den Status geänderter Dateien darin.",
            ]),
        ]),

        HelpTopic(id: "editor", title: "Texteditor", icon: "doc.text", blocks: [
            .text("Rechtsklick auf eine Textdatei → **Im Texteditor bearbeiten**."),
            .bullets([
                "Zeilennummern, Suchen (⌘F), Zeilenumbruch, Schriftgröße (⌘+ / ⌘−).",
                "Erkennt die Zeichenkodierung und speichert in derselben (**⌘S**).",
                "Fragt nach, bevor ungespeicherte Änderungen verloren gehen.",
            ]),
        ]),

        HelpTopic(id: "palette", title: "Befehlspalette", icon: "command", blocks: [
            .text("**⌘K** öffnet die Befehlspalette – der schnellste Weg zu jeder Funktion."),
            .bullets([
                "Einfach tippen: `kop` findet *Kopieren*, `unsi` findet *Unsichtbare Dateien*.",
                "**↑ ↓** wählen, **↩** ausführen, **Esc** schließen.",
                "Eingabe mit `/` oder `~` → Ordner-Autovervollständigung (**Tab** übernimmt).",
                "Dateien des aktuellen Ordners erscheinen als *Öffnen: …*.",
                "Zuletzt benutzte Befehle stehen oben.",
            ]),
        ]),

        HelpTopic(id: "shortcuts", title: "Tastenkürzel", icon: "keyboard", blocks: [
            .heading("Allgemein"),
            .shortcuts([
                HelpShortcut(keys: "⌘K", action: "Befehlspalette"),
                HelpShortcut(keys: "⌘T", action: "Neuer Tab"),
                HelpShortcut(keys: "⌥⌘W", action: "Tab schließen"),
                HelpShortcut(keys: "⌥Tab", action: "Aktive Fensterhälfte wechseln"),
                HelpShortcut(keys: "⇧⌘U", action: "Zweite Fensterhälfte ein/aus"),
                HelpShortcut(keys: "⌥⌘=", action: "Andere Hälfte auf denselben Ordner"),
                HelpShortcut(keys: "⌥⌘I", action: "Inspector ein/aus"),
                HelpShortcut(keys: "⌘,", action: "Einstellungen"),
            ]),
            .heading("Ansicht"),
            .shortcuts([
                HelpShortcut(keys: "⌘1 / ⌘2 / ⌘3", action: "Liste / Symbole / Spalten"),
                HelpShortcut(keys: "⇧⌘.", action: "Unsichtbare Dateien ein/aus"),
                HelpShortcut(keys: "Leertaste / ⌘Y", action: "Quick Look"),
            ]),
            .heading("Navigation"),
            .shortcuts([
                HelpShortcut(keys: "⌘[ / ⌘]", action: "Zurück / Vorwärts"),
                HelpShortcut(keys: "⌘↑", action: "Übergeordneter Ordner"),
                HelpShortcut(keys: "⌘↓", action: "Öffnen"),
                HelpShortcut(keys: "⇧⌘G", action: "Gehe zu Ordner"),
                HelpShortcut(keys: "⇧⌘H", action: "Benutzerordner"),
                HelpShortcut(keys: "⇧⌘D", action: "Schreibtisch"),
                HelpShortcut(keys: "⌥⌘L", action: "Downloads"),
                HelpShortcut(keys: "⇧⌘A", action: "Programme"),
            ]),
            .heading("Dateien"),
            .shortcuts([
                HelpShortcut(keys: "⇧⌘N", action: "Neuer Ordner"),
                HelpShortcut(keys: "⌥⌘N", action: "Neue Datei"),
                HelpShortcut(keys: "↩", action: "Umbenennen"),
                HelpShortcut(keys: "⇧⌘↩", action: "Umbenennen / Stapel-Umbenennen"),
                HelpShortcut(keys: "⌘D", action: "Duplizieren"),
                HelpShortcut(keys: "⌘C / ⌘X / ⌘V", action: "Kopieren / Ausschneiden / Einsetzen"),
                HelpShortcut(keys: "F5 / F6", action: "In andere Hälfte kopieren / bewegen"),
                HelpShortcut(keys: "⌘⌫", action: "In den Papierkorb"),
            ]),
            .heading("Werkzeuge"),
            .shortcuts([
                HelpShortcut(keys: "⌘F", action: "Suchen"),
                HelpShortcut(keys: "⌥⌘R", action: "Stapel-Umbenennen"),
                HelpShortcut(keys: "⌥⌘U", action: "Speicherplatz-Analyse"),
                HelpShortcut(keys: "⌥⇧⌘C", action: "Vergleichen"),
                HelpShortcut(keys: "⌘J", action: "Terminal ein/aus"),
                HelpShortcut(keys: "⌥⌘S", action: "Drop Stack ein/aus"),
                HelpShortcut(keys: "⌘?", action: "Diese Hilfe"),
            ]),
            .tip("Auf MacBooks liegen **F5/F6** evtl. auf Sonderfunktionen – dann zusätzlich **fn** drücken."),
        ]),

        HelpTopic(id: "settings", title: "Einstellungen", icon: "gearshape", blocks: [
            .text("Menü *Spozfinder → Einstellungen …* (**⌘,**)."),
            .bullets([
                "**Unsichtbare Dateien** standardmäßig zeigen.",
                "**Ordner zuerst** sortieren.",
                "**Ordnergrößen** in der Liste berechnen (kann bei großen Ordnern etwas dauern).",
                "**Shell** für das Terminal (Standard: `/bin/zsh`).",
                "**Finder-Favoriten direkt lesen** – übernimmt Änderungen an den Finder-Favoriten automatisch (braucht *Festplattenvollzugriff*).",
                "**Server-Zugänge:** wie lange die Freigabe per Mac-Passwort gilt (jedes Mal bis 4 Stunden).",
                "**Automatisch nach Updates suchen** – einmal am Tag bei GitHub nachsehen (Standard: an).",
            ]),
            .heading("Updates"),
            .text("Gibt es eine neue Version, zeigt Spozfinder die Neuerungen. **Jetzt aktualisieren** lädt sie, prüft, dass sie mit demselben Zertifikat signiert ist, legt die alte App in den **Papierkorb** und startet neu. Selbst suchen: Menü *Spozfinder → Nach Updates suchen …* oder Befehlspalette (⌘K). Bei GitHub wird nur nach der neuesten Version gefragt, nichts über dich oder deine Dateien."),
        ]),

        HelpTopic(id: "troubleshooting", title: "Tipps & Probleme", icon: "wrench.and.screwdriver", blocks: [
            .heading("„Ordner nicht lesbar“"),
            .text("macOS schützt manche Ordner (Schreibtisch, Dokumente, Downloads, externe Laufwerke). Beim ersten Zugriff fragt das System nach Erlaubnis. Wurde sie abgelehnt: *Systemeinstellungen → Datenschutz & Sicherheit → Dateien und Ordner* bzw. *Festplattenvollzugriff* → **Spozfinder** erlauben."),
            .heading("App lässt sich nicht öffnen"),
            .text("Beim ersten Start: Rechtsklick auf Spozfinder → **Öffnen** → **Öffnen**."),
            .heading("Favoriten stimmen nicht"),
            .text("Mit *Festplattenvollzugriff* und eingeschalteter Einstellung **Finder-Favoriten direkt lesen** gleicht Spozfinder automatisch ab. Sonst sind die Favoriten eine Kopie: nach Änderungen im Finder im Terminal `Spozfinder --sync-favorites` ausführen (siehe *Seitenleiste & Favoriten*) und Spozfinder neu starten. Ausgeblendete Favoriten und Ordner auf nicht angeschlossenen Laufwerken werden nicht angezeigt."),
            .heading("Meldung „Datenzugriff blockiert“"),
            .text("Kommt, wenn Spozfinder die Finder-Favoriten lesen will, aber keinen *Festplattenvollzugriff* hat. Entweder Spozfinder den Festplattenvollzugriff erlauben oder in den Einstellungen **Finder-Favoriten direkt lesen** ausschalten."),
            .heading("Claude Code startet nicht"),
            .text("Prüfen, ob Claude Code installiert ist: im Terminal `claude --version` eingeben. Fragt Claude nach einer Anmeldung, einmal `claude auth login` ausführen."),
            .heading("Update klappt nicht"),
            .text("Selbst gebaute Apps tauschen sich nicht selbst aus: neuen Stand holen und mit `scripts/build_app.sh` neu bauen. Liegt Spozfinder in einem Ordner, den du nicht ändern darfst, oder passt die Signatur nicht, die neue Version von Hand von der GitHub-Seite laden (Knopf *Downloadseite öffnen*)."),
            .heading("Etwas versehentlich gelöscht?"),
            .text("Spozfinder löscht nie endgültig – alles landet im **Papierkorb** (Seitenleiste → Orte → Papierkorb). Oder *Rückgängig* im Panel Vorgänge."),
        ]),
    ]
}
