local OWNER = "Hxskyy09"
local REPO = "ATM10-Quarry-Suite"
local BRANCH = "main"
local BASE = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/"

local targets = {
    ["atm10_quarry_control.lua"] = "control/atm10_quarry_control.lua",
    ["atm10_quarry_turtle.lua"]  = "turtle/atm10_quarry_turtle.lua",
    ["atm10_gps_host.lua"]       = "gps/atm10_gps_host.lua",
}

local function runningRole()
    for localName, remote in pairs(targets) do
        if fs.exists(localName) then return localName, remote end
    end
    return nil, nil
end

local function download(remote, target)
    local url = BASE .. remote
    local ok, response = pcall(http.get, url)
    if not ok or not response then return false, "Download fehlgeschlagen" end
    local data = response.readAll()
    response.close()
    if not data or data == "" then return false, "Leere Datei empfangen" end
    local tmp = target .. ".update"
    local f = fs.open(tmp, "w")
    if not f then return false, "Update-Datei nicht schreibbar" end
    f.write(data)
    f.close()
    if fs.exists(target .. ".bak") then fs.delete(target .. ".bak") end
    if fs.exists(target) then fs.move(target, target .. ".bak") end
    fs.move(tmp, target)
    return true
end

term.clear(); term.setCursorPos(1,1)
print("ATM10 QUARRY SUITE - UPDATE")
print("by Hxskyy09")
print("")
local target, remote = runningRole()
if not target then
    printError("Keine installierte ATM10-Rolle erkannt.")
    return
end
print("Erkannt: " .. target)
write("Update von GitHub installieren? [J/N]: ")
local a = string.lower(read() or "")
if a ~= "j" and a ~= "y" then return end
local ok, err = download(remote, target)
if not ok then
    printError(err or "Update fehlgeschlagen")
    return
end
print("Update installiert. Backup: " .. target .. ".bak")
print("Neustart...")
sleep(2)
os.reboot()
