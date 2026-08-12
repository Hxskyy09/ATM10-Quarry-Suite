-- ============================================================
-- ATM10 QUARRY SUITE - CONTROL CENTER
-- Release v1.2.10
-- by Hxskyy09
-- Production / Release Build
-- ============================================================

local VERSION="1.2.10"
local CREATOR="Hxskyy09"
local STATE_FILE="atm10_quarry_control_state"
local STATUS_PROTOCOL="atm10_quarry"
local COMMAND_PROTOCOL="atm10_quarry_command"
local REGISTRY_PROTOCOL="atm10_turtle_registry"
local GPS_HOST_PROTOCOL="atm10_gps_host"
local GPS_HOST_TIMEOUT=15
local ONLINE_TIMEOUT=15
local MAX_TURTLES=8
local START_RETRY_MS=2000
local START_MAX_ATTEMPTS=5

local BASE_COLORS={
    colors.lightBlue, colors.lime, colors.yellow, colors.purple,
    colors.orange, colors.cyan, colors.pink, colors.red
}

local function msNow()
    if os.epoch then return os.epoch("utc") end
    return math.floor(os.clock()*1000)
end

local function baseColor(level)
    level=tonumber(level)
    return (level and BASE_COLORS[level+1]) or colors.gray
end

local monitor=peripheral.find("monitor")
if not monitor then error("Kein Advanced Monitor gefunden!") end

local modemName
for _,name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name,"modem") then
        local m=peripheral.wrap(name)
        if m.isWireless and m.isWireless() then modemName=name break end
    end
end
if not modemName then error("Kein Wireless/Ender Modem gefunden!") end
rednet.open(modemName)

local turtles={}
local gpsHosts={}
local turtleBases={}
local quarries={}
local nextQuarryId=1
local service={holder=nil,queue={}}

local page="quarry_list"
local selectedQuarryId=nil
local selectedTurtleId=nil
local selectedQuarryTurtleId=nil
local turtleDetailReturnPage="turtle_list"
local buttons={}
local uiMessage="Bereit"
local turtleListPage=1
local quarryListPage=1
local deleteConfirmQuarryId=nil
local basisModalTurtleId=nil
local basisAssignWindow=false
local basisAssignSelectedId=nil
local basisLayoutSelectedSlot=nil
local quarryDetailPage=1
local basisAssignPage=1
local turtleManagePage=1
local basisOverviewPage=1
local turtleManageWindow=false
local debugGpsWindow=false
local gpsMapWindow=false
local gpsBaseSelectWindow=false
local gpsBaseSelectPage=1
local basisSlotTurtleSelectWindow=false
local basisSlotTurtleSelectPage=1
local gpsMapPage=1
local gpsOverviewPage=1
local gpsStationDetailId=nil
local gpsStationDetailPage=1
local gpsErrorDetailTurtleId=nil
local errorPopupDismissedKey=nil

local wizard={
    name="Neue Quarry",
    length=0,
    width=0,
    startDepth=0,
    miningDepth=0,
    selected={},
    stage="size"
}
local activeInputField=nil

local function now() return os.clock() end
local function online(t) return t and now()-(t.lastSeen or -9999)<=ONLINE_TIMEOUT end

local function copyList(src)
    local out={}
    for i,v in ipairs(src or {}) do out[i]=v end
    return out
end

local function saveState()
    local f=fs.open(STATE_FILE,"w")
    if not f then return end
    f.write(textutils.serialize({
        version=5.3,
        turtleBases=turtleBases,
        quarries=quarries,
        nextQuarryId=nextQuarryId
    }))
    f.close()
end

local function loadState()
    local file=STATE_FILE

    -- Einmalige Migration alter Entwicklungs-/Release-Dateinamen.
    -- Die neue Datei bleibt absichtlich versionsunabhaengig, damit Updates
    -- Quarries und Basiszuweisungen nicht mehr verlieren.
    if not fs.exists(file) then
        local legacyFiles={
            "fleet_control_state_v5_3",
            "fleet_control_state_v5_2"
        }
        for _,legacy in ipairs(legacyFiles) do
            if fs.exists(legacy) then
                file=legacy
                break
            end
        end
    end
    if not fs.exists(file) then return end
    local f=fs.open(file,"r"); if not f then return end
    local d=textutils.unserialize(f.readAll()); f.close()
    if type(d)~="table" then return end
    turtleBases=type(d.turtleBases)=="table" and d.turtleBases or {}
    quarries=type(d.quarries)=="table" and d.quarries or {}
    nextQuarryId=tonumber(d.nextQuarryId) or 1
    for _,q in pairs(quarries) do
        q.bases=q.bases or {}
        q.gpsBaseId=tonumber(q.gpsBaseId) or tonumber(q.id) or 1
        for _,tid in ipairs(q.turtleIds or {}) do
            tid=tonumber(tid)
            if q.bases[tid]==nil and turtleBases[tid]~=nil then q.bases[tid]=turtleBases[tid] end
        end
    end
    if file~=STATE_FILE then saveState() end
end
loadState()

local function sendCommand(id,command,extra)
    local d={type="fleet_command",command=command}
    if extra then for k,v in pairs(extra) do d[k]=v end end
    return rednet.send(tonumber(id),d,COMMAND_PROTOCOL)
end

local function quarryById(qid)
    return qid and quarries[tonumber(qid)] or nil
end

local function turtleQuarryId(id)
    id=tonumber(id)
    local t=turtles[id]
    if t and t.quarryId then return tonumber(t.quarryId) end
    for qid,q in pairs(quarries) do
        for _,tid in ipairs(q.turtleIds or {}) do
            if tonumber(tid)==id then return tonumber(qid) end
        end
    end
    return nil
end

local function quarryBase(q,id)
    if not q then return nil end
    q.bases=q.bases or {}
    return q.bases[tonumber(id)]
end

local function baseUsed(level,exceptId,quarryId)
    level=tonumber(level)
    exceptId=tonumber(exceptId)
    quarryId=tonumber(quarryId)
    local q=quarryId and quarries[quarryId] or nil
    if not q then return false,nil end
    q.bases=q.bases or {}
    for tid,l in pairs(q.bases) do
        tid=tonumber(tid)
        if tid~=exceptId and tonumber(l)==level then return true,tid end
    end
    return false,nil
end

local function setBase(id,level,quarryId)
    id=tonumber(id); level=tonumber(level); quarryId=tonumber(quarryId)
    if not id or not quarryId or level==nil or level<0 or level>7 then return false,"Basis muss 1..8 sein" end
    local q=quarries[quarryId]
    if not q then return false,"Quarry nicht gefunden" end
    local used,other=baseUsed(level,id,quarryId)
    if used then return false,"Basisplatz schon von #"..tostring(other).." belegt" end
    q.bases=q.bases or {}
    q.bases[id]=level
    saveState()
    return true
end

local function clearBase(id,quarryId)
    id=tonumber(id); quarryId=tonumber(quarryId)
    local q=quarries[quarryId]
    if not q then return false,"Quarry nicht gefunden" end
    q.bases=q.bases or {}
    q.bases[id]=nil
    saveState()
    return true
end

local function turtleAtBase(q,level)
    if not q then return nil end
    for tid,l in pairs(q.bases or {}) do
        if tonumber(l)==tonumber(level) then return tonumber(tid) end
    end
    return nil
end


local function sortIdsByBase(ids,q)
    table.sort(ids,function(a,b)
        a=tonumber(a);b=tonumber(b)
        local ba=q and quarryBase(q,a) or nil
        local bb=q and quarryBase(q,b) or nil
        if ba==nil and bb==nil then return a<b end
        if ba==nil then return false end
        if bb==nil then return true end
        if ba==bb then return a<b end
        return ba<bb
    end)
    return ids
end

local function sortedNumericIds(tbl)
    local ids={}
    for id,_ in pairs(tbl) do table.insert(ids,tonumber(id)) end
    table.sort(ids)
    return ids
end

local function splitWidth(totalWidth,ids,q)
    local jobs={}
    ids=copyList(ids)
    sortIdsByBase(ids,q)
    local count=#ids
    if count<1 then return jobs,0 end
    if count>MAX_TURTLES then return nil,nil,"Maximal 8 Turtles" end
    if totalWidth<count then return nil,nil,"Breite ist kleiner als Anzahl Turtles" end

    local base=math.floor(totalWidth/count)
    local rem=totalWidth%count
    local offset=0
    for i,id in ipairs(ids) do
        local ww=base+(i<=rem and 1 or 0)
        jobs[id]={
            turtleId=id,worker=i,workers=count,offset=offset,width=ww,
            serviceLevel=q and quarryBase(q,id) or nil
        }
        offset=offset+ww
    end
    return jobs,count
end

local function quarryCanStart(q)
    if not q then return false,"Quarry fehlt" end
    if #(q.turtleIds or {})<1 then return false,"Keine Turtles" end
    if #q.turtleIds>8 then return false,"Maximal 8 Turtles" end
    if (tonumber(q.width) or 0)<#q.turtleIds then return false,"Breite kleiner als Turtle-Anzahl" end

    local seen={}
    for _,id in ipairs(q.turtleIds) do
        id=tonumber(id)
        local qb=quarryBase(q,id)
        if qb==nil then return false,"#"..id.." hat keinen Basisplatz" end
        if seen[qb] then return false,"Basisplatz doppelt" end
        seen[qb]=true
        local t=turtles[id]
        if not t or not online(t) then return false,"#"..id.." ist offline" end
    end
    return true
end

local function createQuarryDraft(name,L,W,startDepth,miningDepth,ids)
    L=math.floor(tonumber(L) or 0)
    W=math.floor(tonumber(W) or 0)
    startDepth=math.floor(tonumber(startDepth) or 0)
    miningDepth=math.floor(tonumber(miningDepth) or 0)
    if L<1 or W<1 or miningDepth<1 or startDepth<0 then return nil,"Ungueltige Quarry-Werte" end
    if #ids<1 then return nil,"Mindestens 1 Turtle waehlen" end
    if #ids>8 then return nil,"Maximal 8 Turtles" end
    if W<#ids then return nil,"Breite muss mindestens Turtle-Anzahl sein" end

    local q={
        id=nextQuarryId,
        name=name or ("Quarry "..nextQuarryId),
        length=L,width=W,startDepth=startDepth,miningDepth=miningDepth,
        turtleIds=copyList(ids),jobs={},bases={},gpsBaseId=nextQuarryId,created=now(),status="KONFIGURATION"
    }
    quarries[q.id]=q
    nextQuarryId=nextQuarryId+1
    saveState()
    return q
end


local function recoverQuarriesFromTelemetry()
    -- Rekonstruiert verlorene Control-Center-Eintraege ausschliesslich aus
    -- bereits empfangener Turtle-Telemetrie. Es wird KEIN assign_job gesendet.
    local groups={}
    for id,t in pairs(turtles) do
        local qid=tonumber(t.quarryId)
        local wk=tonumber(t.worker)
        local wks=tonumber(t.workers)
        if qid and wk and wk>0 and wks and wks>0 then
            groups[qid]=groups[qid] or {}
            groups[qid][tonumber(id)]=t
        end
    end

    local recovered=0
    local skipped=0
    for qid,members in pairs(groups) do
        if quarries[qid] then
            skipped=skipped+1
        else
            local ids={}
            local q={
                id=qid,
                name="Wiederhergestellte Quarry "..qid,
                length=0,width=0,startDepth=0,miningDepth=0,
                turtleIds=ids,jobs={},bases={},
                gpsBaseId=qid,created=now(),status="RUNNING",
                recovered=true
            }

            local maxWidth=0
            local inferredDepth=0
            local inferredStart=nil

            for tid,t in pairs(members) do
                table.insert(ids,tid)

                local ww=tonumber(t.workerWidth) or tonumber(t.rows) or 0
                local off=tonumber(t.offset) or 0
                local L=tonumber(t.length) or 0
                local total=tonumber(t.total) or 0

                q.length=math.max(q.length,L)
                maxWidth=math.max(maxWidth,off+ww)

                if L>0 and ww>0 and total>0 then
                    inferredDepth=math.max(inferredDepth,math.floor((total/(L*ww))+0.5))
                end

                local ey=tonumber(t.expectedY)
                local pass=tonumber(t.pass)
                if ey and pass and pass>=1 then
                    local sd=ey-(pass-1)*3
                    if sd>=0 then inferredStart=inferredStart and math.min(inferredStart,sd) or sd end
                end

                local base=tonumber(t.serviceLevel)
                if base and base>=0 and base<=7 then
                    q.bases[tid]=base
                    turtleBases[tid]=base
                end

                q.gpsBaseId=tonumber(t.gpsBaseId) or q.gpsBaseId

                q.jobs[tid]={
                    turtleId=tid,
                    worker=tonumber(t.worker) or 1,
                    workers=tonumber(t.workers) or 1,
                    offset=off,
                    width=ww,
                    serviceLevel=base,
                    acked=true,
                    started=true,
                    status=t.status or "WIEDERHERGESTELLT",
                    percent=tonumber(t.percent) or 0,
                    fuel=t.fuel,coal=t.coal,
                    x=t.x,y=t.y,z=t.z,
                    inventory=t.inventory,
                    done=t.done,total=t.total,
                    pass=t.pass,passes=t.passes,
                    row=t.row,rows=t.rows,
                    lastSeen=now()
                }
            end

            table.sort(ids,function(a,b)
                local wa=tonumber((members[a] or {}).worker) or 999
                local wb=tonumber((members[b] or {}).worker) or 999
                if wa==wb then return a<b end
                return wa<wb
            end)

            q.width=maxWidth
            q.miningDepth=inferredDepth
            q.startDepth=inferredStart or 0

            -- Nur sinnvolle Gruppen uebernehmen. Fehlende Werte werden nicht
            -- erfunden; die Quarry bleibt aber als laufender Recovery-Eintrag sichtbar.
            if #ids>0 then
                quarries[qid]=q
                recovered=recovered+1
                if qid>=nextQuarryId then nextQuarryId=qid+1 end
            end
        end
    end

    if recovered>0 then saveState() end
    return recovered,skipped
end

local function sendJobAssignment(q,id)
    id=tonumber(id)
    local j=q and q.jobs and q.jobs[id]
    if not q or not j then return false end

    j.assignAttempts=(j.assignAttempts or 0)+1
    j.lastAssignMs=msNow()
    j.acked=false

    return sendCommand(id,"assign_job",{
        quarryId=q.id,
        quarryName=q.name,
        length=q.length,
        totalWidth=q.width,
        width=j.width,
        offset=j.offset,
        startDepth=q.startDepth,
        miningDepth=q.miningDepth,
        worker=j.worker,
        workers=#(q.turtleIds or {}),
        serviceLevel=j.serviceLevel,
        gpsBaseId=tonumber(q.gpsBaseId) or tonumber(q.id) or 1
    })
end

local function startQuarry(q)
    local ok,err=quarryCanStart(q)
    if not ok then return false,err end

    local jobs,count,splitErr=splitWidth(q.width,q.turtleIds,q)
    if not jobs then return false,splitErr end

    q.jobs=jobs
    q.status="STARTING"
    sortIdsByBase(q.turtleIds,q)

    for _,id in ipairs(q.turtleIds) do
        local j=q.jobs[tonumber(id)]
        j.workers=count
        j.acked=false
        j.assignAttempts=0
        j.lastAssignMs=0
        j.status="WARTE AUF START"
        sendJobAssignment(q,id)
    end

    saveState()
    return true
end

local function retryPendingStarts()
    local changed=false
    local tnow=msNow()

    for _,q in pairs(quarries) do
        if q.status=="STARTING" and q.jobs then
            local allAck=true
            local allStarted=true
            local hardFailure=false

            for _,id in ipairs(q.turtleIds or {}) do
                id=tonumber(id)
                local j=q.jobs[id]
                if not j then
                    allAck=false
                    allStarted=false
                else
                    if not j.acked then
                        allAck=false
                        allStarted=false
                        local attempts=tonumber(j.assignAttempts) or 0
                        local elapsed=tnow-(tonumber(j.lastAssignMs) or 0)

                        if attempts<START_MAX_ATTEMPTS and elapsed>=START_RETRY_MS then
                            sendJobAssignment(q,id)
                            changed=true
                        elseif attempts>=START_MAX_ATTEMPTS and elapsed>=START_RETRY_MS then
                            -- Nicht sofort die gesamte Quarry als STARTFEHLER markieren.
                            -- Falls Telemetrie bereits zeigt, dass die Turtle normal arbeitet,
                            -- gilt der Start als erfolgreich und die fehlende ACK war nur verloren.
                            local t=turtles[id]
                            local ts=t and tostring(t.status or "") or ""
                            local appearsRunning =
                                (t and tonumber(t.quarryId)==tonumber(q.id))
                                and (
                                    ts:find("Mining",1,true)~=nil
                                    or ts:find("START SEGMENT",1,true)~=nil
                                    or ts:find("RUECKKEHR",1,true)~=nil
                                    or ts:find("SERVICE",1,true)~=nil
                                )

                            if appearsRunning then
                                j.acked=true
                                j.started=true
                                j.startFailed=false
                                j.startFailReason=nil
                                j.status=ts~="" and ts or "Mining"
                            else
                                j.startFailed=true
                                j.startFailReason="Keine Startbestaetigung nach "..tostring(attempts).." Versuchen"
                                j.status="START NICHT BESTAETIGT"
                                hardFailure=true
                            end
                        end
                    elseif not j.started then
                        -- ACK/job_started kann bei Rednet verloren gehen.
                        -- Wenn Live-Telemetrie eindeutig zeigt, dass diese Turtle bereits
                        -- fuer genau diese Quarry arbeitet, uebernehmen wir das als Startbestaetigung.
                        local t=turtles[id]
                        local ts=t and tostring(t.status or "") or ""
                        local appearsRunning =
                            (t and tonumber(t.quarryId)==tonumber(q.id))
                            and (
                                ts:find("Mining",1,true)~=nil
                                or ts:find("START SEGMENT",1,true)~=nil
                                or ts:find("RUECKKEHR",1,true)~=nil
                                or ts:find("SERVICE",1,true)~=nil
                            )

                        if appearsRunning then
                            j.acked=true
                            j.started=true
                            j.startFailed=false
                            j.startFailReason=nil
                            j.status=ts~="" and ts or "Mining"
                        else
                            allStarted=false
                        end
                    end

                    if j.startFailed then hardFailure=true end
                end
            end

            if allStarted and allAck then
                q.status="RUNNING"
                changed=true
            elseif hardFailure then
                q.status="STARTFEHLER"
                changed=true
            end
        end
    end

    if changed then saveState() end
end

local function serviceContains(qid,tid)
    if service.holder and service.holder.qid==qid and service.holder.tid==tid then return true end
    for _,e in ipairs(service.queue) do if e.qid==qid and e.tid==tid then return true end end
    return false
end

local function grantNextService()
    if service.holder then return end
    while #service.queue>0 do
        local e=table.remove(service.queue,1)
        if turtles[e.tid] and online(turtles[e.tid]) then
            service.holder=e
            sendCommand(e.tid,"service_granted",{quarryId=e.qid})
            return
        end
    end
end

local function requestService(qid,tid,reason,resumeAfter)
    qid=tonumber(qid);tid=tonumber(tid)
    if not qid or not tid then return end

    -- Wenn diese Turtle den Service bereits besitzt, kann das urspruengliche
    -- service_granted Paket verloren gegangen sein: einfach erneut senden.
    if service.holder
        and tonumber(service.holder.qid)==qid
        and tonumber(service.holder.tid)==tid then
        sendCommand(tid,"service_granted",{quarryId=qid})
        return
    end

    if serviceContains(qid,tid) then return end

    table.insert(service.queue,{
        qid=qid,
        tid=tid,
        reason=reason,
        resumeAfter=resumeAfter~=false
    })
    grantNextService()
end

local function finishService(qid,tid)
    qid=tonumber(qid);tid=tonumber(tid)
    if not service.holder then return end
    if service.holder.qid~=qid or service.holder.tid~=tid then return end
    local e=service.holder
    service.holder=nil
    if e.resumeAfter then sendCommand(tid,"resume_job",{quarryId=qid}) end
    grantNextService()
end

local function handleGpsHost(sender,msg)
    sender=tonumber(sender)
    gpsHosts[sender]={
        id=sender,
        gpsBaseId=tonumber(msg.gpsBaseId) or 1,
        x=msg.x,y=msg.y,z=msg.z,
        lastSeen=now()
    }
end


local function knownGpsBaseIds()
    local seen={}
    for _,h in pairs(gpsHosts) do
        local b=tonumber(h.gpsBaseId)
        if b then seen[b]=true end
    end
    for _,q in pairs(quarries) do
        local b=tonumber(q.gpsBaseId)
        if b then seen[b]=true end
    end
    local ids={}
    for b,_ in pairs(seen) do table.insert(ids,b) end
    table.sort(ids)
    return ids
end

local function activeGpsBaseIds()
    local seen={}
    for _,h in pairs(gpsHosts) do
        if now()-(h.lastSeen or -9999)<=GPS_HOST_TIMEOUT then
            local b=tonumber(h.gpsBaseId)
            if b then seen[b]=true end
        end
    end
    local ids={}
    for b,_ in pairs(seen) do table.insert(ids,b) end
    table.sort(ids)
    return ids
end

local function gpsHostsForBase(baseId)
    local n=0
    for _,h in pairs(gpsHosts) do
        if tonumber(h.gpsBaseId)==tonumber(baseId)
            and now()-(h.lastSeen or -9999)<=GPS_HOST_TIMEOUT then n=n+1 end
    end
    return n
end

local function gpsFleetSummary()
    local bases={}
    local onlineHosts=0
    for _,h in pairs(gpsHosts) do
        if now()-(h.lastSeen or -9999)<=GPS_HOST_TIMEOUT then
            onlineHosts=onlineHosts+1
            local b=tonumber(h.gpsBaseId) or 1
            bases[b]=(bases[b] or 0)+1
        end
    end
    local baseCount=0
    local expected=0
    local complete=true
    for _,count in pairs(bases) do
        baseCount=baseCount+1
        expected=expected+4
        if count<4 then complete=false end
    end
    return baseCount,onlineHosts,expected,complete,bases
end

local function handleStatus(sender,msg)
    sender=tonumber(sender)
    local t=turtles[sender] or {id=sender}
    t.lastSeen=now()
    t.lastProtocol=STATUS_PROTOCOL
    t.program=msg.program or t.program or "Unbekannt"
    t.compatible=true
    for k,v in pairs(msg) do if k~="type" then t[k]=v end end
    turtles[sender]=t

    if msg.baseAssigned and msg.serviceLevel~=nil then
        local l=tonumber(msg.serviceLevel)
        if l and l>=0 and l<=7 then turtleBases[sender]=l end
    end

    if msg.type=="service_request" then
        requestService(msg.quarryId,sender,msg.reason,msg.resumeAfter)
    elseif msg.type=="service_done" then
        finishService(msg.quarryId,sender)
    elseif msg.type=="service_failed" then
        if service.holder
            and tonumber(service.holder.qid)==tonumber(msg.quarryId)
            and tonumber(service.holder.tid)==sender then
            service.holder=nil
            grantNextService()
        end
    elseif msg.type=="job_ack" then
        local q=quarries[tonumber(msg.quarryId)]
        if q and q.jobs and q.jobs[sender] then
            q.jobs[sender].acked=true
            q.jobs[sender].status="AUFTRAG EMPFANGEN"
            q.jobs[sender].lastSeen=now()
            saveState()
        end
    elseif msg.type=="job_started" then
        local q=quarries[tonumber(msg.quarryId)]
        if q and q.jobs and q.jobs[sender] then
            local j=q.jobs[sender]
            j.acked=true
            j.started=true
            j.startFailed=false
            j.startFailReason=nil
            j.status="Mining"
            j.lastSeen=now()

            local allStarted=true
            for _,tid in ipairs(q.turtleIds or {}) do
                local jj=q.jobs[tonumber(tid)]
                if not jj or not jj.started then allStarted=false break end
            end
            if allStarted then q.status="RUNNING" end
            saveState()
        end
    elseif msg.type=="job_start_failed" then
        local q=quarries[tonumber(msg.quarryId)]
        if q and q.jobs and q.jobs[sender] then
            local j=q.jobs[sender]
            local reason=tostring(msg.reason or "unbekannt")
            j.startFailed=true
            j.startFailReason=reason
            j.status="STARTFEHLER: "..reason
            q.status="STARTFEHLER"
            saveState()
        end
    elseif msg.type=="job_finished" then
        local q=quarries[tonumber(msg.quarryId)]
        if q and q.jobs and q.jobs[sender] then
            local j=q.jobs[sender]
            j.finished=true
            j.started=true
            j.percent=100
            j.status="ABGESCHLOSSEN"

            local allFinished=true
            for _,tid in ipairs(q.turtleIds or {}) do
                local jj=q.jobs[tonumber(tid)]
                if not jj or not jj.finished then
                    allFinished=false
                    break
                end
            end

            if allFinished then
                q.status="COMPLETED"
                q.completedAt=msNow()
            end
            saveState()
        end
    elseif msg.type=="quarry_status" then
        local q=quarries[tonumber(msg.quarryId)]
        if q and q.jobs and q.jobs[sender] then
            local j=q.jobs[sender]
            j.status=msg.status;j.percent=msg.percent;j.fuel=msg.fuel;j.coal=msg.coal
            j.x=msg.x;j.y=msg.y;j.z=msg.z;j.inventory=msg.inventory
            j.done=msg.done;j.total=msg.total;j.pass=msg.pass;j.passes=msg.passes
            j.row=msg.row;j.rows=msg.rows;j.lastSeen=now()
            if tostring(msg.status):find("ABGESCHLOSSEN") then j.finished=true end
        end
    end
end

local function handleRegistry(sender,msg)
    sender=tonumber(sender)
    local t=turtles[sender] or {id=sender}
    t.lastSeen=now()
    t.lastProtocol=REGISTRY_PROTOCOL
    t.program=msg.program or t.program or "Unbekannt"
    t.label=msg.label or t.label
    t.status=msg.status or t.status or "ONLINE"
    t.fuel=msg.fuel~=nil and msg.fuel or t.fuel
    t.coal=msg.coal~=nil and msg.coal or t.coal
    t.x=msg.x~=nil and msg.x or t.x
    t.y=msg.y~=nil and msg.y or t.y
    t.z=msg.z~=nil and msg.z or t.z
    t.dimension=msg.dimension or t.dimension
    t.task=msg.task or t.task
    t.quarryId=msg.quarryId~=nil and tonumber(msg.quarryId) or t.quarryId
    t.worker=msg.worker~=nil and msg.worker or t.worker
    t.workers=msg.workers~=nil and msg.workers or t.workers
    t.serviceLevel=msg.serviceLevel~=nil and msg.serviceLevel or t.serviceLevel
    t.baseAssigned=msg.baseAssigned~=nil and msg.baseAssigned or t.baseAssigned

    -- Ein Worker, der den Registry-Heartbeat sendet, gilt als kompatibel.
    t.compatible=true
    turtles[sender]=t
end

local function clear()
    monitor.setBackgroundColor(colors.black);monitor.setTextColor(colors.white);monitor.clear();buttons={}
end

local function writeAt(x,y,s,fg,bg)
    local w,h=monitor.getSize()
    if x<1 or y<1 or y>h or x>w then return end
    s=tostring(s or "")
    if #s>w-x+1 then s=s:sub(1,w-x+1) end
    monitor.setCursorPos(x,y)
    monitor.setTextColor(fg or colors.white)
    monitor.setBackgroundColor(bg or colors.black)
    monitor.write(s)
    monitor.setTextColor(colors.white);monitor.setBackgroundColor(colors.black)
end

local function fill(x1,y1,x2,y2,bg)
    if x2<x1 or y2<y1 then return end
    for y=y1,y2 do writeAt(x1,y,string.rep(" ",x2-x1+1),colors.white,bg) end
end

local function button(id,x,y,label,fg,bg,padY)
    padY=padY or 0
    local x1=x;local x2=x+#label-1
    if padY>0 then fill(x1,y-padY,x2,y+padY,bg or colors.gray) end
    writeAt(x,y,label,fg,bg)
    buttons[id]={x1=x1,x2=x2,y1=y-padY,y2=y+padY}
end

local function hit(x,y)
    for id,b in pairs(buttons) do
        if x>=b.x1 and x<=b.x2 and y>=b.y1 and y<=b.y2 then return id end
    end
end

local function bigTab(id,x,label,active)
    local text="  "..label.."  "
    local bg=active and colors.cyan or colors.gray
    local fg=active and colors.black or colors.white
    button("tab_"..id,x,2,text,fg,bg,0)
    return x+#text+2
end

local function drawHeader(activeTab)
    local w,_=monitor.getSize()
    clear()

    fill(1,1,w,1,colors.gray)
    local title=" ATM10 FLEET CONTROL  v"..VERSION.." "
    writeAt(math.max(2,w-#title-2),1,title,colors.cyan,colors.gray)

    local tabs={
        {"tab_quarries","QUARRIES",activeTab=="quarries"},
        {"tab_turtles","TURTLES",activeTab=="turtles"},
        {"tab_gps","GPS",activeTab=="gps"}
    }

    local x=3
    for _,t in ipairs(tabs) do
        local label="   "..t[2].."   "
        local bg=t[3] and colors.cyan or colors.gray
        local fg=t[3] and colors.black or colors.white
        button(t[1],x,3,label,fg,bg)
        x=x+#label+3
    end

    writeAt(1,5,string.rep("-",w),colors.gray)
end

local function quarryProgress(q)
    if not q or not q.jobs then return 0 end
    local sum,n=0,0
    for _,j in pairs(q.jobs) do sum=sum+(tonumber(j.percent) or 0);n=n+1 end
    return n>0 and sum/n or 0
end

local function quarryState(q)
    if not q then return "UNBEKANNT" end

    if q.status=="COMPLETED" then return "ABGESCHLOSSEN" end
    if q.status=="STARTING" then return "STARTET" end
    if q.status=="STARTFEHLER" then return "STARTFEHLER" end
    if q.status=="KONFIGURATION" then return "KONFIGURATION" end

    local running=false
    local paused=false
    local finished=0
    local total=#(q.turtleIds or {})

    for _,id in ipairs(q.turtleIds or {}) do
        local j=q.jobs and q.jobs[tonumber(id)]
        local s=tostring((j and j.status) or "")
        if j and j.finished then finished=finished+1 end
        if s:find("Mining") or s:find("START") or s:find("SERVICE") then running=true end
        if s:find("PAUS") then paused=true end
    end

    if total>0 and finished==total then return "ABGESCHLOSSEN" end

    -- Selbstheilung fuer verlorene Start-ACKs:
    -- Wenn alle zugeordneten Turtles online sind und laut Telemetrie bereits fuer
    -- diese Quarry arbeiten, darf ein alter STARTFEHLER die Anzeige nicht blockieren.
    if total>0 then
        local liveWorking=0
        for _,id in ipairs(q.turtleIds or {}) do
            local t=turtles[tonumber(id)]
            local ts=t and tostring(t.status or "") or ""
            if t and online(t)
                and tonumber(t.quarryId)==tonumber(q.id)
                and (
                    ts:find("Mining",1,true)~=nil
                    or ts:find("START SEGMENT",1,true)~=nil
                    or ts:find("RUECKKEHR",1,true)~=nil
                    or ts:find("SERVICE",1,true)~=nil
                ) then
                liveWorking=liveWorking+1
            end
        end

        if liveWorking==total then
            if q.status=="STARTFEHLER" or q.status=="STARTING" then
                q.status="RUNNING"
                for _,id in ipairs(q.turtleIds or {}) do
                    local j=q.jobs and q.jobs[tonumber(id)] or nil
                    local t=turtles[tonumber(id)]
                    if j and t then
                        j.acked=true
                        j.started=true
                        j.startFailed=false
                        j.startFailReason=nil
                        j.status=tostring(t.status or "Mining")
                    end
                end
                saveState()
            end
            return "AKTIV"
        end
    end

    if paused then return "PAUSIERT" end
    if running or q.status=="RUNNING" then return "AKTIV" end
    return tostring(q.status or "BEREIT")
end

local function cleanStatus(st)
    st=tostring(st or "-")
    -- Manche Telemetriepakete enthalten vor Mining ein einzelnes Farb-/Steuerzeichen.
    st=st:gsub("^aMining","Mining")
    st=st:gsub("^aMINING","MINING")
    return st
end

local function statusColor(st)
    st=cleanStatus(st)
    local u=string.upper(st)
    if u:find("FEHLER",1,true) or u:find("ERROR",1,true) or u:find("NOT-STOP",1,true) or u:find("KRITISCH",1,true) or u=="OFFLINE" then return colors.red end
    if u:find("WARN",1,true) or u:find("LOW",1,true) then return colors.orange end
    if u:find("ABGESCHLOSSEN",1,true) or u:find("FERTIG",1,true) or u:find("ONLINE",1,true) or u:find("MINING",1,true) or u=="AKTIV" then return colors.lime end
    if u:find("PAUS",1,true) or u:find("SERVICE",1,true) or u:find("WARTE",1,true) then return colors.yellow end
    if u:find("BASIS",1,true) or u:find("GPS",1,true) or u:find("RUECK",1,true) then return colors.cyan end
    return colors.white
end

local function displayProgramName(program)
    local p=tostring(program or "Unbekannt")
    if string.lower(p):find("quarry",1,true) then return "Quarry Modus" end
    return p
end

local function wrapText(text,width)
    text=tostring(text or "-")
    width=math.max(1,tonumber(width) or 1)
    local out={}
    while #text>width do
        local cut=width
        local part=text:sub(1,width)
        local last=part:match("^.*()%s+")
        if last and last>math.floor(width*0.45) then cut=last-1 end
        table.insert(out,text:sub(1,cut))
        text=text:sub(cut+1):gsub("^%s+","")
    end
    table.insert(out,text)
    return out
end

local function safeText(text,maxWidth)
    text=tostring(text or "")
    maxWidth=math.max(0,tonumber(maxWidth) or 0)
    if maxWidth<=0 then return "" end
    if #text<=maxWidth then return text end
    if maxWidth<=3 then return text:sub(1,maxWidth) end
    return text:sub(1,maxWidth-3).."..."
end

local function writeClamped(x,y,text,maxX,fg,bg)
    maxX=tonumber(maxX) or x
    if maxX<x then return end
    writeAt(x,y,safeText(text,maxX-x+1),fg,bg)
end


local function currentError()
    -- 1) Quarry-Startfehler nur dann anzeigen, wenn wirklich mindestens ein Worker
    --    nicht normal arbeitet. Ein verlorenes ACK darf kein dauerhaftes Fehlerfenster erzeugen.
    for qid,q in pairs(quarries) do
        if tostring(q.status)=="STARTFEHLER" then
            local bad={}
            local running=0

            for _,tid in ipairs(q.turtleIds or {}) do
                tid=tonumber(tid)
                local t=turtles[tid]
                local ts=t and tostring(t.status or "") or ""
                local works =
                    t and online(t)
                    and tonumber(t.quarryId)==tonumber(qid)
                    and (
                        ts:find("Mining",1,true)~=nil
                        or ts:find("START SEGMENT",1,true)~=nil
                        or ts:find("RUECKKEHR",1,true)~=nil
                        or ts:find("SERVICE",1,true)~=nil
                    )

                if works then
                    running=running+1
                else
                    local j=q.jobs and q.jobs[tid] or nil
                    if j and (j.startFailed or j.startFailReason) then
                        table.insert(bad,{
                            tid=tid,
                            reason=tostring(j.startFailReason or j.status or "Startfehler")
                        })
                    elseif not t or not online(t) then
                        table.insert(bad,{
                            tid=tid,
                            reason="Turtle offline / keine aktuelle Telemetrie"
                        })
                    else
                        table.insert(bad,{
                            tid=tid,
                            reason="Keine Startbestaetigung; Status: "..(ts~="" and ts or "unbekannt")
                        })
                    end
                end
            end

            if running==#(q.turtleIds or {}) and running>0 then
                q.status="RUNNING"
                for _,tid in ipairs(q.turtleIds or {}) do
                    local j=q.jobs and q.jobs[tonumber(tid)] or nil
                    local t=turtles[tonumber(tid)]
                    if j and t then
                        j.acked=true
                        j.started=true
                        j.startFailed=false
                        j.startFailReason=nil
                        j.status=tostring(t.status or "Mining")
                    end
                end
                saveState()
            elseif #bad>0 then
                local first=bad[1]
                local details={}
                for _,e in ipairs(bad) do
                    table.insert(details,"#"..tostring(e.tid)..": "..tostring(e.reason))
                end
                return first.tid,
                    "QUARRY #"..tostring(qid).." STARTFEHLER",
                    table.concat(details," | ")
            end
        end
    end

    -- 2) Laufende Turtle-/GPS-/NOT-STOP-Fehler.
    for id,t in pairs(turtles) do
        local st=cleanStatus(t.status)
        local u=string.upper(st)
        if u:find("FEHLER",1,true)
            or u:find("ERROR",1,true)
            or u:find("NOT-STOP",1,true)
            or u:find("KRITISCH",1,true) then

            local detail=nil
            if t.gpsError and tostring(t.gpsError)~="" then
                detail="GPS: "..tostring(t.gpsError)
            end
            return tonumber(id),st,detail
        end

        if t.gpsError and tostring(t.gpsError)~="" then
            local ge=tostring(t.gpsError)
            local gu=string.upper(ge)
            if gu:find("FEHLER",1,true) or gu:find("NOT-STOP",1,true) then
                return tonumber(id),"GPS FEHLER","Turtle #"..tostring(id)..": "..ge
            end
        end
    end

    return nil,nil,nil
end

-- Forward declaration: drawErrorPopup can run before the later panel helper declaration.
local drawPanel

local function drawErrorPopup()
    local id,st,detail=currentError()
    if not st then
        errorPopupDismissedKey=nil
        return
    end

    local key=tostring(id or "Q").."|"..tostring(st).."|"..tostring(detail or "")
    if errorPopupDismissedKey==key then return end

    local w,h=monitor.getSize()
    local mw=math.min(86,w-8)
    local mh=math.min(18,h-8)
    local x1=math.max(3,math.floor((w-mw)/2))
    local y1=math.max(4,math.floor((h-mh)/2))
    local x2=x1+mw
    local y2=y1+mh

    -- Das GESAMTE Fenster blinkt rot/orange.
    local blink=(math.floor(os.clock()*2)%2)==0
    local bg=blink and colors.red or colors.orange

    fill(x1-1,y1-1,x2+1,y2+1,colors.black)
    fill(x1,y1,x2,y2,bg)

    -- Schwarzer Rahmen auf dem blinkenden Hintergrund.
    writeAt(x1,y1,"+"..string.rep("-",math.max(0,x2-x1-1)).."+",colors.black,bg)
    for yy=y1+1,y2-1 do
        writeAt(x1,yy,"|",colors.black,bg)
        writeAt(x2,yy,"|",colors.black,bg)
    end
    writeAt(x1,y2,"+"..string.rep("-",math.max(0,x2-x1-1)).."+",colors.black,bg)

    writeAt(x1+3,y1," FEHLER ",colors.black,bg)
    writeAt(
        x1+3,y1+2,
        id and ("TURTLE #"..tostring(id)) or "QUARRY FEHLER",
        colors.black,bg
    )

    local yy=y1+4
    writeAt(x1+3,yy,"STATUS:",colors.black,bg)
    yy=yy+1

    for _,line in ipairs(wrapText(st,mw-8)) do
        if yy>=y2-5 then break end
        writeAt(x1+4,yy,line,colors.black,bg)
        yy=yy+1
    end

    if detail and detail~="" and yy<y2-5 then
        yy=yy+1
        writeAt(x1+3,yy,"GRUND:",colors.black,bg)
        yy=yy+1

        for _,line in ipairs(wrapText(detail,mw-8)) do
            if yy>=y2-4 then break end
            writeAt(x1+4,yy,line,colors.black,bg)
            yy=yy+1
        end
    end

    if id then
        button("error_popup_debug",x1+3,y2-2," DEBUG ",colors.black,colors.white)
    end
    button("error_popup_close",x2-14,y2-2," SCHLIESSEN ",colors.black,colors.white)
end

local function allKnownIds()
    local seen={}
    for id,_ in pairs(turtles) do seen[tonumber(id)]=true end
    for _,q in pairs(quarries) do for _,id in ipairs(q.turtleIds or {}) do seen[tonumber(id)]=true end end
    local ids={};for id,_ in pairs(seen) do table.insert(ids,id) end
    table.sort(ids);return ids
end

local function availableForWizard()
    local ids={}
    for _,id in ipairs(allKnownIds()) do
        local qid=turtleQuarryId(id)
        local t=turtles[id]
        if not qid and t and online(t) and t.compatible then table.insert(ids,id) end
    end
    table.sort(ids)
    return ids
end


local function clampPage(page,totalItems,perPage)
    perPage=math.max(1,tonumber(perPage) or 1)
    local pages=math.max(1,math.ceil((tonumber(totalItems) or 0)/perPage))
    page=math.max(1,math.min(tonumber(page) or 1,pages))
    return page,pages
end

local function drawPager(prefix,page,pages,y,w)
    if pages<=1 then return end
    if page>1 then button(prefix.."_prev",3,y," < SEITE ",colors.white,colors.gray) end
    local mid=(" %d / %d "):format(page,pages)
    writeAt(math.max(3,math.floor((w-#mid)/2)),y,mid,colors.cyan)
    if page<pages then
        button(prefix.."_next",math.max(3,w-11),y," SEITE > ",colors.white,colors.gray)
    end
end

local function drawCompactPager(prefix,page,pages,x,y,width)
    pages=math.max(1,tonumber(pages) or 1)
    page=math.max(1,math.min(tonumber(page) or 1,pages))

    local left=" < "
    local right=" > "
    local middle=(" SEITE %d / %d "):format(page,pages)

    if page>1 then
        button(prefix.."_prev",x,y,left,colors.white,colors.gray)
    else
        writeAt(x,y,left,colors.gray)
    end

    local mx=x+math.max(4,math.floor((width-#middle)/2))
    writeAt(mx,y,middle,colors.cyan)

    local rx=x+width-#right
    if page<pages then
        button(prefix.."_next",rx,y,right,colors.white,colors.gray)
    else
        writeAt(rx,y,right,colors.gray)
    end
end


local function quarryDeleteAllowed(q)
    if not q then return false,"Quarry nicht gefunden" end
    local st=tostring(q.status or "")
    if st=="RUNNING" or st=="STARTING" then
        return false,"Laufende Quarry zuerst abbrechen"
    end
    for _,id in ipairs(q.turtleIds or {}) do
        local t=turtles[tonumber(id)]
        if t and online(t) and tonumber(t.quarryId)==tonumber(q.id) then
            local ts=tostring(t.status or "")
            if ts~="" and ts~="IDLE - wartet auf Job"
                and not ts:find("ABGESCHLOSSEN")
                and not ts:find("ABGEBROCHEN")
                and not ts:find("AN BASIS") then
                return false,"Turtle #"..id.." arbeitet noch"
            end
        end
    end
    return true
end

local function deleteQuarry(qid)
    qid=tonumber(qid)
    local q=quarries[qid]
    if not q then return false,"Quarry nicht gefunden" end
    local ok,err=quarryDeleteAllowed(q)
    if not ok then return false,err end

    if service.holder and tonumber(service.holder.qid)==qid then service.holder=nil end
    local nq={}
    for _,e in ipairs(service.queue or {}) do
        if tonumber(e.qid)~=qid then table.insert(nq,e) end
    end
    service.queue=nq
    grantNextService()

    quarries[qid]=nil
    deleteConfirmQuarryId=nil
    if selectedQuarryId==qid then
        selectedQuarryId=nil
        selectedQuarryTurtleId=nil
        page="quarry_list"
    end
    saveState()
    return true
end

-- CC:Tweaked compatibility:
-- UI/runtime function names below are intentionally global instead of local.
-- This avoids the Lua compiler's local-variable limit as the Control Center grows.
function drawProgressBar(x,y,width,percent)
    percent=math.max(0,math.min(100,tonumber(percent) or 0))
    width=math.max(5,width)
    local filled=math.floor((percent/100)*width+0.5)
    writeAt(x,y,string.rep("#",filled),colors.cyan)
    if filled<width then writeAt(x+filled,y,string.rep("-",width-filled),colors.gray) end
end

drawPanel=function(x1,y1,x2,y2,title)
    local w,h=monitor.getSize()
    x1=math.max(1,x1);y1=math.max(1,y1);x2=math.min(w,x2);y2=math.min(h,y2)
    if x2<=x1 or y2<=y1 then return end
    writeAt(x1,y1,"+"..string.rep("-",math.max(0,x2-x1-1)).."+",colors.gray)
    for y=y1+1,y2-1 do
        writeAt(x1,y,"|",colors.gray)
        writeAt(x2,y,"|",colors.gray)
    end
    writeAt(x1,y2,"+"..string.rep("-",math.max(0,x2-x1-1)).."+",colors.gray)
    if title and title~="" then writeAt(x1+2,y1," "..title.." ",colors.cyan,colors.black) end
end

function drawMetric(x,y,label,value,valueColor)
    writeAt(x,y,label,colors.gray)
    writeAt(x+#label+1,y,tostring(value or "-"),valueColor or colors.white)
end

function drawQuarryList()
    drawHeader("quarries")
    local w,h=monitor.getSize()

    writeAt(3,6,"QUARRY CONTROL",colors.cyan)
    button("new_quarry",math.max(3,w-20),6," + NEUE QUARRY ",colors.black,colors.cyan)
    if w>=72 then
        button("recover_quarries",math.max(3,w-45),6," QUARRY WIEDERHERSTELLEN ",colors.black,colors.orange)
    else
        button("recover_quarries",3,8," QUARRY WIEDERHERSTELLEN ",colors.black,colors.orange)
    end
    writeAt(3,7,string.rep("-",math.max(1,w-5)),colors.gray)

    local ids={}
    for id,_ in pairs(quarries) do table.insert(ids,tonumber(id)) end
    table.sort(ids)

    local total=#ids
    local running,configured,totalWorkers,onlineWorkers=0,0,0,0
    local miningCount,baseCount,pausedCount,serviceCount,errorCount,fuelWarnCount=0,0,0,0,0,0

    for _,qid in ipairs(ids) do
        local q=quarries[qid]
        local st=quarryState(q)
        if st=="RUNNING" or st=="AKTIV" or st=="STARTING" then running=running+1 end
        if q.status=="KONFIGURATION" then configured=configured+1 end
        totalWorkers=totalWorkers+#(q.turtleIds or {})
    end

    for _,t in pairs(turtles) do
        if online(t) then onlineWorkers=onlineWorkers+1 end
        local ts=tostring(t.status or "")
        if ts:find("Mining",1,true) then miningCount=miningCount+1 end
        if ts:find("AN BASIS",1,true) or ts:find("BASIS ",1,true) then baseCount=baseCount+1 end
        if ts:find("PAUS",1,true) then pausedCount=pausedCount+1 end
        if ts:find("SERVICE",1,true) then serviceCount=serviceCount+1 end
        if ts:find("NOT-STOP",1,true) or ts:find("FEHLER",1,true) or ts:find("KRITISCH",1,true) then errorCount=errorCount+1 end
        if t.gpsFuelHomeSafe==false then fuelWarnCount=fuelWarnCount+1 end
    end

    local gpsBaseCount,gpsOnline,gpsExpected,gpsComplete=gpsFleetSummary()

    -- Komplett neues Layout: Quarry-Karten links, Live-Dashboard rechts.
    local margin=3
    local gap=2
    local sideW=math.max(30,math.floor((w-2*margin-gap)*0.29))
    local leftX1=margin
    local leftX2=w-margin-sideW-gap
    local sideX1=leftX2+gap+1
    local sideX2=w-margin
    local top=9
    local bottom=h-2

    drawPanel(leftX1,top,leftX2,bottom,"QUARRIES")
    drawPanel(sideX1,top,sideX2,bottom,"LIVE FLEET")

    -- Rechte Seite: vertikale Statuskarten statt einer langen gequetschten Zeile.
    local sy=top+2
    writeAt(sideX1+3,sy,"QUARRIES",colors.lightGray); sy=sy+1
    writeAt(sideX1+3,sy,"Gesamt",colors.gray)
    writeAt(sideX1+13,sy,tostring(total),colors.white)
    writeAt(sideX1+19,sy,"Aktiv",colors.gray)
    writeAt(sideX1+27,sy,tostring(running),running>0 and colors.lime or colors.gray); sy=sy+1
    writeAt(sideX1+3,sy,"Konfig",colors.gray)
    writeAt(sideX1+13,sy,tostring(configured),configured>0 and colors.yellow or colors.gray)

    sy=sy+2
    writeAt(sideX1+3,sy,"TURTLES",colors.lightGray); sy=sy+1
    writeAt(sideX1+3,sy,"Online",colors.gray)
    writeAt(sideX1+13,sy,tostring(onlineWorkers).."/"..tostring(totalWorkers),onlineWorkers>0 and colors.lime or colors.gray); sy=sy+1
    writeAt(sideX1+3,sy,"Mining",colors.gray)
    writeAt(sideX1+13,sy,tostring(miningCount),miningCount>0 and colors.lime or colors.gray)
    writeAt(sideX1+19,sy,"Basis",colors.gray)
    writeAt(sideX1+27,sy,tostring(baseCount),colors.lightBlue)

    sy=sy+2
    writeAt(sideX1+3,sy,"GPS",colors.lightGray); sy=sy+1
    local gpsState=gpsBaseCount>0 and (gpsComplete and "OK" or "WARN") or "OFFLINE"
    writeAt(sideX1+3,sy,"Status",colors.gray)
    writeAt(sideX1+13,sy,gpsState,gpsComplete and colors.lime or (gpsBaseCount>0 and colors.yellow or colors.red)); sy=sy+1
    writeAt(sideX1+3,sy,"Hosts",colors.gray)
    writeAt(sideX1+13,sy,tostring(gpsOnline).."/"..tostring(gpsExpected),gpsComplete and colors.lime or colors.yellow); sy=sy+1
    writeAt(sideX1+3,sy,"Basen",colors.gray)
    writeAt(sideX1+13,sy,tostring(gpsBaseCount),colors.cyan)

    sy=sy+2
    writeAt(sideX1+3,sy,"WARNUNGEN",colors.lightGray); sy=sy+1
    writeAt(sideX1+3,sy,"Fehler",colors.gray)
    writeAt(sideX1+13,sy,tostring(errorCount),errorCount>0 and colors.red or colors.lime); sy=sy+1
    writeAt(sideX1+3,sy,"Fuel",colors.gray)
    writeAt(sideX1+13,sy,tostring(fuelWarnCount),fuelWarnCount>0 and colors.orange or colors.lime); sy=sy+1
    writeAt(sideX1+3,sy,"Pause",colors.gray)
    writeAt(sideX1+13,sy,tostring(pausedCount),pausedCount>0 and colors.yellow or colors.gray); sy=sy+1
    writeAt(sideX1+3,sy,"Service",colors.gray)
    writeAt(sideX1+13,sy,tostring(serviceCount),serviceCount>0 and colors.orange or colors.gray)

    if total==0 then
        writeAt(leftX1+4,top+4,"Noch keine Quarry angelegt.",colors.gray)
        writeAt(leftX1+4,top+6,"Mit + NEUE QUARRY eine Quarry erstellen.",colors.lightGray)
        quarryListPage=1
    else
        -- Jede Quarry ist eine eigene Karte. Dadurch gibt es keine Tabellen-Spalten,
        -- die sich gegenseitig ueberfahren koennen.
        local cardH=6
        local firstY=top+2
        local lastY=bottom-2
        local perPage=math.max(1,math.floor((lastY-firstY+2)/cardH))
        local pages
        quarryListPage,pages=clampPage(quarryListPage,total,perPage)
        local first=(quarryListPage-1)*perPage+1
        local last=math.min(total,first+perPage-1)
        local y=firstY

        for idx=first,last do
            local qid=ids[idx]
            local q=quarries[qid]
            local st=quarryState(q)
            local pct=quarryProgress(q)
            local workers=#(q.turtleIds or {})
            local bases=0
            for _,tid in ipairs(q.turtleIds or {}) do
                if quarryBase(q,tonumber(tid))~=nil then bases=bases+1 end
            end
            local gpsCount=gpsHostsForBase(q.gpsBaseId or q.id)

            -- Kartenkopf
            button("open_quarry_"..qid,leftX1+3,y," #"..qid.." ",colors.black,colors.cyan)
            writeAt(leftX1+9,y,tostring(q.name or ("Quarry "..qid)),colors.white)
            writeAt(leftX2-15,y,tostring(st),statusColor(st))

            -- Kerndaten auf zwei getrennten Zeilen
            writeAt(leftX1+4,y+1,"Groesse",colors.gray)
            writeAt(leftX1+13,y+1,tostring(q.length or 0).." x "..tostring(q.width or 0).." x "..tostring(q.miningDepth or 0),colors.white)
            writeAt(leftX1+39,y+1,"Start Y",colors.gray)
            writeAt(leftX1+48,y+1,tostring(q.startDepth or 0),colors.white)

            writeAt(leftX1+4,y+2,"Worker",colors.gray)
            writeAt(leftX1+13,y+2,tostring(workers).."/8",workers>0 and colors.cyan or colors.gray)
            writeAt(leftX1+21,y+2,"Basis",colors.gray)
            writeAt(leftX1+29,y+2,tostring(bases).."/"..tostring(workers),bases==workers and workers>0 and colors.lime or colors.yellow)
            writeAt(leftX1+39,y+2,"GPS",colors.gray)
            writeAt(leftX1+45,y+2,"B"..tostring(q.gpsBaseId or q.id).." "..tostring(gpsCount).."/4",gpsCount>=4 and colors.lime or colors.yellow)

            -- Fortschritt bekommt die komplette Kartenbreite.
            writeAt(leftX1+4,y+3,"Fortschritt",colors.gray)
            local pctText=string.format("%5.1f%%",pct)
            local barX=leftX1+16
            local barW=math.max(8,leftX2-barX-#pctText-3)
            drawProgressBar(barX,y+3,barW,pct)
            writeAt(barX+barW+1,y+3,pctText,colors.cyan)

            writeAt(leftX1+3,y+4,string.rep("-",math.max(1,leftX2-leftX1-5)),colors.gray)
            y=y+cardH
        end

        drawCompactPager("quarries_page",quarryListPage,pages,leftX1+3,bottom-1,leftX2-leftX1-5)
    end

    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function qSortedIds(q)
    local ids=copyList(q and q.turtleIds or {})
    sortIdsByBase(ids,q)
    return ids
end

function widthPreview(q)
    if not q or #(q.turtleIds or {})==0 then return {} end
    local ids=qSortedIds(q)
    local jobs,count,err=splitWidth(q.width,ids,q)
    if not jobs then return nil,err end
    return jobs
end

function drawBasisWindow()
    drawHeader("quarries")
    local w,h=monitor.getSize()
    local q=quarryById(selectedQuarryId)

    button("back_to_quarry",3,6," < ZURUECK ",colors.white,colors.gray)

    if not q then
        writeAt(3,8,"BASIS-AUFBAU",colors.cyan)
        writeAt(5,11,"Keine Quarry ausgewaehlt.",colors.yellow)
        return
    end

    writeAt(3,8,"BASIS-AUFBAU",colors.cyan)
    writeAt(math.max(20,w-28),8,"Quarry #"..q.id.." | "..tostring(q.name or ""),colors.lightGray)
    writeAt(3,9,string.rep("-",math.max(1,w-5)),colors.gray)

    local ids=qSortedIds(q)
    local jobs=widthPreview(q) or {}
    local baseId=tonumber(q.gpsBaseId) or tonumber(q.id) or 1
    local hostCount=gpsHostsForBase(baseId)

    local assigned=0
    for _,id in ipairs(ids) do
        if quarryBase(q,id)~=nil then assigned=assigned+1 end
    end

    -- STATUSZEILE: GPS-AUSWAHL IST DIREKT HIER ANKLICKBAR.
    writeAt(4,11,"BASIS",colors.gray)
    writeAt(12,11,tostring(assigned).."/"..tostring(#ids).." zugewiesen",
        assigned==#ids and #ids>0 and colors.lime or colors.yellow)

    -- Die komplette sichtbare GPS-Statusanzeige ist der Auswahl-Button.
    -- Keine zweite Stationsnummer / kein zweiter GPS-Button weiter unten.
    button(
        "basis_gps_station_open",
        34,11,
        " GPS Station #"..baseId.."  |  Hosts "..hostCount.."/4 ",
        colors.black,
        hostCount>=4 and colors.lime or colors.orange
    )

    writeAt(76,11,"SERVICE",colors.gray)
    local serviceText=(service.holder and tonumber(service.holder.qid)==tonumber(q.id))
        and ("belegt #"..tostring(service.holder.tid)) or "frei"
    writeAt(85,11,serviceText,service.holder and colors.yellow or colors.lime)

    -- BASISPLAETZE: GENAU FREI / #TURTLE UNTER B1-B8 IST DER BUTTON. EIN KLICK OEFFNET DAS POPUP.
    drawPanel(3,13,w-3,20,"BASISPLAETZE")
    local innerW=math.max(16,w-12)
    local slotW=math.max(7,math.floor(innerW/8))
    local sx=6

    for i=1,8 do
        local x=sx+(i-1)*slotW
        local tid=turtleAtBase(q,i-1)
        local bg=baseColor(i-1)

        writeAt(x,15," B"..i.." ",colors.black,bg)

        if tid then
            button("layout_slot_"..i,x,17," #"..tid.." ",colors.black,bg)
        else
            button("layout_slot_"..i,x,17," FREI ",colors.gray,colors.black)
        end
    end

    writeAt(6,19,"FREI oder Turtle anklicken -> Auswahlfenster fuer diesen Basisplatz.",colors.gray)

    -- QUARRY-AUFTEILUNG
    local splitTop=22
    local splitBottom=math.min(h-4,34)
    drawPanel(3,splitTop,w-3,splitBottom,"QUARRY-AUFTEILUNG")
    writeAt(6,splitTop+2,"Breite "..q.width.."  |  Laenge "..q.length.."  |  Worker "..#ids,colors.lightGray)

    local barX=6
    local barY=splitTop+4
    local barW=math.max(20,w-14)

    if #ids>0 and q.width>0 then
        local cursor=barX
        local used=0
        for idx,id in ipairs(ids) do
            local j=jobs[id]
            if j then
                local target=(idx==#ids) and (barW-used)
                    or math.max(1,math.floor((j.width/q.width)*barW))
                local b=quarryBase(q,id)
                local bg=b~=nil and baseColor(b) or colors.gray

                fill(cursor,barY,math.min(barX+barW-1,cursor+target-1),barY,bg)

                local firstCol=(j.offset or 0)+1
                local lastCol=(j.offset or 0)+(j.width or 0)
                local label="#"..id.." "..firstCol.."-"..lastCol

                if target>=#label then
                    button("basis_worker_detail_"..id,cursor,barY,label,colors.black,bg)
                elseif target>=3 then
                    button("basis_worker_detail_"..id,cursor,barY,"#"..id,colors.black,bg)
                end

                cursor=cursor+target
                used=used+target
            end
        end
    else
        writeAt(barX,barY,"Noch keine Worker zugeordnet.",colors.yellow)
    end

    local lx=6
    local ly=splitTop+6
    for _,id in ipairs(ids) do
        local j=jobs[id]
        local b=quarryBase(q,id)
        local text="#"..id.."  B"..(b~=nil and tostring(b+1) or "-")
        if j then text=text.."  "..tostring(j.width).." Sp." end
        local bw=#text+2
        if lx+bw>w-5 then lx=6;ly=ly+2 end
        button(
            "basis_worker_detail_"..id,
            lx,ly," "..text.." ",
            b~=nil and colors.black or colors.white,
            b~=nil and baseColor(b) or colors.gray
        )
        lx=lx+bw+2
    end

    -- TURTLE-AUSWAHL FUER B1-B8.
    if basisSlotTurtleSelectWindow and basisLayoutSelectedSlot~=nil then
        local slot=basisLayoutSelectedSlot
        local occupant=turtleAtBase(q,slot)
        local mw=math.min(72,w-10)
        local mh=math.min(22,h-10)
        local mx1=math.max(4,math.floor((w-mw)/2))
        local my1=math.max(6,math.floor((h-mh)/2))
        local mx2=mx1+mw
        local my2=my1+mh

        fill(mx1-1,my1-1,mx2+1,my2+1,baseColor(slot))
        fill(mx1,my1,mx2,my2,colors.black)
        drawPanel(mx1,my1,mx2,my2,"BASIS B"..(slot+1).." - TURTLE AUSWAEHLEN")

        writeAt(mx1+3,my1+2,
            occupant and ("Aktuell: Turtle #"..occupant) or "Aktuell: FREI",
            occupant and colors.white or colors.gray)
        writeAt(mx1+3,my1+4,"Nur aktive Turtles dieser Quarry:",colors.lightGray)

        local activeIds={}
        for _,tid in ipairs(qSortedIds(q)) do
            local t=turtles[tonumber(tid)]
            if t and online(t) then
                table.insert(activeIds,tonumber(tid))
            end
        end

        if #activeIds==0 then
            writeAt(mx1+3,my1+7,"Keine aktive Turtle in dieser Quarry.",colors.red)
        else
            local perPage=8
            local pages
            basisSlotTurtleSelectPage,pages=clampPage(basisSlotTurtleSelectPage,#activeIds,perPage)
            local first=(basisSlotTurtleSelectPage-1)*perPage+1
            local last=math.min(#activeIds,first+perPage-1)
            local yy=my1+7

            for i=first,last do
                local tid=activeIds[i]
                local current=quarryBase(q,tid)
                local selected=(current==slot)
                local label=" Turtle #"..tid
                if current~=nil then
                    label=label.."   aktuell B"..(current+1)
                end
                label=label.." "

                button(
                    "basis_slot_pick_turtle_"..tid,
                    mx1+4,yy,label,
                    selected and colors.black or colors.white,
                    selected and baseColor(slot) or colors.gray
                )
                yy=yy+2
            end

            drawCompactPager(
                "basis_slot_turtle_page",
                basisSlotTurtleSelectPage,pages,
                mx1+3,my2-4,mw-6
            )
        end

        if occupant then
            button("basis_slot_clear",mx1+3,my2-2," PLATZ FREIGEBEN ",colors.white,colors.red)
        end
        button("basis_slot_turtle_close",mx2-14,my2-2," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    -- GPS-AUSWAHL: NUR AKTIVE STATIONEN.
    if gpsBaseSelectWindow then
        local mw=math.min(72,w-10)
        local mh=math.min(22,h-10)
        local mx1=math.max(4,math.floor((w-mw)/2))
        local my1=math.max(6,math.floor((h-mh)/2))
        local mx2=mx1+mw
        local my2=my1+mh

        fill(mx1-1,my1-1,mx2+1,my2+1,colors.orange)
        fill(mx1,my1,mx2,my2,colors.black)
        drawPanel(mx1,my1,mx2,my2,"GPS STATION AUSWAEHLEN")

        writeAt(mx1+3,my1+2,"Quarry #"..q.id.." | Aktuell: Station #"..baseId,colors.white)
        writeAt(mx1+3,my1+4,"Nur aktuell aktive GPS Stationen:",colors.lightGray)

        local gpsIds=activeGpsBaseIds()
        if #gpsIds==0 then
            writeAt(mx1+3,my1+7,"Keine aktive GPS Station erkannt.",colors.red)
        else
            local perPage=8
            local pages
            gpsBaseSelectPage,pages=clampPage(gpsBaseSelectPage,#gpsIds,perPage)
            local first=(gpsBaseSelectPage-1)*perPage+1
            local last=math.min(#gpsIds,first+perPage-1)
            local gy=my1+7

            for i=first,last do
                local bid=gpsIds[i]
                local hosts=gpsHostsForBase(bid)
                local selected=(tonumber(q.gpsBaseId)==tonumber(bid))
                local label=(" GPS Station #%d   Hosts %d/4 "):format(bid,hosts)

                button(
                    "basis_gps_pick_"..bid,
                    mx1+4,gy,label,
                    selected and colors.black or colors.white,
                    selected and colors.lime or colors.gray
                )
                gy=gy+2
            end

            drawCompactPager("basis_gps_page",gpsBaseSelectPage,pages,mx1+3,my2-4,mw-6)
        end

        button("basis_gps_select_close",mx2-14,my2-2," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function valueField(id,y,label,value)
    local active=activeInputField==id
    writeAt(5,y,label,active and colors.cyan or colors.lightGray)
    local text=tostring(value or 0)
    local field="   "..text..string.rep(" ",math.max(0,10-#text)).." "
    button(
        "field_"..id,24,y,field,
        active and colors.black or colors.white,
        active and colors.cyan or colors.gray
    )
end

function wizardSelectedCount()
    local n=0;for _,v in pairs(wizard.selected) do if v then n=n+1 end end;return n
end

function drawNewQuarry()
    drawHeader("quarries")
    local w,h=monitor.getSize()
    button("back_quarries",3,6,"< Abbrechen",colors.white,colors.black)
    writeAt(3,8,"NEUE QUARRY",colors.cyan)

    if wizard.stage=="size" then
        writeAt(3,8,"NEUE QUARRY",colors.cyan)
        writeAt(3,10,"1 / 2  GROESSE",colors.lightBlue)

        local leftRight=math.max(42,math.floor(w*0.52))
        drawPanel(3,11,leftRight,22,"ABMESSUNGEN")
        valueField("length",13,"Laenge",wizard.length)
        valueField("width",15,"Breite",wizard.width)
        valueField("miningDepth",17,"Abbautiefe",wizard.miningDepth)
        valueField("startDepth",19,"Starttiefe (optional)",wizard.startDepth)

        local kx=leftRight+3
        local kRight=w-3
        drawPanel(kx,11,kRight,22,"ZAHLENFELD")

        local keysPad={
            {"1","2","3"},
            {"4","5","6"},
            {"7","8","9"},
            {"C","0","<-"}
        }

        local keyW=7
        local gap=2
        local totalW=keyW*3+gap*2
        local startX=kx+math.max(2,math.floor((kRight-kx+1-totalW)/2))
        local keypadY=13

        for r,rowKeys in ipairs(keysPad) do
            for c,key in ipairs(rowKeys) do
                local x=startX+(c-1)*(keyW+gap)
                local label
                if key=="<-" then label="  <-   " else label="   "..key.."   " end
                local fg,bg=colors.white,colors.gray
                if key=="C" then fg=colors.white;bg=colors.red
                elseif key=="<-" then fg=colors.black;bg=colors.orange
                elseif key=="0" then fg=colors.black;bg=colors.lightGray end
                button("num_"..key,x,keypadY+(r-1)*2,label,fg,bg)
            end
        end

        if activeInputField then
            writeAt(5,24,"Aktives Feld: "..activeInputField,colors.cyan)
        else
            writeAt(5,24,"Feld antippen, danach Zahl rechts waehlen.",colors.gray)
        end

        local valid=(wizard.length or 0)>0
            and (wizard.width or 0)>0
            and (wizard.miningDepth or 0)>0
            and (wizard.startDepth or 0)>=0

        button("wizard_next",5,26," WEITER ZUR TURTLE-AUSWAHL ",colors.black,valid and colors.lime or colors.gray)

        if not valid then
            writeAt(5,28,"Laenge, Breite und Mining-Tiefe muessen > 0 sein.",colors.yellow)
        end
    else
        writeAt(3,10,"2 / 2  TURTLES AUSWAEHLEN",colors.lightBlue)
        writeAt(3,12,"1 bis 8 freie Quarry-Worker auswaehlen.",colors.gray)
        local ids=availableForWizard()
        local y=14
        for _,id in ipairs(ids) do
            if y>h-7 then break end
            local t=turtles[id]
            local selected=wizard.selected[id]==true
            local mark=selected and "[x]" or "[ ]"
            local line=("%s  #%-5d  %-18s  Fuel %-6s  Coal %s"):format(mark,id,tostring(t.status or "ONLINE"):sub(1,18),tostring(t.fuel or "-"),tostring(t.coal or "-"))
            button("wiz_turtle_"..id,3,y,line,selected and colors.lime or colors.white,colors.black)
            y=y+1
        end
        local count=wizardSelectedCount()
        local valid=count>=1 and count<=8 and wizard.width>=count
        local preview="Ausgewaehlt: "..count
        if count>0 then
            local base=math.floor(wizard.width/count);local rem=wizard.width%count
            preview=preview..("  |  Streifen: %d"):format(base)..(rem>0 and (" ("..rem.."x +1)") or "")
        end
        writeAt(3,h-4,preview,valid and colors.lime or colors.yellow)
        button("wizard_back",3,h-2,"< Groesse",colors.white,colors.black)
        button("create_draft",18,h-2,"Quarry anlegen",colors.black,valid and colors.lime or colors.gray)
    end
    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end


function quarryHasTurtle(q,id)
    id=tonumber(id)
    if not q or not id then return false end
    for _,tid in ipairs(q.turtleIds or {}) do
        if tonumber(tid)==id then return true end
    end
    return false
end

function addTurtleToQuarry(q,id)
    id=tonumber(id)
    if not q or not id then return false,"Ungueltige Turtle" end
    if q.status~="KONFIGURATION" and q.status~="STARTFEHLER" then
        return false,"Turtles nur vor dem Start aenderbar"
    end
    if quarryHasTurtle(q,id) then return true end
    if #(q.turtleIds or {})>=8 then return false,"Maximal 8 Turtles" end
    if (tonumber(q.width) or 0)<(#(q.turtleIds or {})+1) then
        return false,"Quarry zu schmal fuer weitere Turtle"
    end
    local other=turtleQuarryId(id)
    if other and tonumber(other)~=tonumber(q.id) then
        return false,"Turtle #"..id.." ist Quarry #"..other.." zugeordnet"
    end
    local t=turtles[id]
    if not t then return false,"Turtle #"..id.." unbekannt" end
    if not online(t) then return false,"Turtle #"..id.." ist offline" end
    if not t.compatible then return false,"Turtle #"..id.." ist kein kompatibler Quarry-Worker" end

    q.turtleIds=q.turtleIds or {}
    table.insert(q.turtleIds,id)
    table.sort(q.turtleIds)
    q.jobs={}
    saveState()
    return true
end

function removeTurtleFromQuarry(q,id)
    id=tonumber(id)
    if not q or not id then return false,"Ungueltige Turtle" end
    if q.status~="KONFIGURATION" and q.status~="STARTFEHLER" then
        return false,"Turtles nur vor dem Start aenderbar"
    end
    local out={}
    local found=false
    for _,tid in ipairs(q.turtleIds or {}) do
        if tonumber(tid)==id then found=true else table.insert(out,tonumber(tid)) end
    end
    if not found then return true end
    q.turtleIds=out
    q.bases=q.bases or {}
    q.bases[id]=nil
    q.jobs={}
    saveState()
    return true
end

function toggleQuarryTurtle(q,id)
    if quarryHasTurtle(q,id) then return removeTurtleFromQuarry(q,id) end
    return addTurtleToQuarry(q,id)
end

function modalFrame(x1,y1,x2,y2,title)
    fill(x1,y1,x2,y2,colors.gray)
    fill(x1+1,y1+1,x2-1,y2-1,colors.black)
    writeAt(x1+3,y1,title,colors.cyan,colors.gray)
end

function drawQuarryDetail()
    drawHeader("quarries")
    local w,h=monitor.getSize()
    local q=quarryById(selectedQuarryId)
    if not q then page="quarry_list";return end

    if q.status=="COMPLETED" or quarryState(q)=="ABGESCHLOSSEN" then
        button("back_quarries",3,6," < QUARRIES ",colors.white,colors.gray)

        writeAt(w-22,6,"[",colors.red)
        button("delete_current_quarry",w-21,6," QUARRY LOESCHEN ",colors.red,colors.black)
        writeAt(w-4,6,"]",colors.red)

        local boxW=math.min(78,w-12)
        local x1=math.max(4,math.floor((w-boxW)/2))
        local x2=x1+boxW
        local y1=10
        local y2=24

        fill(x1-1,y1-1,x2+1,y2+1,colors.lime)
        fill(x1,y1,x2,y2,colors.black)

        writeAt(x1+5,y1+2,"==============================================",colors.lime)
        writeAt(x1+9,y1+4,"QUARRY ERFOLGREICH ABGESCHLOSSEN",colors.lime)
        writeAt(x1+5,y1+6,"==============================================",colors.lime)

        writeAt(x1+7,y1+8,"Quarry: #"..q.id.."  "..tostring(q.name or ""),colors.white)
        writeAt(x1+7,y1+9,"Groesse: "..q.length.." x "..q.width.." x "..q.miningDepth,colors.white)
        writeAt(x1+7,y1+10,"Worker: "..#(q.turtleIds or {}).." / "..#(q.turtleIds or {}).." fertig",colors.white)
        writeAt(x1+7,y1+11,"Fortschritt: 100.0%",colors.cyan)

        button("completed_new_quarry",x1+7,y1+13," + NEUE QUARRY ",colors.black,colors.lime)
        button("completed_back",x1+27,y1+13," UEBERSICHT ",colors.black,colors.lightBlue)
        button("delete_current_quarry",x1+46,y1+13," LOESCHEN ",colors.white,colors.red)

        drawPanel(3,27,w-3,math.min(h-2,36),"WORKER STATUS")
        local y=29
        for _,id in ipairs(qSortedIds(q)) do
            if y>h-4 then break end
            local b=quarryBase(q,id)
            writeAt(6,y,"#"..id,colors.cyan)
            if b~=nil then
                writeAt(14,y,"B"..(b+1),colors.black,baseColor(b))
            end
            writeAt(22,y,"FERTIG / BASIS / IDLE",colors.lime)
            y=y+1
        end

        writeAt(3,h,"Info: Quarry fertig. Worker sind fuer die naechste Quarry frei.",colors.gray)
        return
    end

    button("back_quarries",3,6," < QUARRIES ",colors.white,colors.gray)
    button("basis_window",17,6," BASIS-AUFBAU ",colors.black,colors.cyan)
    button("turtle_manage_open",34,6," TURTLES VERWALTEN ",colors.black,colors.lightBlue)

    -- Rot umrandeter Loeschbutton.
    writeAt(w-22,6,"[",colors.red)
    button("delete_current_quarry",w-21,6," QUARRY LOESCHEN ",colors.red,colors.black)
    writeAt(w-4,6,"]",colors.red)

    local gap=2
    local usable=w-8

    -- QUARRY bewusst kleiner, ABBAU breiter.
    local quarryW=math.max(22,math.floor(usable*0.23))
    local statusW=math.max(30,math.floor(usable*0.32))
    local abbW=usable-gap*2-quarryW-statusW

    local p1x1=3
    local p1x2=p1x1+quarryW-1
    local p2x1=p1x2+gap+1
    local p2x2=p2x1+abbW-1
    local p3x1=p2x2+gap+1
    local p3x2=w-3

    drawPanel(p1x1,9,p1x2,16,"QUARRY")
    drawMetric(p1x1+3,11,"ID:","#"..q.id,colors.cyan)
    drawMetric(p1x1+3,12,"Name:",q.name or ("Quarry "..q.id))
    drawMetric(p1x1+3,13,"Turtles:",#(q.turtleIds or {}))

    drawPanel(p2x1,9,p2x2,16,"ABBAU")
    drawMetric(p2x1+3,11,"Laenge:",q.length)
    drawMetric(p2x1+3,12,"Breite:",q.width)
    drawMetric(p2x1+3,13,"Abbautiefe:",q.miningDepth)
    drawMetric(p2x1+3,14,"Starttiefe:",q.startDepth)
    drawMetric(p2x1+3,15,"Gesamt:",(q.length or 0)*(q.width or 0)*(q.miningDepth or 0))

    drawPanel(p3x1,9,p3x2,16,"LIVE STATUS")
    local st=quarryState(q)
    drawMetric(p3x1+3,11,"Status:",st,statusColor(st))
    local started=0
    for _,id in ipairs(q.turtleIds or {}) do
        local j=q.jobs and q.jobs[tonumber(id)]
        if j and j.started then started=started+1 end
    end
    drawMetric(p3x1+3,12,"Gestartet:",started.."/"..#(q.turtleIds or {}))
    local pct=quarryProgress(q)
    writeAt(p3x1+3,13,"Fortschritt:",colors.gray)
    drawProgressBar(p3x1+15,13,math.max(8,p3x2-(p3x1+23)),pct)
    writeAt(p3x2-8,13,string.format("%5.1f%%",pct),colors.cyan)
    if tostring(q.status)=="STARTFEHLER" then
        local failText="unbekannt"
        local failColor=colors.red
        for _,tid in ipairs(q.turtleIds or {}) do
            local j=q.jobs and q.jobs[tonumber(tid)] or nil
            if j and (j.startFailReason or j.startFailed) then
                failText="#"..tostring(tid)..": "..tostring(j.startFailReason or j.status or "Startfehler")
                break
            end
        end
        drawMetric(p3x1+3,14,"Grund:",failText:sub(1,math.max(1,p3x2-p3x1-11)),failColor)
    else
        drawMetric(p3x1+3,14,"Breite/Worker:",#(q.turtleIds or {})>0 and math.floor(q.width/#q.turtleIds) or "-")
    end

    local actionY=18
    button("gps_map_open",46,actionY," GPS KARTE ",colors.black,colors.cyan)
    local gpsCount=gpsHostsForBase(q.gpsBaseId or q.id)
    writeAt(math.max(60,w-38),actionY,"GPS Basis "..tostring(q.gpsBaseId or q.id).." | Hosts "..gpsCount.."/4",gpsCount>=4 and colors.lime or colors.yellow)

    local canStart,startErr=quarryCanStart(q)
    if q.status=="KONFIGURATION" or q.status=="STARTFEHLER" then
        button("start_selected_quarry",3,actionY," START ",colors.black,canStart and colors.lime or colors.gray)
        if not canStart then writeAt(13,actionY,tostring(startErr),colors.yellow) end
    else
        button("pause_all",3,actionY," PAUSE ALLE ",colors.black,colors.yellow)
        button("resume_all",17,actionY," WEITER ALLE ",colors.black,colors.lime)
        button("base_all",32,actionY," BASIS ALLE ",colors.black,colors.lightBlue)
    end

    writeAt(3,21,"TURTLES  ("..#(q.turtleIds or {}).." / 8)",colors.cyan)
    writeAt(5,23,"ID",colors.gray)
    writeAt(14,23,"BASIS",colors.gray)
    writeAt(25,23,"STATUS",colors.gray)
    writeAt(52,23,"FUEL",colors.gray)
    writeAt(64,23,"COAL",colors.gray)
    writeAt(75,23,"FORTSCHRITT",colors.gray)
    writeAt(1,24,string.rep("-",w),colors.gray)

    local ids=qSortedIds(q)
    local listFirstY=25
    local listLastY=h-4
    local rowHeight=2
    local perPage=math.max(1,math.floor((listLastY-listFirstY+1)/rowHeight))
    local detailPages
    quarryDetailPage,detailPages=clampPage(quarryDetailPage,#ids,perPage)

    local firstIndex=(quarryDetailPage-1)*perPage+1
    local lastIndex=math.min(#ids,firstIndex+perPage-1)
    local y=listFirstY

    for idx=firstIndex,lastIndex do
        local id=ids[idx]

        local t=turtles[id] or {id=id}
        local j=q.jobs and q.jobs[id] or nil
        local b=quarryBase(q,id)
        local stat=cleanStatus((j and j.status) or t.status or (online(t) and "ONLINE" or "OFFLINE"))
        local pctT=tonumber((j and j.percent) or t.percent or 0) or 0

        button("q_detail_"..id,5,y," #"..id.." ",colors.cyan,colors.black)

        if b~=nil then
            writeAt(14,y,"  "..(b+1).."  ",colors.black,baseColor(b))
        else
            writeAt(14,y,"  -  ",colors.yellow)
        end

        writeAt(25,y,stat:sub(1,24),statusColor(stat))
        writeAt(52,y,tostring((j and j.fuel) or t.fuel or "-"),colors.white)
        writeAt(64,y,tostring((j and j.coal) or t.coal or "-"),colors.white)

        local barW=math.max(8,w-92)
        drawProgressBar(75,y,barW,pctT)
        writeAt(math.min(w-8,76+barW),y,string.format("%5.1f%%",pctT),colors.cyan)
        y=y+rowHeight
    end

    drawCompactPager("quarry_detail_page",quarryDetailPage,detailPages,3,h-2,w-6)

    -- GPS-Karte: reine Anzeige aus bereits empfangener Turtle-/GPS-Telemetrie.
    if gpsMapWindow then
        local mw=math.min(100,w-6)
        local mh=math.min(30,h-6)
        local x1=math.max(2,math.floor((w-mw)/2))
        local y1=math.max(4,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh
        fill(x1-1,y1-1,x2+1,y2+1,colors.gray)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"GPS KARTE - QUARRY #"..q.id.." - READ ONLY")

        local baseId=tonumber(q.gpsBaseId) or q.id
        local hostCount=gpsHostsForBase(baseId)
        writeAt(x1+3,y1+2,"GPS-Basis: "..baseId.." | Hosts: "..hostCount.."/4",
            hostCount>=4 and colors.lime or colors.yellow)

        local mapX1=x1+3
        local mapY1=y1+5
        local mapW=math.max(18,math.floor(mw*0.52))
        local mapH=math.max(8,mh-9)
        drawPanel(mapX1,mapY1,mapX1+mapW,mapY1+mapH,"TOP-DOWN")

        local qW=math.max(1,tonumber(q.width) or 1)
        local qL=math.max(1,tonumber(q.length) or 1)
        local innerW=math.max(4,mapW-4)
        local innerH=math.max(4,mapH-3)
        for _,tid in ipairs(qSortedIds(q)) do
            local t=turtles[tid] or {}
            local lx=t.gpsLocal and t.gpsLocal.x or t.x
            local lz=t.gpsLocal and t.gpsLocal.z or t.z
            if lx~=nil and lz~=nil then
                local relX=lx-(-2)+1
                local relZ=lz-2
                local px=mapX1+2+math.max(0,math.min(innerW-1,math.floor((relX/math.max(1,qW))*innerW)))
                local py=mapY1+2+math.max(0,math.min(innerH-1,math.floor((relZ/math.max(1,qL))*innerH)))
                local b=quarryBase(q,tid)
                -- Marker selbst ist anklickbar und fuehrt direkt zur Turtle-Detailansicht.
                button("gps_map_marker_"..tid,px,py,tostring(tid):sub(-1),b~=nil and colors.black or colors.cyan,b~=nil and baseColor(b) or colors.black)
            end
        end

        local tx=mapX1+mapW+3
        local ty=mapY1
        local textRight=x2-3
        local textW=math.max(14,textRight-tx+1)
        writeAt(tx,ty,"TURTLE GPS STATUS",colors.cyan);ty=ty+2

        -- Jeder Turtle-Eintrag wird zuerst in echte Display-Zeilen umgebrochen.
        -- Danach wird anhand der verfuegbaren Hoehe automatisch paginiert.
        local entries={}
        for _,tid in ipairs(qSortedIds(q)) do
            local t=turtles[tid] or {}
            local okGps=t.gpsReady and (tonumber(t.gpsHostCount) or 0)>=4
            local info="Local "..(type(t.gpsLocal)=="table" and (tostring(t.gpsLocal.x)..","..tostring(t.gpsLocal.y)..","..tostring(t.gpsLocal.z)) or "-")..
                " | Home "..tostring(t.gpsDistanceHome or "-").." | Fuel "..tostring(t.gpsFuelHomeRequired or "-").." "..(t.gpsFuelHomeSafe==false and "LOW" or "SAFE")
            local pass="Pass GPS: "..tostring(t.gpsPassCheck or "-")
            local lines={}
            for _,ln in ipairs(wrapText(info,textW)) do table.insert(lines,{ln,t.gpsFuelHomeSafe==false and colors.red or colors.gray}) end
            for _,ln in ipairs(wrapText(pass,textW)) do table.insert(lines,{ln,colors.gray}) end
            table.insert(entries,{tid=tid,ok=okGps,lines=lines,height=1+#lines+1})
        end
        local pageHeight=math.max(4,(y2-3)-ty+1)
        local pages={{}}; local used=0
        for _,e in ipairs(entries) do
            if used>0 and used+e.height>pageHeight then table.insert(pages,{});used=0 end
            table.insert(pages[#pages],e);used=used+e.height
        end
        gpsMapPage=math.max(1,math.min(gpsMapPage,#pages))
        for _,e in ipairs(pages[gpsMapPage] or {}) do
            button("gps_open_turtle_"..e.tid,tx,ty,"#"..e.tid.." "..(e.ok and "GPS OK" or "GPS WARN"),e.ok and colors.lime or colors.orange,colors.black)
            ty=ty+1
            for _,ln in ipairs(e.lines) do if ty>y2-3 then break end; writeAt(tx,ty,ln[1],ln[2]);ty=ty+1 end
            ty=ty+1
        end
        drawCompactPager("gps_map_page",gpsMapPage,#pages,tx,y2-2,textW)
        button("gps_map_close",x2-14,y2-1," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    -- Basis-Zuweisung Modal
    if basisAssignWindow then
        local mw=math.min(88,w-8)
        local mh=math.min(24,h-8)
        local x1=math.max(3,math.floor((w-mw)/2))
        local y1=math.max(6,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh

        fill(x1-1,y1-1,x2+1,y2+1,colors.gray)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"BASIS ZUWEISEN - QUARRY #"..q.id)

        writeAt(x1+3,y1+3,"1. Turtle waehlen",colors.lightGray)

        local basisPerPage=8
        local basisPages
        basisAssignPage,basisPages=clampPage(basisAssignPage,#ids,basisPerPage)
        local basisFirst=(basisAssignPage-1)*basisPerPage+1
        local basisLast=math.min(#ids,basisFirst+basisPerPage-1)

        local ty=y1+5
        local col=0
        for idx=basisFirst,basisLast do
            local id=ids[idx]
            local bx=x1+3+(col%4)*19
            local by=ty+math.floor(col/4)*2
            local b=quarryBase(q,id)
            local label=" #"..id..(b~=nil and ("  B"..(b+1)) or "").." "

            local fg=colors.cyan
            local bg=colors.black

            if b~=nil then
                fg=colors.black
                bg=baseColor(b)
            end

            if basisAssignSelectedId==id then
                fg=colors.white
                bg=b~=nil and baseColor(b) or colors.cyan
            end

            button(
                "basis_pick_turtle_"..id,bx,by,label,
                fg,bg
            )
            col=col+1
        end

        drawCompactPager("basis_assign_page",basisAssignPage,basisPages,x1+3,ty+4,mw-6)

        local sy=ty+7
        writeAt(x1+3,sy,"2. Basisplatz waehlen",colors.lightGray)
        local bx=x1+3
        for i=1,8 do
            local selected=basisAssignSelectedId and quarryBase(q,basisAssignSelectedId)==i-1
            local used=baseUsed(i-1,basisAssignSelectedId,q.id)
            local fg,bg=colors.black,baseColor(i-1)
            if used and not selected then fg=colors.gray;bg=colors.black end
            button("basis_assign_slot_"..i,bx,sy+2,"  "..i.."  ",fg,bg)
            bx=bx+7
        end

        -- GPS-Basis ist absichtlich nur in diesem Basis-Zuweisungsfenster sichtbar.
        local gpsY=y2-6
        local gpsBase=tonumber(q.gpsBaseId) or tonumber(q.id) or 1
        local gpsHosts=gpsHostsForBase(gpsBase)
        writeAt(x1+3,gpsY,"GPS-BASIS STATION",colors.lightGray)
        writeAt(x1+22,gpsY,"Basis "..gpsBase.." | Hosts "..gpsHosts.."/4",gpsHosts>=4 and colors.lime or colors.yellow)
        if q.status=="KONFIGURATION" or q.status=="STARTFEHLER" then
            button("basis_gps_minus",x2-18,gpsY," - ",colors.black,colors.lightGray)
            button("basis_gps_plus",x2-11,gpsY," + ",colors.black,colors.lightGray)
        else
            writeAt(x2-25,gpsY,"waehrend Lauf gesperrt",colors.gray)
        end

        writeAt(x1+3,y2-4,basisAssignSelectedId and ("Ausgewaehlt: Turtle #"..basisAssignSelectedId) or "Zuerst eine Turtle waehlen.",
            basisAssignSelectedId and colors.cyan or colors.yellow)
        button("basis_assign_close",x2-14,y2-2," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    -- Turtle-Verwaltung Modal bleibt erhalten
    if turtleManageWindow then
        local mw=math.min(88,w-8)
        local mh=math.min(26,h-8)
        local x1=math.max(3,math.floor((w-mw)/2))
        local y1=math.max(5,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh
        fill(x1-1,y1-1,x2+1,y2+1,colors.gray)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"TURTLES VERWALTEN - QUARRY #"..q.id)
        writeAt(x1+3,y1+3,"Anklicken = hinzufuegen / entfernen. Maximal 8.",colors.lightGray)

        local available={}
        for id,t in pairs(turtles) do
            if t.compatible~=false then table.insert(available,tonumber(id)) end
        end
        table.sort(available)

        local managePerPage=12
        local managePages
        turtleManagePage,managePages=clampPage(turtleManagePage,#available,managePerPage)
        local manageFirst=(turtleManagePage-1)*managePerPage+1
        local manageLast=math.min(#available,manageFirst+managePerPage-1)

        local ty=y1+5
        local c=0
        for idx=manageFirst,manageLast do
            local id=available[idx]
            local inside=quarryHasTurtle(q,id)
            local bx=x1+3+(c%4)*19
            local by=ty+math.floor(c/4)*2
            button("manage_turtle_"..id,bx,by," #"..id.." ",
                inside and colors.black or colors.cyan,
                inside and colors.lime or colors.black)
            c=c+1
        end
        drawCompactPager("turtle_manage_page",turtleManagePage,managePages,x1+3,y2-4,mw-6)
        button("turtle_manage_close",x2-14,y2-2," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    if deleteConfirmQuarryId==q.id then
        local mw=58
        local mh=11
        local x1=math.max(3,math.floor((w-mw)/2))
        local y1=math.max(7,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh
        fill(x1-1,y1-1,x2+1,y2+1,colors.red)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"QUARRY #"..q.id.." LOESCHEN")
        writeAt(x1+4,y1+4,"Diese Quarry wirklich dauerhaft loeschen?",colors.yellow)
        button("modal_delete_yes",x1+10,y1+7," JA, LOESCHEN ",colors.white,colors.red)
        button("modal_delete_no",x1+32,y1+7," NEIN ",colors.black,colors.lightGray)
    end

    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function turtleGroups()
    local groups={unassigned={}}
    for _,id in ipairs(allKnownIds()) do
        local qid=turtleQuarryId(id)
        if qid then
            groups[qid]=groups[qid] or {}
            table.insert(groups[qid],id)
        else table.insert(groups.unassigned,id) end
    end
    table.sort(groups.unassigned)
    for k,v in pairs(groups) do if k~="unassigned" then sortIdsByBase(v,quarries[tonumber(k)]) end end
    return groups
end

function drawTurtleList()
    drawHeader("turtles")
    local w,h=monitor.getSize()

    local known=allKnownIds()
    local live,offline,mining,paused,serviceCount,errorCount=0,0,0,0,0,0
    local totalFuel,totalCoal=0,0

    for _,id in ipairs(known) do
        local t=turtles[id] or {}
        local isOn=online(t)
        local st=cleanStatus(isOn and (t.status or "ONLINE") or "OFFLINE")
        local up=string.upper(st)

        if isOn then live=live+1 else offline=offline+1 end
        if up:find("MINING",1,true) then mining=mining+1 end
        if up:find("PAUS",1,true) then paused=paused+1 end
        if up:find("SERVICE",1,true) then serviceCount=serviceCount+1 end
        if up:find("FEHLER",1,true) or up:find("ERROR",1,true)
            or up:find("NOT-STOP",1,true) or up:find("KRITISCH",1,true) then
            errorCount=errorCount+1
        end

        if t.fuel~="unlimited" then totalFuel=totalFuel+(tonumber(t.fuel) or 0) end
        totalCoal=totalCoal+(tonumber(t.coal) or 0)
    end

    -- Kopfbereich deutlich voller und informativer.
    writeAt(3,6,"TURTLE FLEET",colors.cyan)
    writeAt(3,7,string.rep("-",math.max(1,w-5)),colors.gray)

    local cardY=9
    local gap=2
    local usable=w-6
    local cardW=math.max(16,math.floor((usable-gap*3)/4))
    local c1=3
    local c2=c1+cardW+gap
    local c3=c2+cardW+gap
    local c4=c3+cardW+gap

    drawPanel(c1,cardY,c1+cardW-1,cardY+5,"ONLINE")
    drawMetric(c1+2,cardY+2,"Online:",live,live>0 and colors.lime or colors.gray)
    drawMetric(c1+2,cardY+3,"Offline:",offline,offline>0 and colors.red or colors.gray)

    drawPanel(c2,cardY,c2+cardW-1,cardY+5,"ARBEIT")
    drawMetric(c2+2,cardY+2,"Mining:",mining,mining>0 and colors.lime or colors.gray)
    drawMetric(c2+2,cardY+3,"Pause:",paused,paused>0 and colors.yellow or colors.gray)

    drawPanel(c3,cardY,c3+cardW-1,cardY+5,"SERVICE")
    drawMetric(c3+2,cardY+2,"Service:",serviceCount,serviceCount>0 and colors.orange or colors.gray)
    drawMetric(c3+2,cardY+3,"Fehler:",errorCount,errorCount>0 and colors.red or colors.lime)

    drawPanel(c4,cardY,math.min(w-3,c4+cardW-1),cardY+5,"RESSOURCEN")
    drawMetric(c4+2,cardY+2,"Fuel:",math.floor(totalFuel),colors.white)
    drawMetric(c4+2,cardY+3,"Coal:",totalCoal,colors.white)

    local tableTop=16
    drawPanel(3,tableTop,w-3,h-3,"TURTLES")

    -- Responsive Spalten.
    local xID=5
    local xQ=13
    local xBase=29
    local xStatus=39
    local xFuel=68
    local xCoal=79
    local xGps=90
    local xPct=106

    writeAt(xID,tableTop+2,"ID",colors.gray)
    writeAt(xQ,tableTop+2,"ZUORDNUNG",colors.gray)
    writeAt(xBase,tableTop+2,"BASIS",colors.gray)
    writeAt(xStatus,tableTop+2,"STATUS",colors.gray)
    writeAt(xFuel,tableTop+2,"FUEL",colors.gray)

    if w>=88 then writeAt(xCoal,tableTop+2,"COAL",colors.gray) end
    if w>=103 then writeAt(xGps,tableTop+2,"GPS",colors.gray) end
    if w>=118 then writeAt(xPct,tableTop+2,"FORTSCHRITT",colors.gray) end

    writeAt(4,tableTop+3,string.rep("-",math.max(1,w-8)),colors.gray)

    local groups=turtleGroups()
    local rows={}

    table.insert(rows,{kind="header",name="NICHT ZUGEORDNET",color=colors.yellow})
    for _,id in ipairs(groups.unassigned or {}) do
        table.insert(rows,{kind="turtle",id=id,qid=nil})
    end
    if #(groups.unassigned or {})==0 then table.insert(rows,{kind="empty"}) end

    local qids={}
    for k,_ in pairs(groups) do
        if k~="unassigned" then table.insert(qids,tonumber(k)) end
    end
    table.sort(qids)

    for _,qid in ipairs(qids) do
        local q=quarries[qid]
        table.insert(rows,{
            kind="header",
            name="QUARRY "..qid.." - "..tostring(q and q.name or ""),
            color=colors.cyan
        })
        for _,id in ipairs(groups[qid] or {}) do
            table.insert(rows,{kind="turtle",id=id,qid=qid})
        end
    end

    local firstY=tableTop+4
    local lastY=h-6
    local perPage=math.max(4,lastY-firstY+1)
    local pages
    turtleListPage,pages=clampPage(turtleListPage,#rows,perPage)

    local first=(turtleListPage-1)*perPage+1
    local last=math.min(#rows,first+perPage-1)
    local y=firstY

    for i=first,last do
        local r=rows[i]

        if r.kind=="header" then
            fill(4,y,w-4,y,colors.gray)
            writeAt(6,y,r.name,r.color or colors.cyan,colors.gray)

        elseif r.kind=="empty" then
            writeAt(6,y,"Keine Turtles",colors.gray)

        else
            local id=r.id
            local t=turtles[id] or {}
            local q=r.qid and quarries[r.qid] or nil
            local b=q and quarryBase(q,id) or nil
            local isOn=online(t)
            local st=cleanStatus(isOn and tostring(t.status or "ONLINE") or "OFFLINE")
            local pct=tonumber(t.percent or 0) or 0

            button("open_turtle_"..id,xID,y,"#"..id,colors.cyan,colors.black)
            writeAt(xQ,y,q and ("Quarry "..r.qid) or "-",q and colors.white or colors.yellow)

            if b~=nil then
                writeAt(xBase,y," "..(b+1).." ",colors.black,baseColor(b))
            else
                writeAt(xBase,y," - ",colors.gray)
            end

            writeAt(xStatus,y,st:sub(1,26),statusColor(st))
            writeAt(xFuel,y,tostring(t.fuel or "-"),colors.white)

            if w>=88 then
                writeAt(xCoal,y,tostring(t.coal or "-"),colors.white)
            end

            if w>=103 then
                local gpsText
                local gpsColor
                if t.gpsReady and (tonumber(t.gpsHostCount) or 0)>=4 then
                    gpsText="OK "..tostring(t.gpsHostCount).."/4"
                    gpsColor=colors.lime
                elseif t.gpsReady then
                    gpsText="WARN "..tostring(t.gpsHostCount or 0).."/4"
                    gpsColor=colors.yellow
                else
                    gpsText="OFF"
                    gpsColor=colors.red
                end
                writeAt(xGps,y,gpsText,gpsColor)
            end

            if w>=118 then
                local barW=math.max(6,w-xPct-10)
                drawProgressBar(xPct,y,barW,pct)
                writeAt(math.min(w-8,xPct+barW+1),y,string.format("%4.1f%%",pct),colors.cyan)
            end
        end

        y=y+1
    end

    drawCompactPager("turtles_page",turtleListPage,pages,5,h-5,w-10)

    -- Untere Kurzinfo, damit der freie Bereich sinnvoll genutzt wird.
    local footer="Online "..live.."/"..#known..
        "  |  Mining "..mining..
        "  |  Pause "..paused..
        "  |  Service "..serviceCount..
        "  |  Fehler "..errorCount
    writeAt(5,h-3,footer,errorCount>0 and colors.red or colors.lightGray)

    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function drawGpsOverview()
    drawHeader("gps")
    local w,h=monitor.getSize()

    local activeBases=activeGpsBaseIds()
    local knownBases=knownGpsBaseIds()
    local _,onlineHosts,expectedHosts,allComplete=gpsFleetSummary()

    local gpsReadyTurtles=0
    local gpsWarnTurtles=0
    local gpsErrorTurtles=0
    local errorIds={}
    for id,t in pairs(turtles) do
        if online(t) then
            local hasErr=t.gpsError and tostring(t.gpsError)~=""
            if t.gpsReady and (tonumber(t.gpsHostCount) or 0)>=4 and not hasErr then
                gpsReadyTurtles=gpsReadyTurtles+1
            elseif hasErr then
                gpsErrorTurtles=gpsErrorTurtles+1
                table.insert(errorIds,tonumber(id))
            else
                gpsWarnTurtles=gpsWarnTurtles+1
            end
        end
    end
    table.sort(errorIds)

    writeAt(3,6,"GPS CONTROL",colors.cyan)
    writeAt(3,7,string.rep("-",math.max(1,w-5)),colors.gray)

    local top=9
    local gap=2
    local cardW=math.max(18,math.floor((w-6-gap*3)/4))
    local c1=3
    local c2=c1+cardW+gap
    local c3=c2+cardW+gap
    local c4=c3+cardW+gap

    drawPanel(c1,top,c1+cardW-1,top+5,"GPS STATUS")
    drawMetric(c1+2,top+2,"System:",(#activeBases>0 and allComplete) and "BEREIT" or (#activeBases>0 and "WARNUNG" or "OFFLINE"),
        (#activeBases>0 and allComplete) and colors.lime or (#activeBases>0 and colors.yellow or colors.red))
    drawMetric(c1+2,top+3,"Stationen:",#activeBases.." aktiv",#activeBases>0 and colors.cyan or colors.red)

    drawPanel(c2,top,c2+cardW-1,top+5,"HOSTS")
    drawMetric(c2+2,top+2,"Online:",onlineHosts,onlineHosts>0 and colors.lime or colors.red)
    drawMetric(c2+2,top+3,"Erwartet:",expectedHosts,expectedHosts>0 and colors.white or colors.gray)

    drawPanel(c3,top,c3+cardW-1,top+5,"TURTLE GPS")
    drawMetric(c3+2,top+2,"Bereit:",gpsReadyTurtles,gpsReadyTurtles>0 and colors.lime or colors.gray)
    drawMetric(c3+2,top+3,"Warnung:",gpsWarnTurtles,gpsWarnTurtles>0 and colors.yellow or colors.gray)

    drawPanel(c4,top,math.min(w-3,c4+cardW-1),top+5,"FEHLER")
    drawMetric(c4+2,top+2,"GPS Fehler:",gpsErrorTurtles,gpsErrorTurtles>0 and colors.red or colors.lime)
    if gpsErrorTurtles>0 then
        button("gps_error_summary_open",c4+2,top+3," DETAILS ",colors.black,colors.orange)
    else
        writeAt(c4+2,top+3,"Keine Fehler",colors.lime)
    end

    local listTop=16
    local split=math.max(48,math.floor(w*0.46))
    drawPanel(3,listTop,split,h-3,"GPS STATIONEN")
    drawPanel(split+2,listTop,w-3,h-3,"FLEET DIAGNOSE")

    local ids=knownBases
    local firstY=listTop+3
    local lastY=h-7
    local rowH=3
    local perPage=math.max(1,math.floor((lastY-firstY+1)/rowH))
    local pages
    gpsOverviewPage,pages=clampPage(gpsOverviewPage,#ids,perPage)
    local first=(gpsOverviewPage-1)*perPage+1
    local last=math.min(#ids,first+perPage-1)
    local y=firstY

    if #ids==0 then
        writeAt(6,y,"Keine GPS-Station erkannt.",colors.red)
    else
        for idx=first,last do
            local bid=ids[idx]
            local hc=gpsHostsForBase(bid)
            local status=hc>=4 and "AKTIV" or (hc>0 and "WARNUNG" or "OFFLINE")
            local statusCol=hc>=4 and colors.lime or (hc>0 and colors.yellow or colors.red)
            local qs={}
            local tc=0
            for qid,q in pairs(quarries) do
                if tonumber(q.gpsBaseId)==tonumber(bid) then
                    table.insert(qs,"Q"..tostring(qid))
                    tc=tc+#(q.turtleIds or {})
                end
            end
            table.sort(qs)

            button("gps_station_open_"..bid,6,y," GPS Station #"..bid.." ",colors.black,hc>=4 and colors.lime or colors.orange)

            local sx=25
            local hx=math.max(sx+10,split-15)
            writeClamped(sx,y,status,hx-2,statusCol)
            writeClamped(hx,y,"Hosts "..hc.."/4",split-3,hc>=4 and colors.lime or colors.yellow)

            writeClamped(6,y+1,"Quarry: "..(#qs>0 and table.concat(qs,",") or "-").." | Turtles: "..tc,split-3,colors.lightGray)
            y=y+rowH
        end
    end
    drawCompactPager("gps_overview_page",gpsOverviewPage,pages,6,h-5,split-9)

    local dx=split+5
    local dy=listTop+3
    local diagRight=w-6
    writeAt(dx,dy,"LIVE CHECK",colors.cyan)
    dy=dy+2

    local diagRows={}
    for _,id in ipairs(allKnownIds()) do
        local t=turtles[id]
        if t and online(t) then
            local ready=t.gpsReady and (tonumber(t.gpsHostCount) or 0)>=4
            local state=ready and "OK" or "WARN"
            local col=ready and colors.lime or colors.yellow
            if t.gpsError and tostring(t.gpsError)~="" then state="FEHLER";col=colors.red end
            table.insert(diagRows,{id=id,t=t,state=state,col=col})
        end
    end

    for _,e in ipairs(diagRows) do
        if dy>h-7 then break end
        local t=e.t
        local cId=dx
        local cState=dx+7
        local cGps=dx+17
        local cHosts=dx+27
        local cHome=dx+40

        writeAt(cId,dy,"#"..e.id,colors.cyan)

        if e.state=="FEHLER" then
            button("gps_error_turtle_"..e.id,cState,dy," FEHLER ",colors.black,colors.red)
        else
            writeClamped(cState,dy,e.state,cGps-2,e.col)
        end

        writeClamped(cGps,dy,"GPS "..tostring(t.gpsBaseId or "-"),cHosts-2,colors.lightGray)
        writeClamped(cHosts,dy,"Hosts "..tostring(t.gpsHostCount or 0).."/4",cHome-2,colors.lightGray)
        writeClamped(cHome,dy,"Home "..tostring(t.gpsDistanceHome or "-"),diagRight,colors.white)

        dy=dy+1
        local detail="Pass "..tostring(t.gpsPassCheck or "-")
        if t.gpsFuelHomeSafe==false then detail=detail.." | FUEL LOW" end
        writeClamped(dx+2,dy,detail,diagRight,t.gpsFuelHomeSafe==false and colors.red or colors.gray)
        dy=dy+2
    end

    if gpsStationDetailId then
        local bid=tonumber(gpsStationDetailId)
        local mw=math.min(104,w-8)
        local mh=math.min(30,h-8)
        local x1=math.max(3,math.floor((w-mw)/2))
        local y1=math.max(5,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh
        fill(x1-1,y1-1,x2+1,y2+1,colors.cyan)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"GPS STATION #"..tostring(bid).." - DETAILS")

        local hosts={}
        for hid,gh in pairs(gpsHosts) do
            if tonumber(gh.gpsBaseId)==bid then table.insert(hosts,{id=tonumber(hid),h=gh}) end
        end
        table.sort(hosts,function(a,b) return a.id<b.id end)

        local active=0
        for _,e in ipairs(hosts) do
            if now()-(e.h.lastSeen or -9999)<=GPS_HOST_TIMEOUT then active=active+1 end
        end

        writeAt(x1+3,y1+2,"Status: "..(active>=4 and "AKTIV" or (active>0 and "WARNUNG" or "OFFLINE")),active>=4 and colors.lime or (active>0 and colors.yellow or colors.red))
        writeAt(x1+24,y1+2,"Hosts: "..active.."/4",active>=4 and colors.lime or colors.yellow)

        local leftX=x1+3
        local rightX=x1+math.floor(mw*0.52)
        local leftRight=rightX-3
        writeAt(leftX,y1+4,"HOSTS",colors.cyan)

        local hy=y1+6
        for idx,e in ipairs(hosts) do
            if hy>y2-5 then break end
            local age=math.max(0,now()-(e.h.lastSeen or now()))
            local on=age<=GPS_HOST_TIMEOUT

            local cId=leftX
            local cState=leftX+8
            local cOrdinal=leftX+19
            local cAge=leftX+31
            local cPos=leftX+43

            writeAt(cId,hy,"#"..e.id,on and colors.lime or colors.red)
            writeClamped(cState,hy,on and "ONLINE" or "OFFLINE",cOrdinal-2,on and colors.lime or colors.red)

            -- Einzelner Host innerhalb dieser Station: 1/4, 2/4, 3/4, 4/4.
            writeClamped(cOrdinal,hy,"Host "..tostring(idx).."/4",cAge-2,colors.lightGray)
            writeClamped(cAge,hy,string.format("%.1fs",age),cPos-2,colors.gray)
            writeClamped(cPos,hy,"X "..tostring(e.h.x or "-").." Y "..tostring(e.h.y or "-").." Z "..tostring(e.h.z or "-"),leftRight,colors.white)
            hy=hy+2
        end
        if #hosts==0 then writeAt(leftX,hy,"Keine Host-Telemetrie.",colors.red) end

        writeAt(rightX,y1+4,"TURTLES / DIAGNOSE",colors.cyan)
        local members={}
        for id,t in pairs(turtles) do
            if tonumber(t.gpsBaseId)==bid then table.insert(members,tonumber(id)) end
        end
        table.sort(members)

        local per=math.max(1,math.floor((y2-y1-10)/3))
        local pgs
        gpsStationDetailPage,pgs=clampPage(gpsStationDetailPage,#members,per)
        local fi=(gpsStationDetailPage-1)*per+1
        local la=math.min(#members,fi+per-1)
        local ty=y1+6

        if #members==0 then
            writeAt(rightX,ty,"Keine Turtle nutzt diese Station.",colors.gray)
        else
            for i=fi,la do
                local tid=members[i]
                local t=turtles[tid] or {}
                local ready=t.gpsReady and (tonumber(t.gpsHostCount) or 0)>=4
                local hasErr=t.gpsError and tostring(t.gpsError)~=""
                local state=ready and "OK" or "WARN"
                local col=ready and colors.lime or colors.yellow
                if hasErr then state="FEHLER";col=colors.red end

                button("gps_detail_turtle_"..tid,rightX,ty," #"..tid.." ",colors.black,col)

                local cState=rightX+8
                local cQ=rightX+18
                local cHome=rightX+28
                if hasErr then
                    button("gps_error_turtle_"..tid,cState,ty," FEHLER ",colors.black,colors.red)
                else
                    writeClamped(cState,ty,state,cQ-2,col)
                end
                writeClamped(cQ,ty,"Q"..tostring(t.quarryId or "-"),cHome-2,colors.lightGray)
                writeClamped(cHome,ty,"Home "..tostring(t.gpsDistanceHome or "-"),x2-3,colors.lightGray)

                ty=ty+1
                local err=hasErr and tostring(t.gpsError) or "-"
                writeClamped(rightX+2,ty,"Pass "..tostring(t.gpsPassCheck or "-").." | Err "..err,x2-3,hasErr and colors.red or colors.gray)
                ty=ty+2
            end
        end

        drawCompactPager("gps_station_detail_page",gpsStationDetailPage,pgs,rightX,y2-3,math.max(16,x2-rightX-4))
        button("gps_station_detail_close",x2-14,y2-1," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    if gpsErrorDetailTurtleId then
        local tid=tonumber(gpsErrorDetailTurtleId)
        local t=tid and turtles[tid] or nil
        local mw=math.min(88,w-8)
        local mh=math.min(20,h-8)
        local x1=math.max(3,math.floor((w-mw)/2))
        local y1=math.max(5,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh

        fill(x1-1,y1-1,x2+1,y2+1,colors.red)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"GPS FEHLER - TURTLE #"..tostring(tid or "-"))

        if not t then
            writeAt(x1+3,y1+3,"Turtle nicht gefunden.",colors.red)
        else
            local world=type(t.gpsWorld)=="table" and (tostring(t.gpsWorld.x)..","..tostring(t.gpsWorld.y)..","..tostring(t.gpsWorld.z)) or "-"
            local localPos=type(t.gpsLocal)=="table" and (tostring(t.gpsLocal.x)..","..tostring(t.gpsLocal.y)..","..tostring(t.gpsLocal.z)) or "-"
            local home=type(t.gpsHome)=="table" and (tostring(t.gpsHome.x)..","..tostring(t.gpsHome.y)..","..tostring(t.gpsHome.z)) or "-"

            local rows={
                {"Fehler",tostring(t.gpsError or "-"),colors.red},
                {"GPS Station",tostring(t.gpsBaseId or "-"),colors.white},
                {"Hosts",tostring(t.gpsHostCount or 0).."/4",colors.white},
                {"GPS Ready",t.gpsReady and "JA" or "NEIN",t.gpsReady and colors.lime or colors.red},
                {"Pass Check",tostring(t.gpsPassCheck or "-"),colors.yellow},
                {"World",world,colors.white},
                {"Local",localPos,colors.white},
                {"Home",home,colors.white},
                {"Home Distanz",tostring(t.gpsDistanceHome or "-"),colors.white},
                {"Fuel Home",tostring(t.gpsFuelHomeRequired or "-").." | Safe "..tostring(t.gpsFuelHomeSafe),t.gpsFuelHomeSafe==false and colors.red or colors.white}
            }

            local yy=y1+2
            for _,r in ipairs(rows) do
                if yy>=y2-2 then break end
                writeAt(x1+3,yy,r[1]..":",colors.gray)
                writeClamped(x1+20,yy,r[2],x2-3,r[3])
                yy=yy+1
            end
        end

        button("gps_error_detail_close",x2-14,y2-1," SCHLIESSEN ",colors.black,colors.lightGray)
    end

    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function drawTurtleDetail()
    drawHeader("turtles")
    local w,h=monitor.getSize()
    local id=tonumber(selectedTurtleId)
    local t=id and turtles[id] or nil
    if not id then page="turtle_list";return end
    t=t or {id=id}

    local qid=turtleQuarryId(id)
    local q=qid and quarryById(qid) or nil
    local qb=q and quarryBase(q,id) or nil
    local isOnline=online(t)
    local st=cleanStatus(isOnline and (t.status or "ONLINE") or "OFFLINE")

    -- Header row: back, title, compact assignment/state.
    button("back_turtles",3,5,turtleDetailReturnPage=="quarry_detail" and "< QUARRY" or "< TURTLES",colors.white,colors.black)
    writeAt(3,7,"TURTLE #"..id,colors.cyan)
    writeAt(15,7,isOnline and "ONLINE" or "OFFLINE",isOnline and colors.lime or colors.red)
    if qid then
        writeAt(math.max(28,w-27),7,"Quarry "..qid.."  |  Basis "..(qb~=nil and tostring(qb+1) or "-"),colors.lightGray)
    else
        writeAt(math.max(28,w-23),7,"Nicht zugeordnet",colors.yellow)
    end

    -- Responsive three-column layout. On smaller monitors it falls back to two columns.
    local margin=3
    local gap=2
    local top=9
    local bottom=math.max(top+12,h-6)
    local usable=w-(margin*2)-gap*2
    local threeCols=usable>=72
    local colW=threeCols and math.floor(usable/3) or math.floor((w-margin*2-gap)/2)
    local x1=margin
    local x2=x1+colW+gap
    local x3=threeCols and (x2+colW+gap) or x1
    local right1=x1+colW-1
    local right2=x2+colW-1
    local right3=threeCols and math.min(w-margin,x3+colW-1) or right1

    -- LEFT: identity and assignment.
    local leftBottom=threeCols and bottom or math.min(bottom,top+11)
    drawPanel(x1,top,right1,leftBottom,"IDENTITAET")
    local ly=top+2
    drawMetric(x1+2,ly,"Programm:",displayProgramName(t.program));ly=ly+2
    drawMetric(x1+2,ly,"Label:",(t.label and tostring(t.label)~="") and t.label or "Nicht gesetzt");ly=ly+2
    drawMetric(x1+2,ly,"Zuordnung:",qid and ("Quarry "..qid) or "Keine",qid and colors.cyan or colors.yellow);ly=ly+2
    drawMetric(x1+2,ly,"Basis:",qb~=nil and tostring(qb+1) or "-");ly=ly+2
    drawMetric(x1+2,ly,"Worker:",t.worker and (tostring(t.worker).."/"..tostring(t.workers or "-")) or "-")

    -- MIDDLE: only live operational values, easy to scan.
    drawPanel(x2,top,right2,leftBottom,"LIVE STATUS")
    local my=top+2
    drawMetric(x2+2,my,"Status:",st,statusColor(st));my=my+2
    drawMetric(x2+2,my,"Fuel:",t.fuel or "-");my=my+2
    drawMetric(x2+2,my,"Coal:",t.coal or "-");my=my+2
    drawMetric(x2+2,my,"Effektiv:",t.effectiveFuel or "-");my=my+2
    local inv=tostring(t.inventory or "-").."/"..tostring(t.inventoryMax or 15)
    drawMetric(x2+2,my,"Inventar:",inv)

    if threeCols then
        -- RIGHT: work/navigation data.
        drawPanel(x3,top,right3,bottom,"ARBEIT & POSITION")
        local ry=top+2
        drawMetric(x3+2,ry,"Position:","X "..tostring(t.x or "-").."  Y "..tostring(t.y or "-").."  Z "..tostring(t.z or "-"));ry=ry+2
        drawMetric(x3+2,ry,"Richtung:",t.dir or "-");ry=ry+2
        local remainingHeight="-"
        if q then
            local md=tonumber(q.miningDepth) or 0
            local workerWidth=tonumber(t.workerWidth) or tonumber(t.rows) or 0
            local qLength=tonumber(t.length) or tonumber(q.length) or 0
            local minedHeight=0
            if workerWidth>0 and qLength>0 then
                minedHeight=(tonumber(t.done) or 0)/(workerWidth*qLength)
            elseif tonumber(t.pass) then
                minedHeight=math.max(0,(tonumber(t.pass)-1)*3)
            end
            remainingHeight=math.max(0,md-minedHeight)
            remainingHeight=string.format("%.1f / %d",remainingHeight,md)
        end
        drawMetric(x3+2,ry,"Resthoehe:",remainingHeight,colors.cyan);ry=ry+2
        drawMetric(x3+2,ry,"Pass:",tostring(t.pass or "-").."/"..tostring(t.passes or "-"));ry=ry+2
        drawMetric(x3+2,ry,"Reihe:",tostring(t.row or "-").."/"..tostring(t.rows or "-"));ry=ry+2
        drawMetric(x3+2,ry,"Moves:",t.moves or "-");ry=ry+2
        drawMetric(x3+2,ry,"Done:",tostring(t.done or "-").."/"..tostring(t.total or "-"));ry=ry+2
        local pct=tonumber(t.percent or 0) or 0
        writeAt(x3+2,ry,"Fortschritt",colors.gray);ry=ry+1
        local barW=math.max(8,(right3-x3)-6)
        drawProgressBar(x3+2,ry,barW,pct)
        writeAt(math.min(right3-6,x3+2+barW+1),ry,string.format("%.1f%%",pct),colors.cyan)
    else
        -- Small monitor: full-width lower panel instead of squeezing everything into the left edge.
        local lowerTop=leftBottom+2
        drawPanel(x1,lowerTop,w-margin,bottom,"ARBEIT & POSITION")
        local ry=lowerTop+2
        drawMetric(x1+2,ry,"Position:","X "..tostring(t.x or "-").."  Y "..tostring(t.y or "-").."  Z "..tostring(t.z or "-"));ry=ry+2
        local remainingHeight="-"
        if q then
            local md=tonumber(q.miningDepth) or 0
            local workerWidth=tonumber(t.workerWidth) or tonumber(t.rows) or 0
            local qLength=tonumber(t.length) or tonumber(q.length) or 0
            local minedHeight=0
            if workerWidth>0 and qLength>0 then minedHeight=(tonumber(t.done) or 0)/(workerWidth*qLength)
            elseif tonumber(t.pass) then minedHeight=math.max(0,(tonumber(t.pass)-1)*3) end
            remainingHeight=string.format("%.1f / %d",math.max(0,md-minedHeight),md)
        end
        drawMetric(x1+2,ry,"Resthoehe:",remainingHeight,colors.cyan);ry=ry+2
        drawMetric(x1+2,ry,"Pass/Reihe:",tostring(t.pass or "-").."/"..tostring(t.passes or "-").."   "..tostring(t.row or "-").."/"..tostring(t.rows or "-"));ry=ry+2
        drawMetric(x1+2,ry,"Moves:",t.moves or "-");ry=ry+2
        local pct=tonumber(t.percent or 0) or 0
        writeAt(x1+2,ry,"Fortschritt "..string.format("%.1f%%",pct),colors.gray);ry=ry+1
        drawProgressBar(x1+2,ry,math.max(10,w-margin*2-8),pct)
    end

    -- Bottom action bar. Compact, separated from information panels.
    if t.compatible and qid then
        local ay=h-3
        writeAt(3,ay-1,"STEUERUNG",colors.cyan)
        local acts={
            {"td_pause","PAUSE",colors.yellow},
            {"td_resume","WEITER",colors.lime},
            {"td_base","BASE",colors.lightBlue},
            {"td_service","SERVICE",colors.orange},
            {"td_abort","ABBRUCH",colors.red}
        }
        local bx=3
        local debugLabel=" DEBUG / GPS "
        local debugX=math.max(3,w-#debugLabel-2)
        for _,a in ipairs(acts) do
            local label=" "..a[2].." "
            if bx+#label>=debugX-1 then break end
            button(a[1],bx,ay,label,a[3],colors.gray)
            bx=bx+#label+2
        end
        button("td_debug",debugX,ay,debugLabel,colors.black,colors.cyan)
    end

    if debugGpsWindow then
        local mw=math.min(96,w-6)
        local mh=math.min(30,h-6)
        local x1=math.max(2,math.floor((w-mw)/2))
        local y1=math.max(4,math.floor((h-mh)/2))
        local x2=x1+mw
        local y2=y1+mh
        fill(x1-1,y1-1,x2+1,y2+1,colors.gray)
        fill(x1,y1,x2,y2,colors.black)
        drawPanel(x1,y1,x2,y2,"DEBUG / GPS - READ ONLY - TURTLE #"..id)

        local function xyz(v)
            if type(v)~="table" then return "- / - / -" end
            return tostring(v.x or "-").." / "..tostring(v.y or "-").." / "..tostring(v.z or "-")
        end
        local function delta(ax,ay,az,bx,by,bz)
            if ax==nil or ay==nil or az==nil or bx==nil or by==nil or bz==nil then return "- / - / -" end
            return tostring(ax-bx).." / "..tostring(ay-by).." / "..tostring(az-bz)
        end

        local ey=y1+2
        writeAt(x1+3,ey,"STATE / JOB",colors.cyan); ey=ey+1
        writeAt(x1+3,ey,"Status: "..st.." | Quarry "..tostring(qid or "-").." | Worker "..tostring(t.worker or "-").."/"..tostring(t.workers or "-").." | Basis "..tostring(qb~=nil and qb+1 or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"STATE: "..tostring(t.x or "-").." / "..tostring(t.y or "-").." / "..tostring(t.z or "-").." | dir "..tostring(t.dir or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"WORK:  "..tostring(t.workX or "-").." / "..tostring(t.workY or "-").." / "..tostring(t.workZ or "-").." | dir "..tostring(t.workDir or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"Pass "..tostring(t.pass or "-").."/"..tostring(t.passes or "-").." | Reihe "..tostring(t.row or "-").."/"..tostring(t.workerWidth or "-").." | Spalte "..tostring(t.currentColumn or "-").."/"..tostring(t.length or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"Fuel "..tostring(t.fuel or "-").." | Coal "..tostring(t.coal or "-").." | Effective "..tostring(t.effectiveFuel or "-"),colors.white); ey=ey+2

        writeAt(x1+3,ey,"GPS / HOME",colors.cyan); ey=ey+1
        writeAt(x1+3,ey,"GPS "..(t.gpsReady and "READY" or "NICHT BEREIT").." | Basis "..tostring(t.gpsBaseId or "-").." | Hosts "..tostring(t.gpsHostCount or 0).."/4",t.gpsReady and colors.lime or colors.red); ey=ey+1
        writeAt(x1+3,ey,"GPS World: "..xyz(t.gpsWorld),colors.white); ey=ey+1
        writeAt(x1+3,ey,"GPS Local: "..xyz(t.gpsLocal),colors.white); ey=ey+1
        writeAt(x1+3,ey,"Home GPS:  "..xyz(t.gpsHome),colors.white); ey=ey+1
        writeAt(x1+3,ey,"Distance Home "..tostring(t.gpsDistanceHome or "-").." | Fuel Home "..tostring(t.gpsFuelHomeRequired or "-").." | "..(t.gpsFuelHomeSafe==true and "SAFE" or (t.gpsFuelHomeSafe==false and "LOW" or "-")),t.gpsFuelHomeSafe==false and colors.red or colors.white); ey=ey+1
        writeAt(x1+3,ey,"Pass GPS: "..tostring(t.gpsPassCheck or "-").." | Error: "..tostring(t.gpsError or "-"),colors.yellow); ey=ey+2

        local gx=t.gpsLocal and t.gpsLocal.x or nil; local gy=t.gpsLocal and t.gpsLocal.y or nil; local gz=t.gpsLocal and t.gpsLocal.z or nil
        local ex=t.expectedX; local eyy=t.expectedY; local ez=t.expectedZ
        writeAt(x1+3,ey,"VERGLEICH STATE / GPS / EXPECTED",colors.cyan); ey=ey+1
        writeAt(x1+3,ey,"STATE:    "..tostring(t.x or "-").." / "..tostring(t.y or "-").." / "..tostring(t.z or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"GPS:      "..tostring(gx or "-").." / "..tostring(gy or "-").." / "..tostring(gz or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"EXPECTED: "..tostring(ex or "-").." / "..tostring(eyy or "-").." / "..tostring(ez or "-"),colors.white); ey=ey+1
        writeAt(x1+3,ey,"GPS-STATE: "..delta(gx,gy,gz,t.x,t.y,t.z),colors.gray); ey=ey+1
        writeAt(x1+3,ey,"STATE-EXPECTED: "..delta(t.x,t.y,t.z,ex,eyy,ez),colors.gray); ey=ey+1
        writeAt(x1+3,ey,"GPS-EXPECTED: "..delta(gx,gy,gz,ex,eyy,ez),colors.gray)

        button("td_debug_close",x2-14,y2-1," SCHLIESSEN ",colors.black,colors.lightGray)
    end
    writeAt(3,h,"Info: "..uiMessage,colors.gray)
end

function resetWizard()
    wizard={name="Quarry "..nextQuarryId,length=0,width=0,startDepth=0,miningDepth=0,selected={},stage="size"}
    activeInputField=nil
end

function appendInputChar(ch)
    if not activeInputField then return end
    if not ch:match("%d") then return end
    local current=tostring(wizard[activeInputField] or 0)
    if current=="0" then current="" end
    current=current..ch
    wizard[activeInputField]=tonumber(current) or 0
end

function inputBackspace()
    if not activeInputField then return end
    local current=tostring(wizard[activeInputField] or 0)
    current=current:sub(1,-2)
    wizard[activeInputField]=tonumber(current) or 0
end

function handleMonitorNumberKey(key)
    if not activeInputField then
        uiMessage="Zuerst ein Zahlenfeld antippen"
        return
    end

    if key=="C" then
        wizard[activeInputField]=0
        return
    end

    if key=="<-" then
        inputBackspace()
        return
    end

    appendInputChar(key)
end

function toggleWizardTurtle(id)
    id=tonumber(id)
    if wizard.selected[id] then wizard.selected[id]=nil return end
    if wizardSelectedCount()>=8 then uiMessage="Maximal 8 Turtles" return end
    wizard.selected[id]=true
end

function createWizardDraft()
    local ids={};for id,v in pairs(wizard.selected) do if v then table.insert(ids,tonumber(id)) end end;table.sort(ids)
    local q,err=createQuarryDraft(wizard.name,wizard.length,wizard.width,wizard.startDepth,wizard.miningDepth,ids)
    if not q then uiMessage="Fehler: "..tostring(err);return end
    selectedQuarryId=q.id
    selectedQuarryTurtleId=nil
    basisModalTurtleId=nil
    page="quarry_detail"
    uiMessage="Quarry angelegt. Jetzt Basisplaetze 1-8 zuweisen."
end

function commandSelectedTurtle(prefix,id)
    local t=turtles[id] or {}
    local qid=turtleQuarryId(id)
    if prefix=="pause" then sendCommand(id,"pause_job",{quarryId=qid});uiMessage="Pause an #"..id
    elseif prefix=="resume" then sendCommand(id,"resume_job",{quarryId=qid});uiMessage="Weiter an #"..id
    elseif prefix=="base" then sendCommand(id,"back_to_base",{quarryId=qid});uiMessage="Base an #"..id
    elseif prefix=="service" then sendCommand(id,"service_then_base",{quarryId=qid});uiMessage="Service an #"..id
    elseif prefix=="abort" then sendCommand(id,"abort_job",{quarryId=qid});uiMessage="Abbruch an #"..id end
end

function commandAll(q,cmd)
    for _,id in ipairs(q.turtleIds or {}) do sendCommand(id,cmd,{quarryId=q.id}) end
end

function drawLoop()
    while true do
        retryPendingStarts()
        if page=="quarry_list" then drawQuarryList()
        elseif page=="basis_window" then drawBasisWindow()
        elseif page=="quarry_new" then drawNewQuarry()
        elseif page=="quarry_detail" then drawQuarryDetail()
        elseif page=="turtle_list" then drawTurtleList()
        elseif page=="turtle_detail" then drawTurtleDetail()
        elseif page=="gps_overview" then drawGpsOverview()
        else page="quarry_list" end
        drawErrorPopup()
        sleep(0.35)
    end
end

function discoveryLoop()
    while true do
        rednet.broadcast({
            type="fleet_command",
            command="discover",
            controller=os.getComputerID()
        },COMMAND_PROTOCOL)
        sleep(5)
    end
end


-- ============================================================
-- TOUCH HANDLER SPLIT
-- CC:Tweaked/Lua hat ein Limit fuer Upvalues pro Funktion.
-- Der alte monolithische eventLoop() hatte durch die vielen UI-Zustaende
-- mehr als 60 Upvalues und konnte deshalb gar nicht kompiliert werden.
-- Die Bedienlogik ist jetzt auf mehrere kleine Handler verteilt.
-- ============================================================

function handleErrorTouch(id)
    local errTid,errStatus,errDetail=currentError()
    local errKey=errStatus and (
        tostring(errTid or "Q").."|"..
        tostring(errStatus).."|"..
        tostring(errDetail or "")
    ) or nil

    if id=="error_popup_close" and errKey then
        errorPopupDismissedKey=errKey
        uiMessage="Fehlerfenster geschlossen"
        return true
    elseif id=="error_popup_debug" and errTid then
        selectedTurtleId=errTid
        selectedQuarryTurtleId=errTid
        turtleDetailReturnPage=page
        gpsMapWindow=false
        basisAssignWindow=false
        turtleManageWindow=false
        page="turtle_detail"
        debugGpsWindow=true
        errorPopupDismissedKey=errKey
        uiMessage="Debug fuer Turtle #"..errTid
        return true
    end

    return false
end

function handleBasisSlotModalTouch(id)
    if not (basisSlotTurtleSelectWindow and page=="basis_window") then return false end

    local q=quarryById(selectedQuarryId)

    if id=="basis_slot_turtle_close" then
        basisSlotTurtleSelectWindow=false
        uiMessage="Turtle-Auswahl geschlossen"
    elseif id=="basis_slot_turtle_page_prev" then
        basisSlotTurtleSelectPage=math.max(1,basisSlotTurtleSelectPage-1)
    elseif id=="basis_slot_turtle_page_next" then
        basisSlotTurtleSelectPage=basisSlotTurtleSelectPage+1
    elseif id=="basis_slot_clear" and q and basisLayoutSelectedSlot~=nil then
        local tid=turtleAtBase(q,basisLayoutSelectedSlot)
        if tid then clearBase(tid,selectedQuarryId) end
        basisSlotTurtleSelectWindow=false
        uiMessage="Basis "..(basisLayoutSelectedSlot+1).." ist jetzt frei"
    elseif id and id:match("^basis_slot_pick_turtle_%d+$") and q and basisLayoutSelectedSlot~=nil then
        local tid=tonumber(id:match("(%d+)$"))
        local t=turtles[tid]

        if not quarryHasTurtle(q,tid) or not t or not online(t) then
            uiMessage="Turtle #"..tid.." ist nicht aktiv in dieser Quarry"
        else
            local slot=basisLayoutSelectedSlot
            local oldOccupant=turtleAtBase(q,slot)

            if oldOccupant and tonumber(oldOccupant)~=tid then
                q.bases[tonumber(oldOccupant)]=nil
            end

            q.bases[tid]=slot
            saveState()
            basisSlotTurtleSelectWindow=false
            uiMessage="#"..tid.." -> Basis "..(slot+1)
        end
    end

    return true
end

function handleGpsBaseModalTouch(id)
    if not (gpsBaseSelectWindow and page=="basis_window") then return false end

    local q=quarryById(selectedQuarryId)

    if id=="basis_gps_select_close" then
        gpsBaseSelectWindow=false
        uiMessage="GPS-Basis-Auswahl geschlossen"
    elseif id=="basis_gps_page_prev" then
        gpsBaseSelectPage=math.max(1,gpsBaseSelectPage-1)
    elseif id=="basis_gps_page_next" then
        gpsBaseSelectPage=gpsBaseSelectPage+1
    elseif id and id:match("^basis_gps_pick_%d+$") and q then
        local bid=tonumber(id:match("(%d+)$"))
        q.gpsBaseId=bid
        saveState()
        gpsBaseSelectWindow=false
        uiMessage="Quarry #"..q.id.." -> GPS-Basis "..bid
    end

    return true
end

function handleGpsMapModalTouch(id)
    if not (gpsMapWindow and page=="quarry_detail") then return false end

    if id=="gps_map_close" then
        gpsMapWindow=false
        uiMessage="GPS-Karte geschlossen"
    elseif id=="gps_map_page_prev" then
        gpsMapPage=math.max(1,gpsMapPage-1)
    elseif id=="gps_map_page_next" then
        gpsMapPage=gpsMapPage+1
    elseif id and (id:match("^gps_open_turtle_%d+$") or id:match("^gps_map_marker_%d+$")) then
        local tid=tonumber(id:match("(%d+)$"))
        selectedTurtleId=tid
        selectedQuarryTurtleId=tid
        turtleDetailReturnPage="quarry_detail"
        gpsMapWindow=false
        debugGpsWindow=false
        page="turtle_detail"
    end

    return true
end

function handleGpsOverviewModalTouch(id)
    if page~="gps_overview" then return false end

    if gpsErrorDetailTurtleId then
        if id=="gps_error_detail_close" then
            gpsErrorDetailTurtleId=nil
            uiMessage="GPS-Fehlerdetails geschlossen"
        end
        return true
    end

    if gpsStationDetailId then
        if id=="gps_station_detail_close" then
            gpsStationDetailId=nil
            gpsStationDetailPage=1
            uiMessage="GPS-Stationsdetails geschlossen"
        elseif id=="gps_station_detail_page_prev" then
            gpsStationDetailPage=math.max(1,gpsStationDetailPage-1)
        elseif id=="gps_station_detail_page_next" then
            gpsStationDetailPage=gpsStationDetailPage+1
        elseif id and id:match("^gps_detail_turtle_%d+$") then
            selectedTurtleId=tonumber(id:match("(%d+)$"))
            turtleDetailReturnPage="gps_overview"
            gpsStationDetailId=nil
            debugGpsWindow=true
            page="turtle_detail"
            uiMessage="GPS-Debug Turtle #"..selectedTurtleId
        elseif id and id:match("^gps_error_turtle_%d+$") then
            gpsErrorDetailTurtleId=tonumber(id:match("(%d+)$"))
            uiMessage="GPS-Fehler Turtle #"..gpsErrorDetailTurtleId
        end
        return true
    end

    return false
end

function handleDebugModalTouch(id)
    if not (debugGpsWindow and page=="turtle_detail") then return false end

    if id=="td_debug_close" then
        debugGpsWindow=false
        uiMessage="Debug/GPS geschlossen"
    end
    return true
end

function handleDeleteModalTouch(id)
    if not deleteConfirmQuarryId then return false end

    if id=="modal_delete_yes" then
        local qid=deleteConfirmQuarryId
        local ok,err=deleteQuarry(qid)
        uiMessage=ok and ("Quarry #"..tostring(qid).." geloescht") or tostring(err)
    elseif id=="modal_delete_no" then
        deleteConfirmQuarryId=nil
        uiMessage="Loeschen abgebrochen"
    end

    return true
end

function handleBasisAssignModalTouch(id)
    if not (basisAssignWindow and page=="quarry_detail") then return false end

    local q=quarryById(selectedQuarryId)

    if id and id:match("^basis_pick_turtle_%d+$") then
        basisAssignSelectedId=tonumber(id:match("(%d+)$"))
        uiMessage="Turtle #"..basisAssignSelectedId.." ausgewaehlt"
    elseif id and id:match("^basis_assign_slot_%d+$") then
        if not basisAssignSelectedId then
            uiMessage="Zuerst eine Turtle auswaehlen"
        else
            local slot=tonumber(id:match("(%d+)$"))
            local tid=basisAssignSelectedId
            local ok,err=setBase(tid,slot-1,selectedQuarryId)
            if ok then
                uiMessage="#"..tid.." -> Basis "..slot
            else
                uiMessage=tostring(err)
            end
        end
    elseif id=="basis_gps_minus" and q and (q.status=="KONFIGURATION" or q.status=="STARTFEHLER") then
        q.gpsBaseId=math.max(1,(tonumber(q.gpsBaseId) or tonumber(q.id) or 1)-1)
        saveState()
        uiMessage="GPS-Basis fuer Quarry #"..q.id.." -> "..q.gpsBaseId
    elseif id=="basis_gps_plus" and q and (q.status=="KONFIGURATION" or q.status=="STARTFEHLER") then
        q.gpsBaseId=(tonumber(q.gpsBaseId) or tonumber(q.id) or 1)+1
        saveState()
        uiMessage="GPS-Basis fuer Quarry #"..q.id.." -> "..q.gpsBaseId
    elseif id=="basis_assign_close" then
        basisAssignWindow=false
        basisAssignSelectedId=nil
        uiMessage="Basiszuweisung geschlossen"
    end

    return true
end

function handleTurtleManageModalTouch(id)
    if not (turtleManageWindow and page=="quarry_detail") then return false end

    local q=quarryById(selectedQuarryId)

    if id and id:match("^manage_turtle_%d+$") then
        local tid=tonumber(id:match("(%d+)$"))
        local adding=not quarryHasTurtle(q,tid)
        local ok,err=toggleQuarryTurtle(q,tid)

        if ok then
            uiMessage=(adding and "Hinzugefuegt: #" or "Entfernt: #")..tid
        else
            uiMessage=tostring(err)
        end
    elseif id=="turtle_manage_close" then
        turtleManageWindow=false
        uiMessage="Turtle-Verwaltung geschlossen"
    end

    return true
end

function handleCompletedTouch(id)
    if id=="completed_new_quarry" then
        page="quarry_new"
        wizard={
            stage="size",
            length=0,
            width=0,
            startDepth=0,
            miningDepth=0,
            selected={}
        }
        activeInputField=nil
        selectedQuarryId=nil
        uiMessage="Neue Quarry anlegen"
        return true
    elseif id=="completed_back" then
        page="quarry_list"
        selectedQuarryId=nil
        uiMessage="Quarry abgeschlossen"
        return true
    end

    return false
end

function handlePagerTouch(id)
    if id=="quarry_detail_page_prev" then
        quarryDetailPage=math.max(1,quarryDetailPage-1)
    elseif id=="quarry_detail_page_next" then
        quarryDetailPage=quarryDetailPage+1
    elseif id=="basis_assign_page_prev" then
        basisAssignPage=math.max(1,basisAssignPage-1)
    elseif id=="basis_assign_page_next" then
        basisAssignPage=basisAssignPage+1
    elseif id=="turtle_manage_page_prev" then
        turtleManagePage=math.max(1,turtleManagePage-1)
    elseif id=="turtle_manage_page_next" then
        turtleManagePage=turtleManagePage+1
    elseif id=="basis_overview_page_prev" then
        basisOverviewPage=math.max(1,basisOverviewPage-1)
    elseif id=="basis_overview_page_next" then
        basisOverviewPage=basisOverviewPage+1
    elseif id=="gps_overview_page_prev" then
        gpsOverviewPage=math.max(1,gpsOverviewPage-1)
        uiMessage="GPS-Seite "..gpsOverviewPage
    elseif id=="gps_overview_page_next" then
        gpsOverviewPage=gpsOverviewPage+1
        uiMessage="GPS-Seite "..gpsOverviewPage
    elseif id=="turtles_page_prev" then
        turtleListPage=math.max(1,turtleListPage-1)
        uiMessage="Turtle-Seite "..turtleListPage
    elseif id=="turtles_page_next" then
        turtleListPage=turtleListPage+1
        uiMessage="Turtle-Seite "..turtleListPage
    elseif id=="quarries_page_prev" then
        quarryListPage=math.max(1,quarryListPage-1)
        uiMessage="Quarry-Seite "..quarryListPage
    elseif id=="quarries_page_next" then
        quarryListPage=quarryListPage+1
        uiMessage="Quarry-Seite "..quarryListPage
    else
        return false
    end

    return true
end

function handleGpsOverviewTouch(id)
    if page~="gps_overview" then return false end

    if id=="gps_error_summary_open" then
        local firstErr=nil
        for _,tid in ipairs(allKnownIds()) do
            local t=turtles[tid] or {}
            if t.gpsError and tostring(t.gpsError)~="" then
                firstErr=tid
                break
            end
        end

        if firstErr then
            gpsErrorDetailTurtleId=firstErr
            uiMessage="GPS-Fehler Turtle #"..firstErr
        else
            uiMessage="Keine GPS-Fehler vorhanden"
        end
        return true
    elseif id and id:match("^gps_error_turtle_%d+$") then
        gpsErrorDetailTurtleId=tonumber(id:match("(%d+)$"))
        uiMessage="GPS-Fehler Turtle #"..gpsErrorDetailTurtleId
        return true
    elseif id and id:match("^gps_station_open_%d+$") then
        gpsStationDetailId=tonumber(id:match("(%d+)$"))
        gpsStationDetailPage=1
        uiMessage="GPS Station #"..gpsStationDetailId.." Details"
        return true
    end

    return false
end

function handleNavigationTouch(id)
    if id and id:match("^delete_quarry_%d+$") then
        deleteConfirmQuarryId=tonumber(id:match("(%d+)$"))
        uiMessage="Loeschen bestaetigen"
    elseif id=="delete_current_quarry" then
        deleteConfirmQuarryId=selectedQuarryId
        uiMessage="Loeschen bestaetigen"
    elseif id=="tab_quarries" then
        page="quarry_list"
        quarryListPage=1
        gpsStationDetailId=nil
        gpsErrorDetailTurtleId=nil
        basisModalTurtleId=nil
        basisAssignWindow=false
        basisAssignSelectedId=nil
        turtleManageWindow=false
    elseif id=="tab_turtles" then
        page="turtle_list"
        turtleListPage=1
        gpsStationDetailId=nil
        gpsErrorDetailTurtleId=nil
        basisModalTurtleId=nil
        basisAssignWindow=false
        basisAssignSelectedId=nil
        turtleManageWindow=false
    elseif id=="tab_gps" then
        page="gps_overview"
        gpsOverviewPage=1
        gpsStationDetailId=nil
        gpsErrorDetailTurtleId=nil
        debugGpsWindow=false
        gpsMapWindow=false
        basisAssignWindow=false
        turtleManageWindow=false
        uiMessage="GPS-Uebersicht"
    elseif id=="back_quarries" then
        page="quarry_list"
        gpsMapWindow=false
        basisModalTurtleId=nil
        basisAssignWindow=false
        basisAssignSelectedId=nil
        turtleManageWindow=false
    elseif id=="back_to_quarry" then
        gpsMapWindow=false
        gpsBaseSelectWindow=false
        basisSlotTurtleSelectWindow=false
        page=selectedQuarryId and "quarry_detail" or "quarry_list"
        basisLayoutSelectedSlot=nil
    elseif id=="back_turtles" then
        debugGpsWindow=false
        page=turtleDetailReturnPage
    elseif id=="recover_quarries" then
        local n=recoverQuarriesFromTelemetry()
        if n>0 then
            quarryListPage=1
            uiMessage=n.." Quarry(s) aus Turtle-Telemetrie wiederhergestellt"
        else
            uiMessage="Keine verlorene laufende Quarry in der Telemetrie gefunden"
        end
    elseif id=="new_quarry" then
        resetWizard()
        page="quarry_new"
    elseif id=="basis_window" then
        page="basis_window"
        basisLayoutSelectedSlot=nil
        basisOverviewPage=1
        basisSlotTurtleSelectWindow=false
        gpsBaseSelectWindow=false
    elseif id and id:match("^open_quarry_%d+$") then
        selectedQuarryId=tonumber(id:match("(%d+)$"))
        selectedQuarryTurtleId=nil
        page="quarry_detail"
    else
        return false
    end

    return true
end

function handleBasisWindowTouch(id)
    if page~="basis_window" then return false end

    local q=quarryById(selectedQuarryId)

    if id and id:match("^layout_slot_%d+$") then
        basisLayoutSelectedSlot=tonumber(id:match("(%d+)$"))-1
        basisSlotTurtleSelectPage=1
        basisSlotTurtleSelectWindow=true
        gpsBaseSelectWindow=false
        uiMessage="Basis "..(basisLayoutSelectedSlot+1)..": Turtle auswaehlen"
    elseif id and id:match("^layout_assign_turtle_%d+$") then
        if basisLayoutSelectedSlot==nil then
            uiMessage="Zuerst Basisplatz auswaehlen"
        else
            local tid=tonumber(id:match("(%d+)$"))
            local ok,err=setBase(tid,basisLayoutSelectedSlot,selectedQuarryId)
            uiMessage=ok and ("#"..tid.." -> Basis "..(basisLayoutSelectedSlot+1)) or tostring(err)
        end
    elseif id=="layout_clear_slot" and basisLayoutSelectedSlot~=nil then
        local tid=turtleAtBase(q,basisLayoutSelectedSlot)
        if tid then
            clearBase(tid,selectedQuarryId)
            uiMessage="Basis "..(basisLayoutSelectedSlot+1).." ist jetzt frei"
        end
    elseif id=="basis_gps_station_open" and q then
        gpsBaseSelectPage=1
        gpsBaseSelectWindow=true
        basisSlotTurtleSelectWindow=false
        uiMessage="Aktive GPS Station fuer Quarry #"..q.id.." auswaehlen"
    elseif id and id:match("^basis_worker_detail_%d+$") then
        selectedTurtleId=tonumber(id:match("(%d+)$"))
        turtleDetailReturnPage="basis_window"
        debugGpsWindow=false
        page="turtle_detail"
    else
        return false
    end

    return true
end

function handleQuarryNewTouch(id)
    if page~="quarry_new" then return false end

    if id and id:match("^field_") then
        activeInputField=id:sub(7)
        uiMessage="Eingabe: "..activeInputField
    elseif id and id:match("^num_") and wizard.stage=="size" then
        handleMonitorNumberKey(id:sub(5))
    elseif id=="wizard_next" then
        if wizard.length>0 and wizard.width>0 and wizard.miningDepth>0 and wizard.startDepth>=0 then
            wizard.stage="turtles"
            activeInputField=nil
        end
    elseif id=="wizard_back" then
        wizard.stage="size"
    elseif id and id:match("^wiz_turtle_%d+$") then
        toggleWizardTurtle(id:match("(%d+)$"))
    elseif id=="create_draft" then
        createWizardDraft()
    else
        return false
    end

    return true
end

function handleQuarryDetailTouch(id)
    if page~="quarry_detail" then return false end

    local q=quarryById(selectedQuarryId)

    if id and id:match("^q_detail_%d+$") then
        local clicked=tonumber(id:match("(%d+)$"))
        selectedTurtleId=clicked
        debugGpsWindow=false
        selectedQuarryTurtleId=clicked
        turtleDetailReturnPage="quarry_detail"
        page="turtle_detail"
    elseif id=="basis_assign_open" then
        basisAssignPage=1
        basisAssignWindow=true
        basisAssignSelectedId=nil
        uiMessage="Turtle und danach Basisplatz auswaehlen"
    elseif id=="turtle_manage_open" then
        turtleManagePage=1
        turtleManageWindow=true
        uiMessage="Turtles fuer Quarry #"..q.id.." verwalten"
    elseif id=="gps_map_open" and q then
        gpsMapWindow=true
        gpsMapPage=1
        uiMessage="GPS-Karte - nur Anzeige"
    elseif id=="gps_base_minus" and q and (q.status=="KONFIGURATION" or q.status=="STARTFEHLER") then
        q.gpsBaseId=math.max(1,(tonumber(q.gpsBaseId) or tonumber(q.id) or 1)-1)
        saveState()
        uiMessage="GPS-Basis "..q.gpsBaseId
    elseif id=="gps_base_plus" and q and (q.status=="KONFIGURATION" or q.status=="STARTFEHLER") then
        q.gpsBaseId=(tonumber(q.gpsBaseId) or tonumber(q.id) or 1)+1
        saveState()
        uiMessage="GPS-Basis "..q.gpsBaseId
    elseif id=="start_selected_quarry" and q then
        local ok,err=startQuarry(q)
        uiMessage=ok and ("Quarry #"..q.id.." gestartet") or ("Nicht startklar: "..tostring(err))
    elseif id=="pause_all" and q then
        commandAll(q,"pause_job")
        uiMessage="Alle pausiert"
    elseif id=="resume_all" and q then
        commandAll(q,"resume_job")
        uiMessage="Alle fortgesetzt"
    elseif id=="base_all" and q then
        commandAll(q,"back_to_base")
        uiMessage="Alle zur Basis"
    elseif selectedQuarryTurtleId then
        if id=="q_pause" then
            commandSelectedTurtle("pause",selectedQuarryTurtleId)
        elseif id=="q_resume" then
            commandSelectedTurtle("resume",selectedQuarryTurtleId)
        elseif id=="q_base" then
            commandSelectedTurtle("base",selectedQuarryTurtleId)
        elseif id=="q_service" then
            commandSelectedTurtle("service",selectedQuarryTurtleId)
        elseif id=="q_abort" then
            commandSelectedTurtle("abort",selectedQuarryTurtleId)
        else
            return false
        end
    else
        return false
    end

    return true
end

function handleTurtleTouch(id)
    if page=="turtle_list" and id and id:match("^open_turtle_%d+$") then
        selectedTurtleId=tonumber(id:match("(%d+)$"))
        debugGpsWindow=false
        turtleDetailReturnPage="turtle_list"
        page="turtle_detail"
        return true
    elseif page=="turtle_detail" and selectedTurtleId then
        if id=="td_debug" then
            debugGpsWindow=true
            uiMessage="Debug/GPS - nur Anzeige"
        elseif id=="td_pause" then
            commandSelectedTurtle("pause",selectedTurtleId)
        elseif id=="td_resume" then
            commandSelectedTurtle("resume",selectedTurtleId)
        elseif id=="td_base" then
            commandSelectedTurtle("base",selectedTurtleId)
        elseif id=="td_service" then
            commandSelectedTurtle("service",selectedTurtleId)
        elseif id=="td_abort" then
            commandSelectedTurtle("abort",selectedTurtleId)
        else
            return false
        end
        return true
    end

    return false
end

function handleMonitorTouch(xPos,yPos)
    local id=hit(xPos,yPos)

    if handleErrorTouch(id) then return end
    if handleBasisSlotModalTouch(id) then return end
    if handleGpsBaseModalTouch(id) then return end
    if handleGpsMapModalTouch(id) then return end
    if handleGpsOverviewModalTouch(id) then return end
    if handleDebugModalTouch(id) then return end
    if handleDeleteModalTouch(id) then return end
    if handleBasisAssignModalTouch(id) then return end
    if handleTurtleManageModalTouch(id) then return end
    if handleCompletedTouch(id) then return end
    if handlePagerTouch(id) then return end
    if handleGpsOverviewTouch(id) then return end
    if handleNavigationTouch(id) then return end
    if handleBasisWindowTouch(id) then return end
    if handleQuarryNewTouch(id) then return end
    if handleQuarryDetailTouch(id) then return end
    handleTurtleTouch(id)
end

function eventLoop()
    while true do
        local ev,a,b,c=os.pullEvent()

        if ev=="rednet_message" then
            local sender,msg,protocol=a,b,c
            if type(msg)=="table" then
                if protocol==STATUS_PROTOCOL then
                    handleStatus(sender,msg)
                elseif protocol==REGISTRY_PROTOCOL then
                    handleRegistry(sender,msg)
                elseif protocol==GPS_HOST_PROTOCOL then
                    handleGpsHost(sender,msg)
                end
            end
        elseif ev=="monitor_touch" then
            handleMonitorTouch(b,c)
        elseif ev=="char" and page=="quarry_new" and wizard.stage=="size" then
            appendInputChar(a)
        elseif ev=="key" and page=="quarry_new" and wizard.stage=="size" then
            if a==keys.backspace then
                inputBackspace()
            elseif a==keys.enter then
                activeInputField=nil
            end
        end
    end
end

-- Optional generic heartbeat for OTHER turtle programs:
-- rednet.broadcast({program="Tree Farm",label=os.getComputerLabel(),status="IDLE",fuel=turtle.getFuelLevel()}, "atm10_turtle_registry")
-- Quarry workers already register automatically through STATUS_PROTOCOL.

term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1,1)
print("========================================")
print(" ATM10 FLEET CONTROL CENTER GESTARTET")
print(" Version: v"..VERSION)
print("========================================")
print("")
print("Monitor: OK")
print("Wireless Modem: "..tostring(modemName))
print("Computer ID: #"..os.getComputerID())
print("")
print("Bedienung: komplett per Advanced Monitor")
print("Status: BEREIT")

-- Startbildschirm bleibt sichtbar, bis START angeklickt wird.
-- NUR der Startbildschirm wurde erweitert: Skalierung kann hier mit - / +
-- in 0.5-Schritten geaendert werden. Der Rest des Programms bleibt unveraendert.
monitor.setBackgroundColor(colors.black)
monitor.setTextColor(colors.white)
monitor.clear()

local startupScale=monitor.getTextScale and monitor.getTextScale() or 0.5
mw,mh=monitor.getSize()
local startupButtons={}

function applyStartupScale(value)
    value=math.max(0.5,math.min(5,tonumber(value) or 0.5))
    value=math.floor(value*2+0.5)/2
    monitor.setTextScale(value)
    startupScale=value
    mw,mh=monitor.getSize()
end

function bootLine(y,text,color)
    if y>=1 and y<=mh then
        monitor.setCursorPos(2,y)
        monitor.setTextColor(color or colors.white)
        monitor.setBackgroundColor(colors.black)
        monitor.write(tostring(text):sub(1,math.max(0,mw-2)))
    end
end

function startupButton(id,x,y,label,fg,bg)
    if y<1 or y>mh or x>mw then return end
    label=tostring(label)
    if x+#label-1>mw then label=label:sub(1,math.max(0,mw-x+1)) end
    if label=="" then return end
    monitor.setCursorPos(x,y)
    monitor.setTextColor(fg or colors.white)
    monitor.setBackgroundColor(bg or colors.gray)
    monitor.write(label)
    startupButtons[id]={x1=x,x2=x+#label-1,y1=y,y2=y}
    monitor.setTextColor(colors.white)
    monitor.setBackgroundColor(colors.black)
end

function startupHit(x,y)
    for id,b in pairs(startupButtons) do
        if x>=b.x1 and x<=b.x2 and y>=b.y1 and y<=b.y2 then return id end
    end
end

function drawStartupScreen()
    mw,mh=monitor.getSize()
    startupButtons={}
    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
    monitor.clear()

    local title="ATM10 FLEET CONTROL CENTER"
    local titleX=math.max(2,math.floor((mw-#title)/2)+1)
    writeAt(titleX,2,title,colors.cyan)
    local sub="QUARRY CONTROL  |  v"..VERSION.."  |  by Hxskyy09"
    writeAt(math.max(2,math.floor((mw-#sub)/2)+1),3,sub,colors.gray)
    writeAt(2,5,string.rep("-",math.max(1,mw-3)),colors.gray)

    -- Live-Fleet-Telemetrie schon vor dem Start.
    local known=allKnownIds()
    local live,mining,paused,errors,fuelWarn,notStop=0,0,0,0,0,0
    local coalTotal,effectiveTotal=0,0
    for _,id in ipairs(known) do
        local t=turtles[id]
        if online(t) then live=live+1 end
        local st=tostring(t and t.status or "")
        if st:find("Mining",1,true) then mining=mining+1 end
        if st:find("PAUS",1,true) then paused=paused+1 end
        if st:find("NOT-STOP",1,true) then notStop=notStop+1 end
        if st:find("FEHLER",1,true) or st:find("NOT-STOP",1,true) then errors=errors+1 end
        if t and t.gpsFuelHomeSafe==false then fuelWarn=fuelWarn+1 end
        coalTotal=coalTotal+(tonumber(t and t.coal) or 0)
        effectiveTotal=effectiveTotal+(tonumber(t and t.effectiveFuel) or 0)
    end

    local qTotal,qActive,qReady,qFinished=0,0,0,0
    for _,q in pairs(quarries) do
        qTotal=qTotal+1
        local st=quarryState(q)
        if st=="AKTIV" or st=="RUNNING" or st=="STARTING" then qActive=qActive+1 end
        if st=="KONFIGURATION" then qReady=qReady+1 end
        if st=="ABGESCHLOSSEN" then qFinished=qFinished+1 end
    end

    local gb,gh,ge,gok=gpsFleetSummary()
    local serviceHolder=service.holder and ("#"..tostring(service.holder.tid)) or "FREI"
    local queueCount=#(service.queue or {})

    -- Zwei klar getrennte Telemetrie-Bloecke, damit der Bildschirm wie ein echter Boot-/Statusscreen wirkt.
    local top=7
    local gap=2
    local boxW=math.max(24,math.floor((mw-6-gap)/2))
    local left1=2
    local right1=math.min(mw-2,left1+boxW)
    local left2=right1+gap+1
    local right2=mw-2
    local boxBottom=math.min(mh-9,17)

    drawPanel(left1,top,right1,boxBottom,"FLEET STATUS")
    drawMetric(left1+3,top+2,"Quarries:",qTotal,colors.white)
    drawMetric(left1+3,top+3,"Aktiv:",qActive,qActive>0 and colors.lime or colors.gray)
    drawMetric(left1+3,top+4,"Bereit:",qReady,qReady>0 and colors.cyan or colors.gray)
    drawMetric(left1+3,top+5,"Fertig:",qFinished,qFinished>0 and colors.lime or colors.gray)
    drawMetric(left1+3,top+7,"Turtles:",live.."/"..#known.." online",live>0 and colors.lime or colors.gray)
    drawMetric(left1+3,top+8,"Mining:",mining,mining>0 and colors.lime or colors.gray)
    if top+9<boxBottom then drawMetric(left1+3,top+9,"Pause:",paused,paused>0 and colors.yellow or colors.gray) end

    drawPanel(left2,top,right2,boxBottom,"SYSTEM / TELEMETRIE")
    drawMetric(left2+3,top+2,"GPS-Basen:",gb,gb>0 and colors.cyan or colors.gray)
    drawMetric(left2+3,top+3,"GPS-Hosts:",gh.."/"..ge,gb>0 and (gok and colors.lime or colors.yellow) or colors.red)
    drawMetric(left2+3,top+4,"Service:",serviceHolder,service.holder and colors.yellow or colors.lime)
    drawMetric(left2+3,top+5,"Queue:",queueCount,queueCount>0 and colors.yellow or colors.gray)
    drawMetric(left2+3,top+7,"Fehler:",errors,errors>0 and colors.red or colors.lime)
    drawMetric(left2+3,top+8,"NOT-STOP:",notStop,notStop>0 and colors.red or colors.gray)
    if top+9<boxBottom then drawMetric(left2+3,top+9,"Fuel-Warn:",fuelWarn,fuelWarn>0 and colors.yellow or colors.gray) end

    local infoY=boxBottom+2
    if infoY<=mh-7 then
        writeAt(3,infoY,"Computer #"..os.getComputerID().."  |  Monitor "..mw.."x"..mh.."  |  Modem "..tostring(modemName),colors.lightGray)
        if infoY+1<=mh-7 then
            writeAt(3,infoY+1,"Fleet Fuel effektiv "..math.floor(effectiveTotal).."  |  Kohle "..coalTotal,colors.lightGray)
        end
    end

    local scaleY=math.max(infoY+3,mh-5)
    if scaleY>mh-3 then scaleY=mh-3 end
    writeAt(3,scaleY,"Skalierung "..string.format("%.1f",startupScale).."x",colors.white)
    startupButton("scale_minus",18,scaleY,"  -  ",colors.black,colors.lightGray)
    startupButton("scale_plus",25,scaleY,"  +  ",colors.black,colors.lightGray)

    local statusText=errors>0 and ("WARNUNG: "..errors.." FEHLER") or "SYSTEM BEREIT"
    writeAt(math.max(3,mw-#statusText-2),scaleY,statusText,errors>0 and colors.red or colors.lime)

    local hint="BILDSCHIRM ANTIPPEN ZUM STARTEN"
    writeAt(math.max(2,math.floor((mw-#hint)/2)+1),mh-1,hint,colors.cyan)
end

function waitForStartupTouch()
    drawStartupScreen()

    while true do
        local ev,side,x,y=os.pullEvent()
        if ev=="rednet_message" then
            local sender,msg,protocol=side,x,y
            if type(msg)=="table" then
                if protocol==GPS_HOST_PROTOCOL then handleGpsHost(sender,msg)
                elseif protocol==STATUS_PROTOCOL then handleStatus(sender,msg)
                elseif protocol==REGISTRY_PROTOCOL then handleRegistry(sender,msg) end
                drawStartupScreen()
            end
        elseif ev=="monitor_touch" then
            local id=startupHit(x,y)
            if id=="scale_minus" then
                applyStartupScale(startupScale-0.5)
                drawStartupScreen()
            elseif id=="scale_plus" then
                applyStartupScale(startupScale+0.5)
                drawStartupScreen()
            else
                -- Der komplette Startbildschirm ist die Startflaeche.
                -- Nur die beiden Skalierungsbuttons werden abgefangen.
                return
            end
        elseif ev=="monitor_resize" then
            mw,mh=monitor.getSize()
            drawStartupScreen()
        end
    end
end

waitForStartupTouch()

local shuttingDown=false

function isTermination(err)
    local s=tostring(err or "")
    return s=="Terminated"
        or s:find("Terminated",1,true)~=nil
        or s:find("bios.lua",1,true)~=nil and s:find("pullEvent",1,true)~=nil and s:find("Terminated",1,true)~=nil
end

function gracefulShutdown()
    if shuttingDown then return end
    shuttingDown=true

    if modemName then
        pcall(rednet.close,modemName)
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1,1)
    print("========================================")
    print(" ATM10 FLEET CONTROL CENTER BEENDET")
    print(" Version: v"..VERSION)
    print("========================================")
    print("")
    print("Status: SAUBER BEENDET")

    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
    monitor.clear()
    bootLine(2,"ATM10 FLEET CONTROL CENTER",colors.cyan)
    bootLine(4,"Version: v"..VERSION,colors.white)
    bootLine(6,"PROGRAMM BEENDET",colors.yellow)
end

function fatal(name,err)
    if isTermination(err) then
        gracefulShutdown()
        return
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.red)
    term.clear()
    term.setCursorPos(1,1)
    print("ATM10 FLEET CONTROL v"..VERSION)
    print("FATALER FEHLER IN "..name)
    print(tostring(err))

    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.red)
    monitor.clear()
    bootLine(2,"FATALER FEHLER - "..name,colors.red)
    bootLine(4,tostring(err),colors.white)
end

function safeDrawLoop()
    local ok,err=xpcall(drawLoop,debug.traceback)
    if not ok then fatal("GUI",err) end
end

function safeEventLoop()
    local ok,err=xpcall(eventLoop,debug.traceback)
    if not ok then fatal("EVENT",err) end
end

parallel.waitForAny(safeDrawLoop,safeEventLoop,discoveryLoop)

if not shuttingDown then
    gracefulShutdown()
end
