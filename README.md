# ATM10 Quarry Suite

CC:Tweaked Quarry-Fleet-System für ATM10 von **Hxskyy09**.

## Enthaltene Programme

- **Control Center** — `control/atm10_quarry_control.lua` — v1.2.10
- **Quarry Turtle** — `turtle/atm10_quarry_turtle.lua` — v1.1.6
- **GPS Host** — `gps/atm10_gps_host.lua` — v1.1.5

## Schnellinstallation in CC:Tweaked

Auf dem gewünschten Computer ausführen:

```lua
wget run https://raw.githubusercontent.com/Hxskyy09/ATM10-Quarry-Suite/main/install.lua
```

Danach auswählen:

1. Control Center
2. Quarry Turtle
3. GPS Host

Der Installer lädt die passende Datei herunter und richtet den Autostart ein. Beim GPS Host startet anschließend direkt die einmalige GPS-Konfiguration.

## Update

Ein vorhandenes System kann aktualisiert werden mit:

```lua
wget run https://raw.githubusercontent.com/Hxskyy09/ATM10-Quarry-Suite/main/update.lua
```

Vor dem Ersetzen der Programmdatei legt der Updater eine `.bak`-Sicherung an.

> Quarry-Turtles sollten nicht mitten im Mining aktualisiert werden. Erst sicher an die Basis zurückholen.

## Repository-Struktur

```text
ATM10-Quarry-Suite/
├── README.md
├── .gitignore
├── version.json
├── install.lua
├── update.lua
├── control/
│   └── atm10_quarry_control.lua
├── turtle/
│   └── atm10_quarry_turtle.lua
└── gps/
    └── atm10_gps_host.lua
```

## Wichtige lokale Dateien

Diese Dateien entstehen erst auf den Minecraft-Computern und dürfen **nicht** ins Repository eingecheckt oder bei Updates gelöscht werden:

```text
atm10_quarry_control_state
atm10_gps_host_config
fleet_worker_state_v6_*
fleet_base_config_*
fleet_gps_config_*
startup.lua
```

Sie enthalten unter anderem Quarry-Zustände, Basiszuweisungen, Turtle-Fortschritt und GPS-Kalibrierung.

## GitHub Repository anlegen

Empfohlener Repository-Name:

```text
ATM10-Quarry-Suite
```

Repository-Adresse nach dem Upload:

```text
https://github.com/Hxskyy09/ATM10-Quarry-Suite
```

Für die oben verwendeten direkten `raw.githubusercontent.com`-Downloads muss das Repository öffentlich erreichbar sein. Bei einem privaten Repository benötigt CC:Tweaked eine GitHub-Authentifizierung; Tokens auf Minecraft-Computern sind aus Sicherheitsgründen nicht empfohlen.

## CC:Tweaked HTTP

Falls `wget` oder `http.get` blockiert wird, muss HTTP in der CC:Tweaked-Serverkonfiguration aktiviert sein und GitHub/`raw.githubusercontent.com` erlaubt sein.

## Release-Versionen

Die aktuellen Versionsinformationen stehen zusätzlich in `version.json`.
