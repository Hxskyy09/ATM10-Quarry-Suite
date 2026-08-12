local OWNER = "Hxskyy09"
local REPO = "ATM10-Quarry-Suite"
local BRANCH = "main"
local BASE = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/"

local FILES = {
    control = {remote="control/atm10_quarry_control.lua", localName="atm10_quarry_control.lua"},
    turtle  = {remote="turtle/atm10_quarry_turtle.lua",  localName="atm10_quarry_turtle.lua"},
    gps     = {remote="gps/atm10_gps_host.lua",          localName="atm10_gps_host.lua"},
}

local function title()
    term.clear()
    term.setCursorPos(1,1)
    print("====================================")
    print("       ATM10 QUARRY SUITE")
    print("           by Hxskyy09")
    print("====================================")
    print("")
end

local function download(remote, target)
    if not http then
        return false, "HTTP API nicht verfuegbar"
    end
    local url = BASE .. remote
    print("Lade " .. target .. " ...")
    local ok, response = pcall(http.get, url)
    if not ok or not response then
        return false, "Download fehlgeschlagen: " .. url
    end
    local data = response.readAll()
    response.close()
    if not data or data == "" then
        return false, "Leere Datei empfangen: " .. target
    end
    local tmp = target .. ".tmp"
    local f = fs.open(tmp, "w")
    if not f then return false, "Kann " .. tmp .. " nicht schreiben" end
    f.write(data)
    f.close()
    if fs.exists(target) then fs.delete(target) end
    fs.move(tmp, target)
    print("OK: " .. target)
    return true
end

local function writeStartup(program, args)
    if fs.exists("startup.lua") then
        local backup = "startup_before_atm10_install.lua"
        if fs.exists(backup) then fs.delete(backup) end
        fs.copy("startup.lua", backup)
    end
    local f = fs.open("startup.lua", "w")
    if not f then return false end
    if args and args ~= "" then
        f.write(('shell.run(%q, %q)\n'):format(program, args))
    else
        f.write(('shell.run(%q)\n'):format(program))
    end
    f.close()
    return true
end

local function installRole(role)
    local spec = FILES[role]
    if not spec then return false, "Unbekannte Rolle" end
    local ok, err = download(spec.remote, spec.localName)
    if not ok then return false, err end

    if role == "gps" then
        print("")
        print("GPS Host wurde installiert.")
        print("Jetzt folgt die einmalige GPS-Konfiguration.")
        print("")
        sleep(1)
        shell.run(spec.localName)
        return true
    end

    if not writeStartup(spec.localName) then
        return false, "startup.lua konnte nicht geschrieben werden"
    end
    return true
end

title()
print("Welche Rolle hat dieser Computer?")
print("")
print("[1] Control Center")
print("[2] Quarry Turtle")
print("[3] GPS Host")
print("")
write("Auswahl: ")
local choice = read()
local role = ({["1"]="control", ["2"]="turtle", ["3"]="gps"})[choice]
if not role then
    printError("Ungueltige Auswahl.")
    return
end

print("")
local ok, err = installRole(role)
if not ok then
    printError(err or "Installation fehlgeschlagen")
    return
end

if role ~= "gps" then
    print("")
    print("Installation abgeschlossen.")
    print("Autostart wurde eingerichtet.")
    print("")
    write("Jetzt neu starten? [J/N]: ")
    local answer = string.lower(read() or "")
    if answer == "j" or answer == "y" then os.reboot() end
end
