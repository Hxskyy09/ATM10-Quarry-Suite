-- ============================================================
-- ATM10 QUARRY SUITE - QUARRY TURTLE
-- Release v1.1.6
-- by Hxskyy09
-- Production / Release Build
-- ============================================================

local VERSION = "1.1.6"
local CREATOR = "Hxskyy09"
local COMPUTER_ID = os.getComputerID()
local START_ARGS={...}
local FORCE_BASE_GPS_CALIBRATION=(START_ARGS[1]=="base")

-- Eindeutige Dateien pro Turtle-ID.
local SAVE_FILE = "fleet_worker_state_v6_"..COMPUTER_ID
local BASE_FILE = "fleet_base_config_"..COMPUTER_ID
local GPS_FILE = "fleet_gps_config_"..COMPUTER_ID

-- Einmalige, verlustfreie Migration der bisherigen Dateinamen.
-- Alte Dateien bleiben als Backup bestehen.
local function migrateLegacyFile(oldName,newName)
    if fs.exists(newName) or not fs.exists(oldName) then return end
    local ok=pcall(fs.copy,oldName,newName)
    if ok and fs.exists(newName) then return end

    local r=fs.open(oldName,"r")
    if not r then return end
    local raw=r.readAll()
    r.close()

    local w=fs.open(newName,"w")
    if not w then return end
    w.write(raw)
    w.close()
end

migrateLegacyFile("fleet_worker_state_v6",SAVE_FILE)
migrateLegacyFile("fleet_base_config",BASE_FILE)
migrateLegacyFile("fleet_gps_config",GPS_FILE)
local STATUS_PROTOCOL = "atm10_quarry"
local COMMAND_PROTOCOL = "atm10_quarry_command"
local REGISTRY_PROTOCOL = "atm10_turtle_registry"
local GPS_HOST_PROTOCOL = "atm10_gps_host"

local BASE_Z = 0
local CORRIDOR_Z = 1
local QUARRY_Z = 2
local QUARRY_ORIGIN_X = -2
local SERVICE_X, SERVICE_Y, SERVICE_Z = -2, 0, 1

local FUEL_SLOT = 16
local COAL_FUEL = 80
local RETURN_RESERVE = 80
local SERVICE_RESERVE = 30
local STATUS_EVERY = 5
local GPS_TELEMETRY_EVERY = 15
local GPS_HOST_TIMEOUT = 15
local MOVE_RETRIES = 20
local GPS_TIMEOUT = 2
local GPS_MAX_RECOVERY_ATTEMPTS = 1

local modemName
for _,name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name,"modem") then
        local m = peripheral.wrap(name)
        if m.isWireless and m.isWireless() then modemName=name break end
    end
end
if not modemName then error("Kein Wireless/Ender Modem gefunden!") end
rednet.open(modemName)

local masterId=nil
local quarryId=nil
local quarryName=nil
local length,width,totalWidth,offset=0,0,0,0
local startDepth,miningDepth=0,0
local worker,workers=0,0
local serviceLevel=nil
local baseAssigned=false
local gpsBaseId=nil
local gpsHosts={}

local x,y,z,dir=0,0,0,0
local workX,workY,workZ,workDir=0,0,0,0
local currentPass,totalPasses=1,0
local currentRow,currentColumn=1,0
local total,done,moves=0,0,0
local activeJob=false
local abortRequested=false
local paused=false
local returning=false
local statusMessage="IDLE"
local commandInbox={}
local pendingJob=nil
local pendingJobSender=nil
local gpsConfig=nil
local gpsLastWorld=nil
local gpsLastLocal=nil
local gpsRecoveryAttempts=0
local gpsLastError=nil
local hardNotStop=false
local notStopReason=nil
local gpsTelemetryLastAt=0
local gpsHome=nil
local gpsDistanceHome=nil
local gpsFuelHomeRequired=nil
local gpsFuelHomeSafe=nil
local gpsPassCheck="NOCH NICHT"
local gpsPassCheckAt=nil
local expectedX,expectedY,expectedZ=nil,nil,nil

local function fuelLevel()
    local v=turtle.getFuelLevel()
    if v=="unlimited" then return math.huge end
    return tonumber(v) or 0
end

local function isCoal(item)
    return item and (item.name=="minecraft:coal" or item.name=="minecraft:charcoal")
end

local function coalCount()
    local n=0
    for s=1,16 do
        local d=turtle.getItemDetail(s)
        if isCoal(d) then n=n+turtle.getItemCount(s) end
    end
    return n
end

local function effectiveFuel()
    if turtle.getFuelLevel()=="unlimited" then return math.huge end
    return fuelLevel()+coalCount()*COAL_FUEL
end

local function inventoryUsed()
    local n=0
    for s=1,15 do if turtle.getItemCount(s)>0 then n=n+1 end end
    return n
end

local function percentDone()
    if total<=0 then return 0 end
    return math.min(100,(done/total)*100)
end

local function hasBase()
    return baseAssigned and serviceLevel~=nil and serviceLevel>=0 and serviceLevel<=7
end

local function padX()
    if not hasBase() then error("Kein Basisplatz zugeordnet") end
    return serviceLevel
end

local function laneY()
    -- Pad 1..8 => y -1..-8, avoids traffic collisions.
    return -(serviceLevel+1)
end

local function quarryStartX()
    return QUARRY_ORIGIN_X+offset
end

-- Harte Grenzen des diesem Worker zugewiesenen Quarry-Segments.
-- X = Breite, Z = Laenge. QUARRY_Z selbst ist nur die sichere Front-/Transitlinie.
local function segmentMinX()
    return quarryStartX()
end

local function segmentMaxX()
    return quarryStartX()+width-1
end

local function segmentMinZ()
    return QUARRY_Z+1
end

local function segmentMaxZ()
    return QUARRY_Z+length
end

local function insideSegment(px,pz)
    return px>=segmentMinX() and px<=segmentMaxX()
       and pz>=segmentMinZ() and pz<=segmentMaxZ()
end

local function nextForwardPosition()
    local nx,nz=x,z
    if dir==0 then nz=nz+1
    elseif dir==1 then nx=nx+1
    elseif dir==2 then nz=nz-1
    else nx=nx-1 end
    return nx,nz
end

local function saveBase()
    if not hasBase() then return end
    local f=fs.open(BASE_FILE,"w")
    if f then
        f.write(textutils.serialize({version=3,serviceLevel=serviceLevel}))
        f.close()
    end
end

local function loadBase()
    if not fs.exists(BASE_FILE) then return false end
    local f=fs.open(BASE_FILE,"r"); if not f then return false end
    local d=textutils.unserialize(f.readAll()); f.close()
    local l=type(d)=="table" and tonumber(d.serviceLevel) or nil
    if not l or l<0 or l>7 then return false end
    serviceLevel=l; baseAssigned=true
    return true
end

-- ============================================================
-- GPS BACKUP / RECOVERY
-- GPS wird NICHT permanent benutzt. Es dient nur fuer:
--   * Start-/Neustart-Pruefung
--   * Sicherheits-/Segmentfehler
--   * manuelle Ruecksetzung einer Turtle auf ihren Basisplatz
--
-- Lokales System bleibt unveraendert:
--   +X = rechts, +Z = Quarry, +Y = nach unten.
-- Welt-Y ist umgekehrt, deshalb localY = originY - worldY.
-- ============================================================
local function roundCoord(v)
    if v==nil then return nil end
    if v>=0 then return math.floor(v+0.5) end
    return math.ceil(v-0.5)
end

local function saveGpsConfig()
    if type(gpsConfig)~="table" then return false end
    local f=fs.open(GPS_FILE,"w")
    if not f then return false end
    f.write(textutils.serialize(gpsConfig))
    f.close()
    return true
end

local function loadGpsConfig()
    if not fs.exists(GPS_FILE) then return false end
    local f=fs.open(GPS_FILE,"r"); if not f then return false end
    local d=textutils.unserialize(f.readAll()); f.close()
    if type(d)~="table" or d.version~=1 then return false end
    if d.originX==nil or d.originY==nil or d.originZ==nil then return false end
    if d.rightX==nil or d.rightZ==nil or d.forwardX==nil or d.forwardZ==nil then return false end
    gpsConfig=d
    return true
end

local function gpsLocateWorld(timeout)
    local wx,wy,wz=gps.locate(timeout or GPS_TIMEOUT,false)
    if wx==nil then
        gpsLastError="GPS NICHT VERFUEGBAR"
        return nil
    end
    wx,wy,wz=roundCoord(wx),roundCoord(wy),roundCoord(wz)
    gpsLastWorld={x=wx,y=wy,z=wz}
    gpsLastError=nil
    return wx,wy,wz
end

local function worldToLocal(wx,wy,wz)
    if type(gpsConfig)~="table" then return nil end
    local dx=wx-gpsConfig.originX
    local dz=wz-gpsConfig.originZ
    local lx=dx*gpsConfig.rightX + dz*gpsConfig.rightZ
    local lz=dx*gpsConfig.forwardX + dz*gpsConfig.forwardZ
    local ly=gpsConfig.originY-wy
    lx,ly,lz=roundCoord(lx),roundCoord(ly),roundCoord(lz)
    gpsLastLocal={x=lx,y=ly,z=lz}
    return lx,ly,lz
end

-- Korrigiert NUR den GPS-Ursprung, ohne die lokale Quarry-Ausrichtung zu aendern.
-- Das ist wichtig, wenn die GPS-Konfiguration irgendwann an einer falschen
-- Basisposition gespeichert wurde. Die Turtle-Bewegungen selbst fuehren x/y/z
-- nur nach ERFOLGREICHEN Moves weiter, deshalb ist ein vollstaendiger
-- Pass-Endpunkt ein verlaesslicher Anker fuer eine reine GPS-Offset-Korrektur.
local function reanchorGpsConfigToKnownLocal(knownX,knownY,knownZ)
    if type(gpsConfig)~="table" then return false,"GPS CONFIG FEHLT" end

    local wx,wy,wz=gpsLocateWorld(GPS_TIMEOUT)
    if wx==nil then return false,gpsLastError or "GPS NICHT VERFUEGBAR" end

    knownX=tonumber(knownX)
    knownY=tonumber(knownY)
    knownZ=tonumber(knownZ)
    if knownX==nil or knownY==nil or knownZ==nil then
        return false,"UNGUELTIGER GPS-ANKER"
    end

    -- Weltposition = Origin + localX*right + localZ*forward
    gpsConfig.originX=roundCoord(
        wx-knownX*gpsConfig.rightX-knownZ*gpsConfig.forwardX
    )
    gpsConfig.originZ=roundCoord(
        wz-knownX*gpsConfig.rightZ-knownZ*gpsConfig.forwardZ
    )
    gpsConfig.originY=roundCoord(wy+knownY)

    if not saveGpsConfig() then
        return false,"GPS CONFIG NICHT SPEICHERBAR"
    end

    local lx,ly,lz=worldToLocal(wx,wy,wz)
    if lx~=knownX or ly~=knownY or lz~=knownZ then
        return false,("GPS RE-ANCHOR FEHLER G %s,%s,%s SOLL %s,%s,%s"):format(
            tostring(lx),tostring(ly),tostring(lz),
            tostring(knownX),tostring(knownY),tostring(knownZ)
        )
    end

    gpsLastError=nil
    return true
end

local function gpsLocateLocal()
    if not gpsConfig and not loadGpsConfig() then
        gpsLastError="GPS NICHT KALIBRIERT"
        return nil
    end
    local wx,wy,wz=gpsLocateWorld(GPS_TIMEOUT)
    if not wx then return nil end
    return worldToLocal(wx,wy,wz)
end

local function localDirFromWorldStep(dx,dz)
    if not gpsConfig then return nil end
    if dx==gpsConfig.forwardX and dz==gpsConfig.forwardZ then return 0 end
    if dx==gpsConfig.rightX and dz==gpsConfig.rightZ then return 1 end
    if dx==-gpsConfig.forwardX and dz==-gpsConfig.forwardZ then return 2 end
    if dx==-gpsConfig.rightX and dz==-gpsConfig.rightZ then return 3 end
    return nil
end

local function saveState()
    if not activeJob then return end
    local d={
        version=6,masterId=masterId,quarryId=quarryId,quarryName=quarryName,
        length=length,width=width,totalWidth=totalWidth,offset=offset,
        startDepth=startDepth,miningDepth=miningDepth,worker=worker,workers=workers,
        serviceLevel=serviceLevel,gpsBaseId=gpsBaseId,x=x,y=y,z=z,dir=dir,
        workX=workX,workY=workY,workZ=workZ,workDir=workDir,
        currentPass=currentPass,totalPasses=totalPasses,currentRow=currentRow,
        currentColumn=currentColumn,total=total,done=done,moves=moves,
        activeJob=activeJob,paused=paused,statusMessage=statusMessage
    }
    local tmp=SAVE_FILE..".tmp"
    local f=fs.open(tmp,"w"); if not f then return end
    f.write(textutils.serialize(d)); f.close()
    if fs.exists(SAVE_FILE) then fs.delete(SAVE_FILE) end
    fs.move(tmp,SAVE_FILE)
end

local function loadState()
    if not fs.exists(SAVE_FILE) then return false end
    local f=fs.open(SAVE_FILE,"r"); if not f then return false end
    local d=textutils.unserialize(f.readAll()); f.close()
    if type(d)~="table" or d.version~=6 or d.activeJob~=true then return false end
    masterId=d.masterId; quarryId=d.quarryId; quarryName=d.quarryName
    length=d.length or 0; width=d.width or 0; totalWidth=d.totalWidth or 0; offset=d.offset or 0
    startDepth=d.startDepth or 0; miningDepth=d.miningDepth or 0
    worker=d.worker or 0; workers=d.workers or 0
    local sl=tonumber(d.serviceLevel)
    if sl and sl>=0 and sl<=7 then serviceLevel=sl;baseAssigned=true;saveBase() end
    gpsBaseId=tonumber(d.gpsBaseId) or gpsBaseId
    x=d.x or 0;y=d.y or 0;z=d.z or 0;dir=d.dir or 0
    workX=d.workX or x;workY=d.workY or y;workZ=d.workZ or z;workDir=d.workDir or dir
    currentPass=d.currentPass or 1;totalPasses=d.totalPasses or 0
    currentRow=d.currentRow or 1;currentColumn=d.currentColumn or 0
    total=d.total or 0;done=d.done or 0;moves=d.moves or 0
    activeJob=true;paused=d.paused==true;statusMessage=d.statusMessage or "RESUME"
    return true
end

local function deleteSave()
    if fs.exists(SAVE_FILE) then fs.delete(SAVE_FILE) end
end

local function sendToMaster(data,protocol)
    data.computerID=os.getComputerID()
    if masterId then return rednet.send(masterId,data,protocol or STATUS_PROTOCOL) end
    rednet.broadcast(data,protocol or STATUS_PROTOCOL)
    return true
end

local function currentProgram()
    if shell and shell.getRunningProgram then
        local p=shell.getRunningProgram()
        if p and p~="" then
            return fs.getName(p)
        end
    end
    return "Unbekannt"
end

local function gpsHostCount()
    local n=0
    local nowClock=os.clock()
    for id,h in pairs(gpsHosts) do
        if tonumber(h.gpsBaseId)==tonumber(gpsBaseId)
            and nowClock-(h.lastSeen or -9999)<=GPS_HOST_TIMEOUT then
            n=n+1
        end
    end
    return n
end

local function calculateGpsHome()
    if not gpsConfig or not hasBase() then return nil end
    return {
        x=gpsConfig.originX + padX()*gpsConfig.rightX,
        y=gpsConfig.originY,
        z=gpsConfig.originZ + padX()*gpsConfig.rightZ
    }
end

local function refreshGpsTelemetry(forceLocate)
    gpsHome=calculateGpsHome()
    local nowClock=os.clock()
    if not forceLocate and nowClock-gpsTelemetryLastAt<GPS_TELEMETRY_EVERY then return end
    gpsTelemetryLastAt=nowClock

    if gpsConfig and gpsHome then
        local wx,wy,wz=gpsLocateWorld(GPS_TIMEOUT)
        if wx then
            worldToLocal(wx,wy,wz)
            gpsDistanceHome=math.abs(wx-gpsHome.x)+math.abs(wy-gpsHome.y)+math.abs(wz-gpsHome.z)
            gpsFuelHomeRequired=gpsDistanceHome+RETURN_RESERVE
            gpsFuelHomeSafe=(effectiveFuel()>=gpsFuelHomeRequired)
        else
            gpsDistanceHome=nil
            gpsFuelHomeRequired=nil
            gpsFuelHomeSafe=nil
        end
    else
        gpsDistanceHome=nil
        gpsFuelHomeRequired=nil
        gpsFuelHomeSafe=nil
    end
end

local function sendStatus()
    sendToMaster({
        type="quarry_status",quarryId=quarryId,quarryName=quarryName,status=statusMessage,
        program=currentProgram(),label=os.getComputerLabel(),
        fuel=turtle.getFuelLevel(),coal=coalCount(),effectiveFuel=effectiveFuel(),
        x=x,y=y,z=z,dir=dir,percent=percentDone(),done=done,total=total,
        pass=currentPass,passes=totalPasses,row=currentRow,rows=width,
        inventory=inventoryUsed(),inventoryMax=15,worker=worker,workers=workers,
        offset=offset,workerWidth=width,length=length,serviceLevel=serviceLevel,
        segmentMinX=segmentMinX(),segmentMaxX=segmentMaxX(),
        segmentMinZ=segmentMinZ(),segmentMaxZ=segmentMaxZ(),
        baseAssigned=baseAssigned,moves=moves,paused=paused,
        gpsReady=gpsConfig~=nil,gpsError=gpsLastError,
        gpsBaseId=gpsBaseId,gpsHostCount=gpsHostCount(),
        gpsWorld=gpsLastWorld,gpsLocal=gpsLastLocal,gpsHome=gpsHome,
        gpsDistanceHome=gpsDistanceHome,gpsFuelHomeRequired=gpsFuelHomeRequired,
        gpsFuelHomeSafe=gpsFuelHomeSafe,gpsPassCheck=gpsPassCheck,gpsPassCheckAt=gpsPassCheckAt,
        expectedX=expectedX,expectedY=expectedY,expectedZ=expectedZ,
        workX=workX,workY=workY,workZ=workZ,workDir=workDir,currentColumn=currentColumn,
        gpsRecoveryAttempts=gpsRecoveryAttempts
    })
end

local function setStatus(s)
    statusMessage=s
    saveState()
    sendStatus()
    term.clear();term.setCursorPos(1,1)
    print("ATM10 QUARRY TURTLE v"..VERSION)
    print("by "..CREATOR)
    print("ID #"..os.getComputerID())
    print("Q"..tostring(quarryId or "-").."  Worker "..worker.."/"..workers)
    print("Status: "..statusMessage)
    print("Fuel: "..tostring(turtle.getFuelLevel()).." + coal "..coalCount())
    print(("Pos: %d %d %d"):format(x,y,z))
    print(("Pass %d/%d  Reihe %d/%d"):format(currentPass,totalPasses,currentRow,width))
    print(("Fortschritt %.1f%%"):format(percentDone()))
end

local function setNotStop(s)
    hardNotStop=true
    notStopReason=tostring(s or "NOT-STOP")
    paused=true
    setStatus(notStopReason)
end

local function collectCoal()
    for s=1,15 do
        local d=turtle.getItemDetail(s)
        if isCoal(d) then
            local free=64-turtle.getItemCount(FUEL_SLOT)
            if free<=0 then break end
            turtle.select(s);turtle.transferTo(FUEL_SLOT,free)
        end
    end
    turtle.select(1)
end

local function burnCoalUntil(target)
    if turtle.getFuelLevel()=="unlimited" then return true end
    collectCoal()
    while fuelLevel()<target do
        turtle.select(FUEL_SLOT)
        local d=turtle.getItemDetail()
        if not isCoal(d) then turtle.select(1);return false end
        local ok=turtle.refuel(1)
        turtle.select(1)
        if not ok then return false end
    end
    return true
end

local function calibrateGpsAtBase()
    if not hasBase() then return false,"KEINE BASIS" end

    -- Normalfall: Kalibrierung nur, wenn auch der gespeicherte Zustand
    -- bereits den eigenen Basisplatz beschreibt.
    --
    -- Recovery-Fall: Nach einem NOT-STOP kann die Turtle manuell abgebaut
    -- und EXAKT auf ihren eigenen Basisplatz gestellt worden sein, waehrend
    -- x/y/z im gespeicherten Job noch die alte Position enthalten.
    -- Dann darf der Benutzer EINMAL bewusst mit Argument "base" starten.
    -- Beispiel:
    --   atm10_quarry_turtle_v1.0.0.lua base
    --
    -- Dadurch wird nicht blind automatisch mitten in der Quarry kalibriert.
    if x~=padX() or y~=0 or z~=BASE_Z then
        if not FORCE_BASE_GPS_CALIBRATION then
            return false,"GPS SETUP: STATE NICHT BASIS - MIT 'base' STARTEN"
        end
    end

    local wx0,wy0,wz0=gpsLocateWorld(GPS_TIMEOUT)
    if not wx0 then return false,"GPS NICHT VERFUEGBAR" end

    if not burnCoalUntil(2) then return false,"ZU WENIG FUEL FUER GPS SETUP" end

    -- Ein kontrollierter Probe-Schritt nach vorne. Laut Basislayout ist z=1
    -- die freie Transit-/Korridorzeile. Wir benutzen absichtlich NICHT unsere
    -- interne Positionsrechnung, da genau diese hier kalibriert wird.
    if not turtle.forward() then
        return false,"GPS SETUP: VORNE BLOCKIERT"
    end

    sleep(0.15)
    local wx1,wy1,wz1=gpsLocateWorld(GPS_TIMEOUT)

    local backOk=turtle.back()
    if not backOk then
        return false,"GPS SETUP: RUECKWEG BLOCKIERT"
    end

    if not wx1 then return false,"GPS SETUP: PROBE OHNE GPS" end

    local dx=roundCoord(wx1-wx0)
    local dy=roundCoord(wy1-wy0)
    local dz=roundCoord(wz1-wz0)
    if dy~=0 or math.abs(dx)+math.abs(dz)~=1 then
        return false,"GPS SETUP: UNGUELTIGE RICHTUNG"
    end

    -- Rechtsvektor = 90 Grad rechts vom Vorwaertsvektor.
    local rightX=-dz
    local rightZ=dx

    gpsConfig={
        version=1,
        originX=wx0-padX()*rightX,
        originY=wy0,
        originZ=wz0-padX()*rightZ,
        rightX=rightX,rightZ=rightZ,
        forwardX=dx,forwardZ=dz,
        calibratedBy=os.getComputerID()
    }

    if not saveGpsConfig() then return false,"GPS CONFIG NICHT SPEICHERBAR" end

    -- Physisch stehen wir wieder exakt auf dem eigenen Pad und schauen in
    -- Quarry-Richtung. Interne Position wird hart synchronisiert.
    x=padX(); y=0; z=BASE_Z; dir=0
    saveState()
    return true
end

local function ensureGpsReadyAtStartup(forceBaseCalibration)
    if loadGpsConfig() and not forceBaseCalibration then return true end

    if forceBaseCalibration then
        local oldForce=FORCE_BASE_GPS_CALIBRATION
        FORCE_BASE_GPS_CALIBRATION=true
        statusMessage="GPS: BASIS-KALIBRIERUNG"
        sendStatus()
        local ok,err=calibrateGpsAtBase()
        FORCE_BASE_GPS_CALIBRATION=oldForce
        return ok,err
    end

    return calibrateGpsAtBase()
end

-- Exakte Kosten DERSELBEN Route, die goToOwnBasePad() wirklich faehrt:
-- Arbeitspunkt -> Quarry-Front -> eigene Segmentkante -> eigene Hoehen-Lane
-- -> Basisreihe -> eigener Basisplatz -> y=0.
local function returnDistanceFrom(px,py,pz)
    if not hasBase() then return math.huge end

    local ly=laneY()
    local sx=segmentMinX()

    return
        math.abs(pz-QUARRY_Z) +
        math.abs(px-sx) +
        math.abs(py-ly) +
        math.abs(QUARRY_Z-BASE_Z) +
        math.abs(sx-padX()) +
        math.abs(ly)
end

local function serviceDistanceFromPad()
    -- pad (serviceLevel,0,0) -> own lane -> corridor/service -> C.
    local ly=laneY()
    return math.abs(ly)+1+math.abs(padX()-SERVICE_X)+math.abs(ly-SERVICE_Y)
end

local function minimumSafeFuel(px,py,pz)
    return returnDistanceFrom(px,py,pz)+serviceDistanceFromPad()+RETURN_RESERVE+SERVICE_RESERVE
end

local function canSafelyContinue(extraMoves)
    if turtle.getFuelLevel()=="unlimited" then return true end
    return effectiveFuel() >= minimumSafeFuel(x,y,z)+(extraMoves or 1)
end

local function turnRight()
    turtle.turnRight();dir=(dir+1)%4;saveState()
end
local function turnLeft()
    turtle.turnLeft();dir=(dir+3)%4;saveState()
end
local function face(t)
    while dir~=t do
        local d=(t-dir)%4
        if d==1 then turnRight() elseif d==3 then turnLeft() else turnRight();turnRight() end
    end
end

local function updateForward()
    if dir==0 then z=z+1 elseif dir==1 then x=x+1 elseif dir==2 then z=z-1 else x=x-1 end
    moves=moves+1;saveState()
    if moves%STATUS_EVERY==0 then sendStatus() end
end

local function rawForward(digAllowed)
    if not burnCoalUntil(1) then return false,"NO_FUEL" end
    for _=1,MOVE_RETRIES do
        if turtle.forward() then updateForward();return true end
        if digAllowed then turtle.dig();turtle.attack() end
        sleep(0.05)
    end
    return false,"BLOCKED"
end
local function rawUp(digAllowed)
    if not burnCoalUntil(1) then return false,"NO_FUEL" end
    for _=1,MOVE_RETRIES do
        if turtle.up() then y=y-1;moves=moves+1;saveState();return true end
        if digAllowed then turtle.digUp();turtle.attackUp() end
        sleep(0.05)
    end
    return false,"BLOCKED"
end
local function rawDown(digAllowed)
    if not burnCoalUntil(1) then return false,"NO_FUEL" end
    for _=1,MOVE_RETRIES do
        if turtle.down() then y=y+1;moves=moves+1;saveState();return true end
        if digAllowed then turtle.digDown();turtle.attackDown() end
        sleep(0.05)
    end
    return false,"BLOCKED"
end

local function commandMatchesCurrent(cmd)
    if not cmd then return false end
    if cmd.command=="assign_job" or cmd.command=="set_base" then return true end
    if cmd.quarryId==nil or quarryId==nil then return true end
    return tonumber(cmd.quarryId)==tonumber(quarryId)
end

local function popCommand()
    local i=1
    while i<=#commandInbox do
        local e=commandInbox[i]
        table.remove(commandInbox,i)
        if commandMatchesCurrent(e.msg) then return e.sid,e.msg end
    end
    return nil,nil
end

local function receiveCommand(timeout)
    local sid,msg=popCommand()
    if msg then masterId=sid;return sid,msg end

    timeout=tonumber(timeout) or 0
    if timeout<=0 then return nil,nil end

    local deadline=os.clock()+timeout
    while os.clock()<deadline do
        sleep(0.05)
        sid,msg=popCommand()
        if msg then masterId=sid;return sid,msg end
    end
    return nil,nil
end

local function commandListener()
    while true do
        local _,sid,msg,protocol=os.pullEvent("rednet_message")
        if protocol==GPS_HOST_PROTOCOL and type(msg)=="table" and msg.type=="gps_host_heartbeat" then
            gpsHosts[tonumber(msg.computerID) or sid]={
                gpsBaseId=tonumber(msg.gpsBaseId),x=msg.x,y=msg.y,z=msg.z,lastSeen=os.clock()
            }
        elseif protocol==COMMAND_PROTOCOL and type(msg)=="table" and msg.type=="fleet_command" then
            if msg.command=="discover" then
                rednet.broadcast({
                    program=currentProgram(),
                    label=os.getComputerLabel(),
                    status=statusMessage,
                    fuel=turtle.getFuelLevel(),
                    coal=coalCount(),
                    effectiveFuel=effectiveFuel(),
                    x=x,y=y,z=z,dir=dir,
                    quarryId=quarryId,
                    worker=worker,
                    workers=workers,
                    serviceLevel=serviceLevel,
                    baseAssigned=baseAssigned,
                    activeJob=activeJob
                },REGISTRY_PROTOCOL)
            else
                table.insert(commandInbox,{sid=sid,msg=msg})
            end
        end
    end
end

local goToOwnBasePad, goPadToWork, requestService

local function waitPaused()
    paused=true
    if hardNotStop then
        -- Detailgrund nicht mit einem generischen PAUSIERT ueberschreiben.
        sendStatus()
    else
        setStatus("PAUSIERT")
    end
    while paused and activeJob and not abortRequested do
        local _,cmd=receiveCommand(2)
        if cmd then
            if cmd.command=="resume_job" then
                if hardNotStop then
                    setNotStop((notStopReason or "NOT-STOP").." | ZUR BASIS + NEUSTART")
                else
                    paused=false
                end
            elseif cmd.command=="back_to_base" then
                paused=false
                returning=true
                local okBase,baseErr=goToOwnBasePad()

                if okBase then
                    setStatus("PAUSIERT AN BASIS "..(serviceLevel+1))
                else
                    setStatus("BASIS FEHLER: "..tostring(baseErr or "UNBEKANNT"))
                end

                paused=true
            elseif cmd.command=="service_then_base" then
                paused=false
                local okBase,baseErr=goToOwnBasePad()

                if okBase then
                    local okService=requestService("manual",false)
                    if not okService then
                        setStatus("SERVICE+BASIS FEHLER")
                    end
                else
                    setStatus("SERVICE+BASIS FEHLER: "..tostring(baseErr or "UNBEKANNT"))
                end

                paused=true
            elseif cmd.command=="abort_job" then
                paused=false;abortRequested=true
            elseif cmd.command=="assign_job" then
                if tonumber(cmd.quarryId)==tonumber(quarryId) then
                    sendToMaster({type="job_ack",quarryId=quarryId,worker=worker,workers=workers,program=currentProgram(),label=os.getComputerLabel()})
                else
                    pendingJob=cmd
                    pendingJobSender=masterId
                    paused=false
                end
            end
        end
        sendStatus()
    end
    if not abortRequested then setStatus("Mining") end
end

local function pollControl()
    local _,cmd=receiveCommand(0)
    if not cmd then return true end

    if cmd.command=="assign_job" then
        if tonumber(cmd.quarryId)==tonumber(quarryId) then
            sendToMaster({type="job_ack",quarryId=quarryId,worker=worker,workers=workers,program=currentProgram(),label=os.getComputerLabel()})
            return true
        end
        pendingJob=cmd
        pendingJobSender=masterId
        setStatus("NEUER JOB EMPFANGEN")
        return false
    elseif cmd.command=="pause_job" then
        waitPaused()
        return not abortRequested
    elseif cmd.command=="resume_job" then
        paused=false
        return true
    elseif cmd.command=="back_to_base" then
        returning=true
        local okBase,baseErr=goToOwnBasePad()

        if not okBase then
            returning=false
            setStatus("BASIS FEHLER: "..tostring(baseErr or "UNBEKANNT"))
            paused=true
            return false
        end

        setStatus("PAUSIERT AN BASIS "..(serviceLevel+1))
        paused=true
        waitPaused()

        if activeJob and not abortRequested then
            local okWork,workErr=goPadToWork()
            if not okWork then
                setStatus("RUECKKEHR ARBEIT FEHLER: "..tostring(workErr or "UNBEKANNT"))
                paused=true
                returning=false
                return false
            end
        end

        returning=false
        return not abortRequested
    elseif cmd.command=="service_then_base" then
        returning=true
        local okBase,baseErr=goToOwnBasePad()

        if not okBase then
            returning=false
            setStatus("SERVICE+BASIS FEHLER: "..tostring(baseErr or "UNBEKANNT"))
            paused=true
            return false
        end

        local okService=requestService("manual",false)
        if not okService then
            returning=false
            setStatus("SERVICE+BASIS FEHLER")
            paused=true
            return false
        end

        setStatus("PAUSIERT AN BASIS "..(serviceLevel+1))
        paused=true
        waitPaused()

        if activeJob and not abortRequested then
            local okWork,workErr=goPadToWork()
            if not okWork then
                setStatus("RUECKKEHR ARBEIT FEHLER: "..tostring(workErr or "UNBEKANNT"))
                paused=true
                returning=false
                return false
            end
        end

        returning=false
        return not abortRequested
    elseif cmd.command=="abort_job" then
        abortRequested=true
        returning=true
        goToOwnBasePad()
        activeJob=false
        setStatus("ABGEBROCHEN - BASIS")
        deleteSave()
        return false
    end
    return true
end

local function moveForward(digAllowed)
    if not returning then
        if not pollControl() then return false end
        if not canSafelyContinue(1) then return false,"FUEL_GUARD" end
    end
    return rawForward(digAllowed)
end
local function moveUp(digAllowed)
    if not returning then
        if not pollControl() then return false end
        if not canSafelyContinue(1) then return false,"FUEL_GUARD" end
    end
    return rawUp(digAllowed)
end
local function moveDown(digAllowed)
    if not returning then
        if not pollControl() then return false end
        if not canSafelyContinue(1) then return false,"FUEL_GUARD" end
    end
    return rawDown(digAllowed)
end

local function moveX(tx,digAllowed)
    if x<tx then face(1); while x<tx do local ok,e=moveForward(digAllowed);if not ok then return false,e end end
    elseif x>tx then face(3); while x>tx do local ok,e=moveForward(digAllowed);if not ok then return false,e end end end
    return true
end
local function moveZ(tz,digAllowed)
    if z<tz then face(0); while z<tz do local ok,e=moveForward(digAllowed);if not ok then return false,e end end
    elseif z>tz then face(2); while z>tz do local ok,e=moveForward(digAllowed);if not ok then return false,e end end end
    return true
end
local function moveY(ty,digAllowed)
    while y<ty do local ok,e=moveDown(digAllowed);if not ok then return false,e end end
    while y>ty do local ok,e=moveUp(digAllowed);if not ok then return false,e end end
    return true
end

goToOwnBasePad=function()
    if not hasBase() then
        setStatus("RUECKKEHR FEHLER: KEINE BASIS")
        return false,"NO_BASE"
    end

    if x==padX() and y==0 and z==BASE_Z then
        returning=false
        setStatus("AN BASIS "..(serviceLevel+1))
        saveState()
        return true
    end

    returning=true
    setStatus("RUECKKEHR BASIS "..(serviceLevel+1))

    -- Exakt die geplante Route + kleine echte Reserve.
    local routeFuel=returnDistanceFrom(x,y,z)
    local required=routeFuel+RETURN_RESERVE

    -- Erst alle mitgefuehrte Kohle als potentielle Reserve beruecksichtigen.
    if effectiveFuel()<required then
        setStatus(
            "RUECKKEHR STOP: FUEL "..math.floor(effectiveFuel())..
            " / "..math.floor(required)
        )
        returning=false
        return false,"NOT_ENOUGH_RETURN_FUEL"
    end

    -- Nur so viel verbrennen, dass jeder Schritt sicher ausgefuehrt werden kann.
    if not burnCoalUntil(math.min(required,math.max(1,routeFuel))) then
        setStatus("RUECKKEHR FEHLER: FUEL NICHT NUTZBAR")
        returning=false
        return false,"NO_USABLE_FUEL"
    end

    -- 1) Innerhalb des EIGENEN Segments zur Quarry-Front.
    -- dig=true: Kies/Gravel oder ein Mob darf die Rueckkehr nicht blockieren.
    local ok,e=moveZ(QUARRY_Z,true)
    if not ok then
        setStatus("RUECKKEHR FEHLER Z: "..tostring(e))
        returning=false
        return false,e
    end

    -- 2) Auf der Front nur bis zur eigenen Segmentkante.
    ok,e=moveX(segmentMinX(),true)
    if not ok then
        setStatus("RUECKKEHR FEHLER X: "..tostring(e))
        returning=false
        return false,e
    end

    -- 3) Auf die eigene Transit-Lane.
    local ly=laneY()
    ok,e=moveY(ly,false)
    if not ok then
        setStatus("RUECKKEHR FEHLER LANE: "..tostring(e))
        returning=false
        return false,e
    end

    -- 4) Entlang der geschuetzten Transitroute zur Basisreihe.
    ok,e=moveZ(BASE_Z,false)
    if not ok then
        setStatus("RUECKKEHR FEHLER TRANSIT: "..tostring(e))
        returning=false
        return false,e
    end

    -- 5) Ausschliesslich zum explizit zugeordneten Basisplatz.
    ok,e=moveX(padX(),false)
    if not ok then
        setStatus("RUECKKEHR FEHLER BASIS-X: "..tostring(e))
        returning=false
        return false,e
    end

    ok,e=moveY(0,false)
    if not ok then
        setStatus("RUECKKEHR FEHLER BASIS-Y: "..tostring(e))
        returning=false
        return false,e
    end

    -- Interne Position hart auf den bekannten Basisplatz synchronisieren.
    x=padX()
    y=0
    z=BASE_Z
    face(0)

    returning=false
    setStatus("AN BASIS "..(serviceLevel+1))
    saveState()
    return true
end

local function goPadToService()
    returning=true
    local ly=laneY()
    local need=serviceDistanceFromPad()+5
    if not burnCoalUntil(need) then return false,"NO_FUEL_SERVICE" end
    local ok,e=moveY(ly,false);if not ok then return false,e end
    ok,e=moveZ(CORRIDOR_Z,false);if not ok then return false,e end
    ok,e=moveX(SERVICE_X,false);if not ok then return false,e end
    ok,e=moveY(SERVICE_Y,false);if not ok then return false,e end
    face(0)
    returning=false
    return true
end

local function goServiceToPad()
    returning=true
    local ly=laneY()
    local ok,e=moveY(ly,false);if not ok then return false,e end
    ok,e=moveX(padX(),false);if not ok then return false,e end
    ok,e=moveZ(BASE_Z,false);if not ok then return false,e end
    ok,e=moveY(0,false);if not ok then return false,e end
    face(0);returning=false
    return true
end

local function dumpInventory()
    -- At C, facing +Z. Output chest is behind C according to layout.
    face(2)
    for s=1,15 do
        turtle.select(s)
        local d=turtle.getItemDetail()
        if d and not isCoal(d) then turtle.drop() end
    end
    turtle.select(1);face(0)
end

local function refillCoal()
    -- Coal chest is left of C => west/x-1, while facing +Z.
    face(3)
    turtle.select(FUEL_SLOT)
    while turtle.getItemCount(FUEL_SLOT)<64 do
        local before=turtle.getItemCount(FUEL_SLOT)
        turtle.suck(64-before)
        if turtle.getItemCount(FUEL_SLOT)==before then break end
    end
    turtle.select(1);face(0)
end

requestService=function(reason,resumeAfter)
    local requestAt=0

    setStatus("WARTE AUF SERVICE: "..tostring(reason))

    while activeJob and not abortRequested do
        local nowClock=os.clock()

        -- Regelmaessig erneut anfragen. Das Control Center dedupliziert die Queue
        -- und sendet bei bereits gehaltener Freigabe das GRANTED erneut.
        if nowClock-requestAt>=3 then
            sendToMaster({
                type="service_request",
                quarryId=quarryId,
                reason=reason,
                resumeAfter=resumeAfter~=false
            })
            requestAt=nowClock
        end

        local _,cmd=receiveCommand(1)
        if cmd then
            if cmd.command=="service_granted" then
                setStatus("SERVICE FREIGEGEBEN")

                local ok,e=goPadToService()
                if not ok then
                    sendToMaster({
                        type="service_failed",
                        quarryId=quarryId,
                        reason=tostring(e or "SERVICE_ROUTE")
                    })
                    setStatus("SERVICEWEG FEHLER: "..tostring(e))
                    return false
                end

                setStatus("SERVICE: ENTLEEREN")
                dumpInventory()

                setStatus("SERVICE: TANKEN")
                refillCoal()

                burnCoalUntil(math.max(300,minimumSafeFuel(padX(),0,BASE_Z)))

                setStatus("SERVICE: ZUR BASIS")
                ok,e=goServiceToPad()
                if not ok then
                    sendToMaster({
                        type="service_failed",
                        quarryId=quarryId,
                        reason=tostring(e or "RETURN_PAD")
                    })
                    setStatus("SERVICE-RUECKWEG FEHLER: "..tostring(e))
                    return false
                end

                sendToMaster({type="service_done",quarryId=quarryId})

                if resumeAfter~=false then
                    setStatus("SERVICE FERTIG")
                else
                    setStatus("SERVICE FERTIG - BASIS "..(serviceLevel+1))
                end
                return true

            elseif cmd.command=="abort_job" then
                abortRequested=true
                return false

            elseif cmd.command=="assign_job" then
                if tonumber(cmd.quarryId)==tonumber(quarryId) then
                    sendToMaster({
                        type="job_ack",
                        quarryId=quarryId,
                        worker=worker,
                        workers=workers,
                        program=currentProgram(),
                        label=os.getComputerLabel()
                    })
                else
                    pendingJob=cmd
                    pendingJobSender=masterId
                    setStatus("NEUER JOB EMPFANGEN")
                    return false
                end

            elseif cmd.command=="back_to_base" then
                setStatus("AN BASIS / SERVICE WARTET")

            elseif cmd.command=="pause_job" then
                paused=true
                setStatus("PAUSIERT - SERVICE WARTET")
            end
        end

        sendStatus()
    end

    return false
end

goPadToWork=function()
    if not activeJob then return false,"NO_ACTIVE_JOB" end
    if not hasBase() then return false,"NO_BASE" end

    if x~=padX() or y~=0 or z~=BASE_Z then
        return false,
            "NICHT_AN_BASIS: X"..tostring(x)..
            " Y"..tostring(y)..
            " Z"..tostring(z)
    end

    local ly=laneY()

    local function requiredFuel()
        local outbound=
            math.abs(ly)+
            math.abs(QUARRY_Z-BASE_Z)+
            math.abs(quarryStartX()-padX())+
            math.abs(workY-ly)+
            math.abs(workZ-QUARRY_Z)+
            math.abs(workX-quarryStartX())

        return outbound+minimumSafeFuel(workX,workY,workZ)+5
    end

    returning=true
    setStatus("RUECKKEHR ZUR ARBEIT")

    local targetNeed=requiredFuel()

    -- Zu wenig Fuel an der Basis ist KEIN NOT-STOP.
    -- Erst Service/Tanken, danach erneut zur Arbeit.
    if effectiveFuel()<targetNeed then
        returning=false
        setStatus(
            "ZU WENIG FUEL - SERVICE "..math.floor(effectiveFuel())..
            "/"..math.floor(targetNeed)
        )

        if not requestService("resume_fuel",false) then
            return false,"SERVICE_FUEL_FEHLER"
        end

        x=padX()
        y=0
        z=BASE_Z
        dir=0
        saveState()

        targetNeed=requiredFuel()
        if effectiveFuel()<targetNeed then
            return false,
                "FUEL_NACH_SERVICE: "..tostring(math.floor(effectiveFuel()))..
                " < "..tostring(math.floor(targetNeed))
        end

        returning=true
        setStatus("FUEL OK - RUECKKEHR ZUR ARBEIT")
    end

    if not burnCoalUntil(targetNeed) then
        returning=false
        return false,
            "FUEL_NICHT_NUTZBAR: "..tostring(fuelLevel())..
            "/"..tostring(math.floor(targetNeed))
    end

    local ok,e=moveY(ly,false)
    if not ok then returning=false; return false,"RUECKWEG LANE: "..tostring(e or "UNBEKANNT") end

    ok,e=moveZ(QUARRY_Z,false)
    if not ok then returning=false; return false,"RUECKWEG FRONT: "..tostring(e or "UNBEKANNT") end

    ok,e=moveX(quarryStartX(),false)
    if not ok then returning=false; return false,"RUECKWEG SEGMENT: "..tostring(e or "UNBEKANNT") end

    ok,e=moveY(workY,false)
    if not ok then returning=false; return false,"RUECKWEG TIEFE: "..tostring(e or "UNBEKANNT") end

    ok,e=moveZ(workZ,false)
    if not ok then returning=false; return false,"RUECKWEG Z: "..tostring(e or "UNBEKANNT") end

    ok,e=moveX(workX,false)
    if not ok then returning=false; return false,"RUECKWEG X: "..tostring(e or "UNBEKANNT") end

    face(workDir)
    returning=false
    setStatus("Mining")
    return true
end

local function expectedMiningPosition()
    local ex=segmentMinX()+currentRow-1
    local ez
    if currentRow%2==1 then
        ez=QUARRY_Z+currentColumn
    else
        ez=QUARRY_Z+length-currentColumn+1
    end
    local ey=startDepth+(currentPass-1)*3
    expectedX,expectedY,expectedZ=ex,ey,ez
    return ex,ey,ez
end

local function checkCompletedPassGps()
    local ex,ey,ez=expectedMiningPosition()
    gpsPassCheckAt=os.epoch and os.epoch("utc") or math.floor(os.clock()*1000)

    if not gpsConfig and not loadGpsConfig() then
        gpsPassCheck="GPS NICHT KALIBRIERT - STATE WEITER"
        gpsLastError="GPS NICHT KALIBRIERT"
        sendStatus()
        return true
    end

    local lx,ly,lz=gpsLocateLocal()
    if lx==nil then
        gpsPassCheck="GPS TEMPORAER NICHT VERFUEGBAR - STATE WEITER"
        sendStatus()
        return true
    end

    if x~=ex or y~=ey or z~=ez then
        gpsPassCheck=("STATE!=EXPECTED S %d,%d,%d E %d,%d,%d"):format(x,y,z,ex,ey,ez)
        setNotStop("NOT-STOP PASS-STATE ABWEICHUNG")
        return false
    end

    if lx~=ex or ly~=ey or lz~=ez then
        -- STATE stimmt exakt mit dem mathematisch erwarteten Pass-Endpunkt.
        -- In diesem Fall ist ein konstanter GPS-Versatz sehr wahrscheinlich
        -- eine alte/falsch gesetzte GPS-Origin und KEIN echter Fahrfehler.
        -- GPS deshalb auf den sicheren Pass-Endpunkt neu ankern und sofort
        -- nochmals pruefen, statt die Turtle dauerhaft in NOT-STOP zu schicken.
        local oldLx,oldLy,oldLz=lx,ly,lz
        local rok,rerr=reanchorGpsConfigToKnownLocal(ex,ey,ez)

        if rok then
            lx,ly,lz=gpsLocateLocal()
        end

        if rok and lx==ex and ly==ey and lz==ez then
            gpsPassCheck=("GPS OFFSET KORRIGIERT %d,%d,%d -> %d,%d,%d"):format(
                oldLx,oldLy,oldLz,ex,ey,ez
            )
            gpsLastError=nil
            sendStatus()
            return true
        end

        gpsPassCheck=("GPS!=EXPECTED G %d,%d,%d E %d,%d,%d | %s"):format(
            oldLx,oldLy,oldLz,ex,ey,ez,tostring(rerr or "RE-ANCHOR FEHLER")
        )
        setNotStop("NOT-STOP PASS-GPS ABWEICHUNG")
        return false
    end

    gpsPassCheck="OK"
    gpsLastError=nil
    sendStatus()
    return true
end

local function isSafetyStatus(s)
    s=tostring(s or "")
    return s:find("SEGMENT",1,true)~=nil
        or s:find("REIHENWECHSEL",1,true)~=nil
end

local function gpsSyncPosition()
    local lx,ly,lz=gpsLocateLocal()
    if lx==nil then return false,gpsLastError or "GPS FEHLER" end
    x,y,z=lx,ly,lz
    saveState()
    return true
end

local function probeAndSetDirectionAtBase()
    if not gpsConfig then return false,"GPS CONFIG FEHLT" end
    if not hasBase() or x~=padX() or y~=0 or z~=BASE_Z then
        return false,"NICHT AN BASIS"
    end
    if not burnCoalUntil(2) then return false,"ZU WENIG FUEL" end

    local wx0,wy0,wz0=gpsLocateWorld(GPS_TIMEOUT)
    if not wx0 then return false,"GPS NICHT VERFUEGBAR" end
    if not turtle.forward() then return false,"RICHTUNGSPROBE BLOCKIERT" end
    sleep(0.15)
    local wx1,wy1,wz1=gpsLocateWorld(GPS_TIMEOUT)
    local backOk=turtle.back()
    if not backOk then return false,"RICHTUNGSPROBE RUECKWEG BLOCKIERT" end
    if not wx1 then return false,"RICHTUNGSPROBE OHNE GPS" end

    local dx=roundCoord(wx1-wx0)
    local dz=roundCoord(wz1-wz0)
    local detected=localDirFromWorldStep(dx,dz)
    if detected==nil then return false,"RICHTUNG NICHT PLAUSIBEL" end

    dir=detected
    x=padX();y=0;z=BASE_Z
    saveState()
    return true
end

local function startupGpsRecovery()
    local ok,err=ensureGpsReadyAtStartup()
    if not ok then
        gpsLastError=tostring(err)
        setNotStop("NOT-STOP GPS: "..tostring(err))
        paused=true
        return false
    end

    local lx,ly,lz=gpsLocateLocal()
    if lx==nil then
        setNotStop("NOT-STOP GPS: POSITION NICHT BESTIMMBAR")
        paused=true
        return false
    end

    -- Fall 1: Turtle steht physisch auf ihrem eigenen Basisplatz. Das ist
    -- der sichere manuelle Recovery-Fall nach Abbauen/Zuruecksetzen.
    if hasBase() and lx==padX() and ly==0 and lz==BASE_Z then
        x,y,z=lx,ly,lz
        local dok,derr=probeAndSetDirectionAtBase()
        if not dok then
            setNotStop("NOT-STOP GPS RICHTUNG: "..tostring(derr))
            paused=true
            return false
        end

        if dir~=0 then
            setNotStop("NOT-STOP: BASIS FALSCHE RICHTUNG")
            paused=true
            return false
        end

        hardNotStop=false
        notStopReason=nil
        paused=false
        saveState()
        setStatus("GPS: BASIS ERKANNT")

        if activeJob and (x~=workX or y~=workY or z~=workZ) then
            local wok,werr=goPadToWork()
            if not wok then
                setNotStop("NOT-STOP RUECKKEHR ARBEIT: "..tostring(werr or "UNBEKANNT"))
                paused=true
                return false
            end
        end
        return true
    end

    -- Fall 2: Position stimmt exakt mit dem gespeicherten Standort ueberein.
    -- Dann wurde die Turtle nicht manuell umgesetzt; gespeicherte Richtung
    -- bleibt gueltig.
    if lx==x and ly==y and lz==z then
        hardNotStop=false
        notStopReason=nil
        setStatus("GPS: POSITION BESTAETIGT")
        return true
    end

    -- Fall 3: GPS sieht exakt den letzten Arbeitspunkt. Wir koennen den
    -- Positionsdrift korrigieren; workDir ist der zuletzt gespeicherte Blick.
    if lx==workX and ly==workY and lz==workZ then
        x,y,z=lx,ly,lz
        dir=workDir
        hardNotStop=false
        notStopReason=nil
        paused=false
        saveState()
        setStatus("GPS: ARBEITSPUNKT SYNCHRONISIERT")
        return true
    end

    -- Alles andere ist absichtlich ein echter Not-Stopp. GPS kennt zwar die
    -- Position, aber wir koennen Fortschritt/Reihe/Richtung nicht sicher zuordnen.
    x,y,z=lx,ly,lz
    saveState()
    setNotStop("NOT-STOP: POSITION UNBEKANNT X"..lx.." Y"..ly.." Z"..lz)
    paused=true
    return false
end

local function attemptGpsSafetyRecovery(faultStatus)
    if gpsRecoveryAttempts>=GPS_MAX_RECOVERY_ATTEMPTS then
        setNotStop("NOT-STOP: RECOVERY LIMIT - "..tostring(faultStatus))
        paused=true
        return false
    end
    gpsRecoveryAttempts=gpsRecoveryAttempts+1

    if not gpsConfig and not loadGpsConfig() then
        setNotStop("NOT-STOP: GPS NICHT KALIBRIERT")
        paused=true
        return false
    end

    local lx,ly,lz=gpsLocateLocal()
    if lx==nil then
        setNotStop("NOT-STOP: GPS NICHT VERFUEGBAR")
        paused=true
        return false
    end

    -- Auto-Recovery nur, wenn GPS exakt zu Reihe/Spalte/Pass passt. Stimmen
    -- physische Position und Fortschrittszustand nicht ueberein, darf die
    -- Turtle NICHT auf Verdacht fahren.
    local ex,ey,ez=expectedMiningPosition()
    if lx~=ex or ly~=ey or lz~=ez then
        x,y,z=lx,ly,lz
        saveState()
        setNotStop(("NOT-STOP STATE!=GPS GPS %d,%d,%d EXP %d,%d,%d"):format(
            lx,ly,lz,ex,ey,ez
        ))
        paused=true
        return false
    end

    if not insideSegment(lx,lz) then
        setNotStop("NOT-STOP: GPS AUSSERHALB SEGMENT")
        paused=true
        return false
    end

    -- GPS bestaetigt die echte Position: interne Koordinaten korrigieren.
    x,y,z=lx,ly,lz
    saveState()
    setStatus("GPS RECOVERY: POSITION OK - BASIS")

    local bok,berr=goToOwnBasePad()
    if not bok then
        setNotStop("NOT-STOP GPS BASIS: "..tostring(berr or "UNBEKANNT"))
        paused=true
        return false
    end

    local wok,werr=goPadToWork()
    if not wok then
        setNotStop("NOT-STOP GPS ARBEIT: "..tostring(werr or "UNBEKANNT"))
        paused=true
        return false
    end

    hardNotStop=false
    notStopReason=nil
    setStatus("GPS RECOVERY ERFOLGREICH")
    return true
end

local function checkpoint()
    workX,workY,workZ,workDir=x,y,z,dir
    saveState();sendStatus()
end

local function ensureFuelOrService()
    collectCoal()
    if canSafelyContinue(2) then
        -- Burn only enough so next movement itself has internal fuel.
        burnCoalUntil(1)
        return true
    end

    setStatus("FUEL-GUARD: RUECKKEHR")
    if not goToOwnBasePad() then return false end
    if not requestService("fuel",true) then return false end
    return goPadToWork()
end

local function inventoryFull()
    -- Keep slot 16 reserved for fuel.
    for s=1,15 do if turtle.getItemCount(s)==0 then return false end end
    return true
end

local function maintenance()
    if not pollControl() then return false end
    if inventoryFull() then
        checkpoint()
        if not goToOwnBasePad() then return false end
        if not requestService("inventory",true) then return false end
        return goPadToWork()
    end
    return ensureFuelOrService()
end

local function mineCellForward()
    if not maintenance() then return false end

    local nx,nz=nextForwardPosition()

    -- Absoluter Schutz: Mining darf niemals das eigene Rechteck verlassen.
    if not insideSegment(nx,nz) then
        setStatus(("SEGMENT-GRENZE! X%d..%d Z%d..%d"):format(
            segmentMinX(),segmentMaxX(),segmentMinZ(),segmentMaxZ()
        ))
        return false,"SEGMENT_BOUNDARY"
    end

    local ok,e=moveForward(true)
    if not ok and e=="FUEL_GUARD" then
        if not ensureFuelOrService() then return false end

        nx,nz=nextForwardPosition()
        if not insideSegment(nx,nz) then
            setStatus("SEGMENT-GRENZE NACH SERVICE")
            return false,"SEGMENT_BOUNDARY"
        end
        ok,e=moveForward(true)
    end

    if not ok then
        setStatus("FEHLER BEWEGUNG: "..tostring(e))
        return false
    end

    while turtle.detectUp() do turtle.digUp();sleep(0.02) end
    while turtle.detectDown() do turtle.digDown();sleep(0.02) end

    done=math.min(total,done+math.min(3,miningDepth-(currentPass-1)*3))
    checkpoint()
    return true
end

local function runPass()
    -- Jeder Worker faehrt ausschliesslich sein Rechteck:
    -- X = segmentMinX..segmentMaxX, Z = segmentMinZ..segmentMaxZ.
    while currentRow<=width do
        -- Nach Resume kann der gespeicherte Zustand bereits exakt am letzten
        -- Block eines fertigen Passes stehen. Dann NICHT noch einmal drehen
        -- oder einen weiteren Mining-Schritt vorbereiten.
        if currentRow>=width and currentColumn>=length then
            expectedMiningPosition()
            return true
        end

        local expectedX=segmentMinX()+currentRow-1
        if x~=expectedX then
            setStatus("SEGMENTFEHLER X: "..x.." erwartet "..expectedX)
            return false
        end

        local forwardDir=(currentRow%2==1) and 0 or 2
        face(forwardDir)

        -- Erste Zelle der ersten Reihe liegt direkt einen Block hinter der Frontlinie.
        if currentRow==1 and currentColumn==0 then
            while currentColumn<length do
                if not mineCellForward() then return false end
                currentColumn=currentColumn+1
            end
        else
            -- Nach dem seitlichen Wechsel stehen wir bereits auf der ersten
            -- Zelle der neuen Reihe. Daher fehlen nur noch length-1 Schritte.
            while currentColumn<length do
                if not mineCellForward() then return false end
                currentColumn=currentColumn+1
            end
        end

        if currentRow>=width then return true end

        -- Seitlicher Reihenwechsel bleibt garantiert innerhalb des X-Segments.
        local nextX=expectedX+1
        if nextX>segmentMaxX() then
            setStatus("SEGMENT-GRENZE BEIM REIHENWECHSEL")
            return false
        end

        if forwardDir==0 then turnRight() else turnLeft() end

        -- Der seitliche Schritt ist ebenfalls eine Mining-Zelle der naechsten Reihe,
        -- aber nur wenn Z bereits innerhalb des erlaubten Laengenbereichs liegt.
        local nx,nz=nextForwardPosition()
        if nx~=nextX or not insideSegment(nx,nz) then
            setStatus("SEGMENTFEHLER REIHENWECHSEL")
            return false
        end

        local ok,e=moveForward(true)
        if not ok then
            setStatus("REIHENWECHSEL FEHLER: "..tostring(e))
            return false
        end
        while turtle.detectUp() do turtle.digUp();sleep(0.02) end
        while turtle.detectDown() do turtle.digDown();sleep(0.02) end
        done=math.min(total,done+math.min(3,miningDepth-(currentPass-1)*3))

        currentRow=currentRow+1
        currentColumn=1

        if forwardDir==0 then turnRight() else turnLeft() end
        checkpoint()
    end
    return true
end

local function nextPass()
    local targetX=segmentMinX()
    local targetY=y+3

    -- Erst innerhalb des eigenen Segments bis zur Frontlinie zurueck.
    local transitionDistance=math.abs(z-QUARRY_Z)+math.abs(x-targetX)+3
    local need=transitionDistance+minimumSafeFuel(targetX,targetY,QUARRY_Z)+5

    if effectiveFuel()<need then
        checkpoint()
        if not goToOwnBasePad() then return false end
        if not requestService("fuel_passwechsel",true) then return false end
        if not goPadToWork() then return false end
        need=transitionDistance+minimumSafeFuel(targetX,targetY,QUARRY_Z)+5
        if effectiveFuel()<need then return false end
    end
    if not burnCoalUntil(1) then return false end

    returning=true

    -- Keine Querfahrt durch fremde Segmente: Z zuerst zur Front,
    -- dann X auf die eigene Segment-Startspalte.
    local ok,e=moveZ(QUARRY_Z,false)
    if not ok then returning=false; return false,e end
    ok,e=moveX(targetX,false)
    if not ok then returning=false; return false,e end

    face(0)
    for _=1,3 do
        local okd=rawDown(true)
        if not okd then returning=false; return false end
    end

    currentPass=currentPass+1
    currentRow=1
    currentColumn=0
    returning=false
    checkpoint()
    return true
end

local function validateJob(c)
    local L=tonumber(c.length) or 0
    local TW=tonumber(c.totalWidth) or 0
    local W=tonumber(c.width) or 0
    local O=tonumber(c.offset) or -1
    local SD=tonumber(c.startDepth) or -1
    local MD=tonumber(c.miningDepth) or 0
    local WK=tonumber(c.worker) or 0
    local WKS=tonumber(c.workers) or 0
    if L<1 then return false,"Laenge muss >=1 sein" end
    if TW<1 or W<1 then return false,"Breite muss >=1 sein" end
    if O<0 or O+W>TW then return false,"Ungueltiger Worker-Bereich" end
    if SD<0 or MD<1 then return false,"Tiefe ungueltig" end
    if WK<1 or WKS<1 or WKS>8 or WK>WKS then return false,"Worker ungueltig" end
    if not hasBase() then return false,"Basis nicht zugeordnet" end
    return true
end

local function applyJobConfig(c,sender)
    masterId=sender
    quarryId=tonumber(c.quarryId)
    quarryName=c.quarryName or ("Quarry "..tostring(quarryId))
    length=tonumber(c.length) or 0
    totalWidth=tonumber(c.totalWidth) or 0
    width=tonumber(c.width) or 0
    offset=tonumber(c.offset) or 0
    startDepth=tonumber(c.startDepth) or 0
    miningDepth=tonumber(c.miningDepth) or 0
    worker=tonumber(c.worker) or 1
    workers=tonumber(c.workers) or 1
    gpsBaseId=tonumber(c.gpsBaseId) or tonumber(quarryId) or 1

    local assignedBase=tonumber(c.serviceLevel)
    if assignedBase and assignedBase>=0 and assignedBase<=7 then
        serviceLevel=assignedBase
        baseAssigned=true
        saveBase()
    end
end

local function rejectJobStart(reason,statusPrefix)
    activeJob=false
    paused=false
    abortRequested=false
    returning=false
    statusMessage=(statusPrefix or "STARTFEHLER")..": "..tostring(reason)
    sendStatus()
    sendToMaster({
        type="job_start_failed",
        quarryId=quarryId,
        reason=tostring(reason)
    })
    deleteSave()
    return false
end

local function resetFreshJobState()
    totalPasses=math.ceil(miningDepth/3)
    total=length*width*miningDepth
    done=0
    moves=0
    currentPass=1
    currentRow=1
    currentColumn=0

    x=padX()
    y=0
    z=BASE_Z
    dir=0

    activeJob=true
    abortRequested=false
    paused=false
    hardNotStop=false
    notStopReason=nil

    workX=x
    workY=y
    workZ=z
    workDir=dir

    deleteSave()
    saveState()
end

local function verifyGpsAtFreshStart()
    setStatus("GPS: STARTPRUEFUNG")

    local gpsOk,gpsErr=ensureGpsReadyAtStartup()
    if not gpsOk then
        return false,tostring(gpsErr or "GPS NICHT BEREIT")
    end

    local glx,gly,glz=gpsLocateLocal()
    if glx==nil then
        return false,"GPS POSITION NICHT VERFUEGBAR"
    end

    if glx~=padX() or gly~=0 or glz~=BASE_Z then
        -- Neuer Job startet definitionsgemaess am zugewiesenen Basisplatz.
        -- Eine alte GPS-Origin darf den Start nicht mehr unnoetig blockieren.
        local rok,rerr=reanchorGpsConfigToKnownLocal(padX(),0,BASE_Z)
        if not rok then
            return false,"GPS Basis-Offset nicht korrigierbar: "..tostring(rerr)
        end

        glx,gly,glz=gpsLocateLocal()
        if glx~=padX() or gly~=0 or glz~=BASE_Z then
            return false,"GPS meldet trotz Korrektur nicht den eigenen Basisplatz"
        end
    end

    x=padX()
    y=0
    z=BASE_Z
    dir=0
    saveState()
    return true
end

local function sendJobAck()
    sendToMaster({
        type="job_ack",
        quarryId=quarryId,
        worker=worker,
        workers=workers,
        program=currentProgram(),
        label=os.getComputerLabel()
    })
end

local function startFuelRequirement()
    local outbound=
        math.abs(laneY())+
        math.abs(QUARRY_Z-BASE_Z)+
        math.abs(quarryStartX()-padX())+
        startDepth

    return outbound + minimumSafeFuel(quarryStartX(),startDepth,QUARRY_Z) + 20
end

local function ensureFreshStartFuel()
    local initialNeed=startFuelRequirement()

    if effectiveFuel()<initialNeed then
        setStatus("START: TANKEN / SERVICE")
        if not requestService("job_start_fuel",false) then
            return false,"Service nicht abgeschlossen"
        end
        initialNeed=startFuelRequirement()
    end

    if effectiveFuel()<initialNeed then
        return false,"Fuel+Kohle reichen trotz Service nicht"
    end

    if not burnCoalUntil(1) then
        return false,"Kein nutzbarer Fuel"
    end

    return true
end

local function failStartMove(moveErr)
    returning=false
    activeJob=false
    setStatus("STARTWEG FEHLER: "..tostring(moveErr))
    sendToMaster({
        type="job_start_failed",
        quarryId=quarryId,
        reason=tostring(moveErr)
    })
    deleteSave()
    return false
end

local function moveFreshJobToMiningStart()
    setStatus(("START SEGMENT X%d..%d Z%d..%d"):format(
        segmentMinX(),segmentMaxX(),segmentMinZ(),segmentMaxZ()
    ))

    returning=true

    local okMove,moveErr=moveY(laneY(),false)
    if not okMove then return failStartMove(moveErr) end

    okMove,moveErr=moveZ(QUARRY_Z,false)
    if not okMove then return failStartMove(moveErr) end

    okMove,moveErr=moveX(quarryStartX(),false)
    if not okMove then return failStartMove(moveErr) end

    okMove,moveErr=moveY(0,false)
    if not okMove then return failStartMove(moveErr) end

    x=segmentMinX()
    z=QUARRY_Z
    face(0)

    for _=1,startDepth do
        local okd=rawDown(true)
        if not okd then
            returning=false
            activeJob=false
            setStatus("STARTSCHACHT BLOCKIERT")
            sendToMaster({
                type="job_start_failed",
                quarryId=quarryId,
                reason="Startschacht blockiert"
            })
            deleteSave()
            return false
        end
    end

    returning=false
    checkpoint()
    setStatus("Mining")

    sendToMaster({
        type="job_started",
        quarryId=quarryId,
        worker=worker,
        workers=workers
    })

    return true
end

local function initializeJob(c,sender)
    applyJobConfig(c,sender)

    local ok,err=validateJob(c)
    if not ok then
        return rejectJobStart(err,"JOB ABGELEHNT")
    end

    resetFreshJobState()

    -- Die vom Control Center gewaehlte GPS-Station wurde in
    -- applyJobConfig() bereits als gpsBaseId uebernommen.
    --
    -- WICHTIG: Fuel/Service muss VOR der GPS-Startpruefung erfolgen.
    -- Die GPS-Kalibrierung kann eine Probe-Bewegung benoetigen.
    -- Bei Fuel 0 wuerde sie sonst faelschlich als GPS-Fehler abbrechen.
    setStatus("STARTVORBEREITUNG: FUEL / SERVICE")

    ok,err=ensureFreshStartFuel()
    if not ok then
        return rejectJobStart(err,"STARTFEHLER FUEL")
    end

    setStatus("GPS: STARTPRUEFUNG STATION "..tostring(gpsBaseId or "-"))

    ok,err=verifyGpsAtFreshStart()
    if not ok then
        return rejectJobStart(
            "GPS Station "..tostring(gpsBaseId or "-")..": "..tostring(err),
            "STARTFEHLER GPS"
        )
    end

    sendJobAck()
    setStatus("STARTVORBEREITUNG")

    return moveFreshJobToMiningStart()
end

local function switchToPendingJob()
    if not pendingJob then return false end

    local c=pendingJob
    local sid=pendingJobSender
    pendingJob=nil
    pendingJobSender=nil

    setStatus("JOBWECHSEL - RUECKKEHR BASIS")
    if activeJob then
        local ok=goToOwnBasePad()
        if not ok then
            pendingJob=c
            pendingJobSender=sid
            setStatus("JOBWECHSEL FEHLER - BASIS NICHT ERREICHT")
            paused=true
            return false
        end
    end

    activeJob=false
    paused=false
    abortRequested=false
    deleteSave()
    return initializeJob(c,sid)
end

local function finishJob()
    checkpoint()
    setStatus("FERTIG: RUECKKEHR")

    -- 1) Sicher zum eigenen Basisplatz.
    local ok,e=goToOwnBasePad()
    if not ok then
        setStatus("FERTIG ABER RUECKKEHR FEHLER: "..tostring(e))
        paused=true
        return false
    end

    -- 2) Entleeren + Fuel auffuellen + wieder auf eigenen Basisplatz.
    setStatus("FERTIG: ENTLEEREN")
    ok=requestService("finished",false)
    if not ok then
        setStatus("FERTIG ABER SERVICE FEHLER")
        paused=true
        return false
    end

    -- 3) Erst JETZT Abschluss melden.
    statusMessage="MINING ABGESCHLOSSEN - BASIS "..(serviceLevel+1)
    sendStatus()
    sendToMaster({
        type="job_finished",
        quarryId=quarryId,
        worker=worker,
        workers=workers
    })

    activeJob=false
    abortRequested=false
    paused=false
    returning=false

    quarryId=nil
    quarryName=nil
    length=0
    width=0
    totalWidth=0
    offset=0
    startDepth=0
    miningDepth=0
    worker=0
    workers=0
    total=0
    done=0
    currentPass=1
    totalPasses=0
    currentRow=1
    currentColumn=0

    deleteSave()

    statusMessage="IDLE - wartet auf Job"
    sendStatus()
    return true
end

local function waitForJob()
    activeJob=false
    while true do
        statusMessage="IDLE - wartet auf Job";sendStatus()
        local sid,c=receiveCommand(5)
        if c then
            if c.command=="set_base" then
                local l=tonumber(c.serviceLevel)
                if l and l>=0 and l<=7 then
                    masterId=sid;serviceLevel=l;baseAssigned=true;saveBase()
                    statusMessage="BASIS "..(l+1).." ZUGEORDNET";sendStatus()
                end
            elseif c.command=="assign_job" then
                masterId=sid
                if initializeJob(c,sid) then return true end
            end
        end
    end
end

local function registryHeartbeat()
    local gpsTick=0
    while true do
        gpsTick=gpsTick+3
        if gpsTick>=GPS_TELEMETRY_EVERY then
            gpsTick=0
            refreshGpsTelemetry(true)
        else
            refreshGpsTelemetry(false)
        end
        expectedMiningPosition()
        local msg={
            program=currentProgram(),
            label=os.getComputerLabel(),
            status=statusMessage,
            fuel=turtle.getFuelLevel(),
            coal=coalCount(),
            effectiveFuel=effectiveFuel(),
            x=x,y=y,z=z,dir=dir,
            quarryId=quarryId,
            worker=worker,
            workers=workers,
            length=length,workerWidth=width,currentColumn=currentColumn,
            serviceLevel=serviceLevel,
            baseAssigned=baseAssigned,
            activeJob=activeJob,
            gpsReady=gpsConfig~=nil,
            gpsError=gpsLastError,
            gpsBaseId=gpsBaseId,gpsHostCount=gpsHostCount(),
            gpsWorld=gpsLastWorld,gpsLocal=gpsLastLocal,gpsHome=gpsHome,
            gpsDistanceHome=gpsDistanceHome,gpsFuelHomeRequired=gpsFuelHomeRequired,
            gpsFuelHomeSafe=gpsFuelHomeSafe,gpsPassCheck=gpsPassCheck,gpsPassCheckAt=gpsPassCheckAt,
            expectedX=expectedX,expectedY=expectedY,expectedZ=expectedZ,
            workX=workX,workY=workY,workZ=workZ,workDir=workDir,currentColumn=currentColumn,
            gpsRecoveryAttempts=gpsRecoveryAttempts
        }

        -- Immer Broadcast statt nur an masterId. Dadurch entdeckt ein neu
        -- gestartetes/ersetztes Control Center die Turtle automatisch.
        rednet.broadcast(msg,REGISTRY_PROTOCOL)
        sleep(3)
    end
end

local function askIfStandingAtBase()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1,1)

    print("================================")
    print(" ATM10 QUARRY TURTLE v"..VERSION)
    print(" by "..CREATOR)
    print(" START / RECOVERY")
    print("================================")
    print("")
    print("GESPEICHERTER JOB GEFUNDEN.")
    print("")
    print("Steht die Turtle JETZT exakt")
    print("auf ihrem eigenen Basisplatz")
    print("und schaut Richtung Quarry?")
    print("")
    print("[J] JA  -> Basis setzen + zur Arbeit")
    print("[N] NEIN -> GPS prueft aktuelle Position")
    print("")
    print("Warte auf J oder N ...")

    while true do
        local ev,a=os.pullEvent()
        if ev=="char" then
            local ch=string.lower(tostring(a or ""))
            if ch=="j" or ch=="y" then
                return true
            elseif ch=="n" then
                return false
            end
        elseif ev=="key" then
            if a==keys.j or a==keys.y then
                return true
            elseif a==keys.n then
                return false
            end
        end
    end
end

local function startupFromConfirmedBase()
    if not hasBase() then
        setNotStop("NOT-STOP: KEINE BASIS ZUGEORDNET")
        return false
    end

    -- MANUELLE BASIS-BESTAETIGUNG:
    -- Wenn der Benutzer JA drueckt, gilt diese physische Position als
    -- autoritative Recovery-Position. GPS darf diesen Start NICHT blockieren.
    --
    -- Voraussetzung fuer JA:
    --   * Turtle steht exakt auf ihrem zugewiesenen Basisplatz
    --   * Turtle schaut Richtung Quarry
    --
    -- Fortschritt / workX/Y/Z / Reihe / Pass bleiben unveraendert.
    hardNotStop=false
    notStopReason=nil
    paused=false
    abortRequested=false
    returning=false
    gpsRecoveryAttempts=0
    gpsLastError=nil

    x=padX()
    y=0
    z=BASE_Z
    dir=0
    saveState()

    setStatus("BASIS BESTAETIGT - START ZUR ARBEIT")

    -- GPS jetzt aktiv auf den vom Benutzer bestaetigten Basisplatz ankern.
    -- Damit bleibt kein alter X/Z-Offset bis zum naechsten Pass-Check erhalten.
    -- Die Ausrichtung (right/forward) bleibt dabei unveraendert.
    if gpsConfig or loadGpsConfig() then
        local rok,rerr=reanchorGpsConfigToKnownLocal(padX(),0,BASE_Z)
        if rok then
            gpsLastError=nil
            setStatus("BASIS BESTAETIGT - GPS OFFSET SYNCHRON")
        else
            -- Manuelle Basisbestaetigung bleibt autoritativ; GPS ist Backup.
            gpsLastError="GPS WARNUNG RE-ANCHOR: "..tostring(rerr)
        end
    else
        -- Falls noch gar keine GPS-Konfiguration existiert, versuchen wir eine
        -- vollstaendige Kalibrierung, da die Turtle laut Benutzer an der Basis
        -- steht und Richtung Quarry schaut.
        local oldForce=FORCE_BASE_GPS_CALIBRATION
        FORCE_BASE_GPS_CALIBRATION=true
        local cok,cerr=calibrateGpsAtBase()
        FORCE_BASE_GPS_CALIBRATION=oldForce
        if not cok then
            gpsLastError="GPS WARNUNG KALIBRIERUNG: "..tostring(cerr)
        end
    end

    if activeJob and (x~=workX or y~=workY or z~=workZ) then
        local okWork,workErr=goPadToWork()
        if not okWork then
            setNotStop("NOT-STOP RUECKKEHR ARBEIT: "..tostring(workErr or "UNBEKANNT"))
            return false
        end
    elseif activeJob then
        setStatus("Mining")
    end

    return true
end

local function initializeWorkerRuntime()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1,1)
    print("================================")
    print(" ATM10 QUARRY TURTLE GESTARTET")
    print(" Version: v"..VERSION)
    print(" by "..CREATOR)
    print(" Computer ID: #"..os.getComputerID())
    print("================================")
    print("")
    print("Wireless Modem: "..tostring(modemName))
    print("Status: Initialisierung...")
    sleep(0.5)

    loadBase()
    loadGpsConfig()
    local resumed=loadState()

    refreshGpsTelemetry(true)
    print("")
    local hc=gpsHostCount()
    if gpsConfig and hc>=4 then
        term.setTextColor(colors.lime)
        print("GPS: OK | BASIS "..tostring(gpsBaseId or "-").." | "..hc.."/4")
    elseif gpsConfig then
        term.setTextColor(colors.yellow)
        print("GPS: AKTIV | BASIS "..tostring(gpsBaseId or "-").." | "..hc.."/4")
    else
        term.setTextColor(colors.red)
        print("GPS: NICHT BEREIT")
    end
    term.setTextColor(colors.white)

    if resumed then
        -- WICHTIG: Die Benutzerentscheidung kommt VOR jeder automatischen
        -- GPS-/NOT-STOP-Recovery. Ein alter gespeicherter NOT-STOP darf diese
        -- Abfrage nicht ueberspringen oder ueberschreiben.
        local atBase=askIfStandingAtBase()

        if atBase then
            -- Alten Pause-/NOT-STOP-Zustand sofort neutralisieren.
            hardNotStop=false
            notStopReason=nil
            paused=false
            abortRequested=false
            returning=false

            x=padX()
            y=0
            z=BASE_Z
            dir=0
            statusMessage="BASIS MANUELL BESTAETIGT"
            saveState()
            sendStatus()

            -- Danach erst den vorhandenen Recovery-Pfad ausfuehren.
            startupFromConfirmedBase()
        else
            hardNotStop=false
            notStopReason=nil
            setStatus("GESPEICHERTER JOB - GPS PRUEFUNG")
            startupGpsRecovery()
        end
    else
        waitForJob()
    end
end

local function resumeFromPauseIfNeeded()
    if not paused then return end

    waitPaused()

    -- Wenn WEITER gedrueckt wird und die Turtle an ihrer Basis steht,
    -- zuerst zum gespeicherten Arbeitspunkt zurueckfahren.
    if activeJob and not abortRequested
        and hasBase()
        and x==padX() and y==0 and z==BASE_Z
        and (x~=workX or y~=workY or z~=workZ) then

        local okWork,workErr=goPadToWork()
        if not okWork then
            setStatus("RUECKKEHR ARBEIT FEHLER: "..tostring(workErr or "UNBEKANNT"))
            paused=true
        end
    end
end

local function handleMiningFailure()
    if abortRequested then
        activeJob=false
        deleteSave()
        return
    end

    if not activeJob then return end

    local fault=tostring(statusMessage or "UNBEKANNT")
    if isSafetyStatus(fault) then
        local recovered=attemptGpsSafetyRecovery(fault)
        paused=not recovered
    else
        setStatus("JOB ANGEHALTEN - FEHLER: "..fault)
        paused=true
    end
end

local function processActiveJobStep()
    resumeFromPauseIfNeeded()

    if abortRequested then
        if activeJob then goToOwnBasePad() end
        activeJob=false
        deleteSave()
        return
    end

    if paused then return end

    local ok=runPass()
    if pendingJob then
        switchToPendingJob()
        return
    end

    if not ok then
        handleMiningFailure()
        return
    end

    -- Genau einmal nach einem vollstaendig abgeschlossenen Pass pruefen.
    -- Ein reiner GPS-Ausfall stoppt nicht; echte Abweichungen schon.
    if not checkCompletedPassGps() then
        paused=true
        return
    end

    if currentPass<totalPasses then
        gpsRecoveryAttempts=0
        if not nextPass() then
            setStatus("FEHLER PASS-WECHSEL")
            paused=true
        end
    else
        gpsRecoveryAttempts=0
        finishJob()
    end
end

local function mainWorker()
    initializeWorkerRuntime()

    while true do
        if activeJob then
            processActiveJobStep()
        end

        if not activeJob then
            waitForJob()
        end
    end
end

parallel.waitForAny(mainWorker,commandListener,registryHeartbeat)
