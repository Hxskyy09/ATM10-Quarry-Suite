-- ============================================================
-- ATM10 QUARRY SUITE - GPS HOST
-- Release v1.1.5
-- by Hxskyy09
-- Production / Release Build
-- ============================================================

local VERSION="1.1.5"
local CREATOR="Hxskyy09"
local GPS_HOST_PROTOCOL="atm10_gps_host"
local HEARTBEAT_SECONDS=5
local CONFIG_FILE="atm10_gps_host_config"
local STARTUP_FILE="startup.lua"
local args={...}

local function wirelessModemName()
    for _,name in ipairs(peripheral.getNames()) do
        if peripheral.hasType(name,"modem") then
            local m=peripheral.wrap(name)
            if m and m.isWireless and m.isWireless() then return name end
        end
    end
    return nil
end

local function readConfig()
    if not fs.exists(CONFIG_FILE) then return nil end
    local f=fs.open(CONFIG_FILE,"r"); if not f then return nil end
    local d=textutils.unserialize(f.readAll()); f.close()
    if type(d)~="table" then return nil end
    if tonumber(d.x)==nil or tonumber(d.y)==nil or tonumber(d.z)==nil then return nil end
    d.gpsBaseId=tonumber(d.gpsBaseId) or 1
    return d
end

local function writeConfig(d)
    local f=fs.open(CONFIG_FILE,"w")
    if not f then return false end
    f.write(textutils.serialize(d)); f.close(); return true
end

local function hostMode()
    local modem=wirelessModemName()
    if not modem then error("Kein Wireless/Ender Modem gefunden!") end
    local d=readConfig()
    if not d then error("GPS Host nicht konfiguriert. Erst atm10_gps_host ausfuehren.") end

    rednet.open(modem)
    term.clear();term.setCursorPos(1,1)
    print("ATM10 GPS HOST v"..VERSION)
    print("by "..CREATOR)
    print("")
    print("Computer ID: #"..os.getComputerID())
    print("GPS Basis: "..d.gpsBaseId)
    print("Modem: "..modem)
    print("")
    print("Position:")
    print("X "..d.x)
    print("Y "..d.y)
    print("Z "..d.z)
    print("")
    print("Status: GPS HOST AKTIV")
    print("Heartbeat: AKTIV")

    local function heartbeatLoop()
        while true do
            rednet.broadcast({
                type="gps_host_heartbeat",
                computerID=os.getComputerID(),
                gpsBaseId=d.gpsBaseId,
                x=d.x,y=d.y,z=d.z,
                version=VERSION
            },GPS_HOST_PROTOCOL)
            sleep(HEARTBEAT_SECONDS)
        end
    end

    local function gpsHostLoop()
        -- Offizielles CC:Tweaked GPS-Host-Programm unveraendert verwenden.
        shell.run("gps","host",tostring(d.x),tostring(d.y),tostring(d.z))
    end

    parallel.waitForAny(gpsHostLoop,heartbeatLoop)
end

if args[1]=="--host" then
    hostMode()
    return
end

term.clear();term.setCursorPos(1,1)
print("ATM10 GPS HOST SETUP v"..VERSION)
print("by "..CREATOR)
print("========================")
print("")
if not wirelessModemName() then
    print("FEHLER: Wireless/Ender Modem fehlt.")
    return
end
print("Nutze F3 -> Targeted Block und gib die")
print("ECHTEN Koordinaten dieses Computers ein.")
print("")

local function askNumber(label)
    while true do
        write(label..": ")
        local v=tonumber(read())
        if v then return math.floor(v) end
        print("Bitte eine Zahl eingeben.")
    end
end

local x=askNumber("X")
local y=askNumber("Y")
local z=askNumber("Z")
local gpsBaseId=askNumber("GPS Basis ID")

local d={version=2,x=x,y=y,z=z,id=os.getComputerID(),gpsBaseId=gpsBaseId}
if not writeConfig(d) then
    print("FEHLER: Config konnte nicht gespeichert werden.")
    return
end

-- Dedizierter GPS-Computer: startup.lua darf den Host direkt starten.
-- Bestehende startup.lua wird sicherheitshalber gesichert.
if fs.exists(STARTUP_FILE) then
    local backup="startup_before_atm10_gps.lua"
    if fs.exists(backup) then fs.delete(backup) end
    fs.copy(STARTUP_FILE,backup)
end

local f=fs.open(STARTUP_FILE,"w")
if not f then
    print("FEHLER: startup.lua konnte nicht geschrieben werden.")
    return
end
f.write('shell.run("atm10_gps_host.lua","--host")\n')
f.close()

print("")
print(("Gespeichert: %d %d %d"):format(x,y,z))
print("GPS Basis: "..gpsBaseId)
print("startup.lua eingerichtet.")
print("Starte GPS Host jetzt...")
sleep(1)
hostMode()
