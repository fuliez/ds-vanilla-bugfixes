-- ============================================================================
-- entity_wake_fix.lua (v1.3.0)
-- 修复《饥荒：单机版》全 DLC（本体 / 巨人国 / 海难 / 哈姆雷特）中
-- 实体在 OnEntityWake / OnEntitySleep 回调中自毁（inst:Remove()）后，
-- 引擎仍继续唤醒其 Brain / SG / 组件导致“僵尸实体”残留与每帧刷屏卡顿的底层 Bug。
--
-- 典型触发场景与根因：
--   1. 冬末（剩余 <3 天）及春季期间，penguin.lua:OnEntityWake 在企鹅被唤醒时
--      立即调用 inst:Remove() 销毁自身（海难/哈姆雷特的 doydoy 成长替换、
--      各版本 penguin_ice 融化销毁亦存在同类唤醒自毁路径）。
--   2. data/scripts/mainfunctions.lua 的全局 OnEntityWake(guid) 在调用完
--      inst:OnEntityWake() 后未校验 inst:IsValid()，继续执行 inst:RestartBrain()、
--      SGManager:Wake() 以及各组件的 v:OnEntityWake()（含 Combat 3s 定时索敌、
--      Sleeper 定时检测，以及 DLC0002/0003 新增的 TeamAttacker:OnEntityWake）。
--   3. TeamAttacker:OnEntityWake() 无条件调用 self.inst:StartUpdatingComponent(self)，
--      将已经 Remove() 的企鹅永久重新塞回全局 UpdatingEnts；此后每帧（30 FPS）执行
--      ShouldGoHome() -> self.inst.Transform:GetWorldPosition() 触发 C++
--      "Stale Component Reference" 报错，单局数十只死企鹅可将 log.txt 刷至数百 MB，
--      在同步写/刷盘与文件系统扫描时引发每轮 1~1.8 秒、连续 2~3 次的严重主线程卡顿。
--
-- 修复机制（三层防护，日常 0.000ms 开销，不写存档）：
--   1. 全局 OnEntityWake / OnEntitySleep 有效性门禁：
--      若原函数为原版 mainfunctions.lua 实现，在每个回调节点插入 inst:IsValid()
--      早退；若已被其他 Mod 提前包装，则保留原链式调用并在唤醒期间实体失效时兜底清理。
--   2. EntityScript 原型级防僵尸门禁：
--      拦截已 retired / 无效实体的 StartUpdatingComponent、StartWallUpdatingComponent
--      与 RestartBrain；并在 Remove() 后补齐清空 NewUpdatingEnts / NewWallUpdatingEnts
--      （顺带修补原版/RoG 同帧销毁残留项）。
--   3. TeamAttacker 组件原型双保险：
--      在 OnEntityWake 与 OnUpdate 入口校验实体有效性，一旦发现失效实体立刻自愈脱队，
--      杜绝任何路径下的 Stale Component Reference 日志风暴。
-- ============================================================================

local EntityWakeFix = {}

local function IsValidEntity(inst)
    return inst ~= nil
        and not inst.retired
        and inst.IsValid ~= nil
        and inst:IsValid()
end

local function IsVanillaMainfunctionsFn(fn)
    if type(fn) ~= "function" then
        return false
    end
    local dbg = rawget(_G, "debug")
    if type(dbg) ~= "table" or type(dbg.getinfo) ~= "function" then
        return false
    end
    local info = dbg.getinfo(fn, "S")
    local src = info and info.source or ""
    return type(src) == "string" and string.find(src, "mainfunctions.lua", 1, true) ~= nil
end

local function PurgeZombieEntityState(inst)
    if inst == nil then
        return
    end

    local guid = inst.GUID
    if inst.StopBrain ~= nil then
        inst:StopBrain()
    end

    local sg_mgr = rawget(_G, "SGManager")
    if inst.sg ~= nil and sg_mgr ~= nil and sg_mgr.RemoveInstance ~= nil then
        sg_mgr:RemoveInstance(inst.sg)
    end

    if inst.CancelAllPendingTasks ~= nil then
        inst:CancelAllPendingTasks()
    end

    inst.updatecomponents = nil
    inst.wallupdatecomponents = nil

    if guid ~= nil then
        local updating = rawget(_G, "UpdatingEnts")
        if updating ~= nil then
            updating[guid] = nil
        end
        local new_updating = rawget(_G, "NewUpdatingEnts")
        if new_updating ~= nil then
            new_updating[guid] = nil
        end
        local wall_updating = rawget(_G, "WallUpdatingEnts")
        if wall_updating ~= nil then
            wall_updating[guid] = nil
        end
        local new_wall_updating = rawget(_G, "NewWallUpdatingEnts")
        if new_wall_updating ~= nil then
            new_wall_updating[guid] = nil
        end
    end
end

local function InstallGlobalWakeSleepGuards()
    if rawget(_G, "_vb_entity_wake_fix_installed") then
        return
    end
    rawset(_G, "_vb_entity_wake_fix_installed", true)

    -- 1. 守卫全局 OnEntityWake
    local old_wake = rawget(_G, "OnEntityWake")
    if type(old_wake) == "function" then
        if IsVanillaMainfunctionsFn(old_wake) then
            rawset(_G, "OnEntityWake", function(guid)
                local ents = rawget(_G, "Ents")
                local inst = ents ~= nil and ents[guid] or nil
                if not IsValidEntity(inst) then
                    return
                end

                inst:PushEvent("entitywake")
                if not IsValidEntity(inst) then
                    return
                end

                if inst.OnEntityWake ~= nil then
                    inst:OnEntityWake()
                end
                if not IsValidEntity(inst) then
                    return
                end

                if not inst:IsInLimbo() then
                    inst:RestartBrain()
                    if not IsValidEntity(inst) then
                        return
                    end
                    if inst.sg ~= nil then
                        local sg_mgr = rawget(_G, "SGManager")
                        if sg_mgr ~= nil then
                            sg_mgr:Wake(inst.sg)
                        end
                    end
                end

                if not IsValidEntity(inst) then
                    return
                end

                if inst.emitter ~= nil then
                    local emitter_mgr = rawget(_G, "EmitterManager")
                    if emitter_mgr ~= nil then
                        emitter_mgr:Wake(inst.emitter)
                    end
                end

                local components = inst.components
                if components ~= nil then
                    for _, cmp in pairs(components) do
                        if not IsValidEntity(inst) then
                            return
                        end
                        if cmp ~= nil and cmp.OnEntityWake ~= nil then
                            cmp:OnEntityWake()
                        end
                    end
                end

                if not IsValidEntity(inst) then
                    return
                end

                local get_world = rawget(_G, "GetWorld")
                local world = type(get_world) == "function" and get_world() or nil
                if world ~= nil and world.components ~= nil and world.components.globalcolourmodifier ~= nil then
                    world.components.globalcolourmodifier:Apply(inst)
                end
            end)
        else
            -- 若已有第三方 Mod 先行包装了全局 OnEntityWake，完整保留其链式调用并在实体自毁时清净僵尸状态
            rawset(_G, "OnEntityWake", function(guid)
                local ents = rawget(_G, "Ents")
                local inst = ents ~= nil and ents[guid] or nil
                if inst ~= nil and not IsValidEntity(inst) then
                    return
                end
                old_wake(guid)
                if inst ~= nil and not IsValidEntity(inst) then
                    PurgeZombieEntityState(inst)
                end
            end)
        end
    end

    -- 2. 守卫全局 OnEntitySleep
    local old_sleep = rawget(_G, "OnEntitySleep")
    if type(old_sleep) == "function" then
        if IsVanillaMainfunctionsFn(old_sleep) then
            rawset(_G, "OnEntitySleep", function(guid)
                local ents = rawget(_G, "Ents")
                local inst = ents ~= nil and ents[guid] or nil
                if not IsValidEntity(inst) then
                    return
                end

                if inst.OnEntitySleep ~= nil then
                    inst:OnEntitySleep()
                end
                if not IsValidEntity(inst) then
                    return
                end

                inst:StopBrain()

                if inst.sg ~= nil then
                    local sg_mgr = rawget(_G, "SGManager")
                    if sg_mgr ~= nil then
                        sg_mgr:Hibernate(inst.sg)
                    end
                end

                if inst.emitter ~= nil then
                    local emitter_mgr = rawget(_G, "EmitterManager")
                    if emitter_mgr ~= nil then
                        emitter_mgr:Hibernate(inst.emitter)
                    end
                end

                local components = inst.components
                if components ~= nil then
                    for _, cmp in pairs(components) do
                        if not IsValidEntity(inst) then
                            return
                        end
                        if cmp ~= nil and cmp.OnEntitySleep ~= nil then
                            cmp:OnEntitySleep()
                        end
                    end
                end
            end)
        else
            rawset(_G, "OnEntitySleep", function(guid)
                local ents = rawget(_G, "Ents")
                local inst = ents ~= nil and ents[guid] or nil
                if inst ~= nil and not IsValidEntity(inst) then
                    return
                end
                old_sleep(guid)
                if inst ~= nil and not IsValidEntity(inst) then
                    PurgeZombieEntityState(inst)
                end
            end)
        end
    end
end

local function InstallEntityScriptGuards()
    local EntityScript = rawget(_G, "EntityScript")
    if type(EntityScript) ~= "table" or rawget(EntityScript, "_vb_wake_fix_hooked") then
        return
    end
    rawset(EntityScript, "_vb_wake_fix_hooked", true)

    local old_start_updating = EntityScript.StartUpdatingComponent
    if type(old_start_updating) == "function" then
        EntityScript.StartUpdatingComponent = function(self, cmp, ...)
            if not IsValidEntity(self) then
                return
            end
            return old_start_updating(self, cmp, ...)
        end
    end

    local old_start_wall_updating = EntityScript.StartWallUpdatingComponent
    if type(old_start_wall_updating) == "function" then
        EntityScript.StartWallUpdatingComponent = function(self, cmp, ...)
            if not IsValidEntity(self) then
                return
            end
            return old_start_wall_updating(self, cmp, ...)
        end
    end

    local old_restart_brain = EntityScript.RestartBrain
    if type(old_restart_brain) == "function" then
        EntityScript.RestartBrain = function(self, ...)
            if not IsValidEntity(self) then
                return
            end
            return old_restart_brain(self, ...)
        end
    end

    local old_remove = EntityScript.Remove
    if type(old_remove) == "function" then
        EntityScript.Remove = function(self, ...)
            local guid = self ~= nil and self.GUID or nil
            local ret = old_remove(self, ...)
            if guid ~= nil then
                local new_updating = rawget(_G, "NewUpdatingEnts")
                if new_updating ~= nil then
                    new_updating[guid] = nil
                end
                local new_wall_updating = rawget(_G, "NewWallUpdatingEnts")
                if new_wall_updating ~= nil then
                    new_wall_updating[guid] = nil
                end
            end
            return ret
        end
    end
end

local function InstallTeamAttackerGuards(env)
    env.AddComponentPostInit("teamattacker", function(self)
        local mt = getmetatable(self)
        local proto = type(mt) == "table" and (type(mt.__index) == "table" and mt.__index or mt) or nil
        if type(proto) ~= "table" or rawget(proto, "_vb_teamattacker_fix_hooked") then
            return
        end
        rawset(proto, "_vb_teamattacker_fix_hooked", true)

        local old_on_wake = proto.OnEntityWake
        if type(old_on_wake) == "function" then
            proto.OnEntityWake = function(cmp, ...)
                if cmp == nil or not IsValidEntity(cmp.inst) then
                    return
                end
                return old_on_wake(cmp, ...)
            end
        end

        local old_on_update = proto.OnUpdate
        if type(old_on_update) == "function" then
            proto.OnUpdate = function(cmp, dt, ...)
                if cmp == nil or not IsValidEntity(cmp.inst) then
                    local inst = cmp ~= nil and cmp.inst or nil
                    if inst ~= nil then
                        if inst.StopUpdatingComponent ~= nil then
                            inst:StopUpdatingComponent(cmp)
                        end
                        local guid = inst.GUID
                        if guid ~= nil then
                            local updating = rawget(_G, "UpdatingEnts")
                            if updating ~= nil then
                                updating[guid] = nil
                            end
                            local new_updating = rawget(_G, "NewUpdatingEnts")
                            if new_updating ~= nil then
                                new_updating[guid] = nil
                            end
                        end
                    end
                    return
                end
                return old_on_update(cmp, dt, ...)
            end
        end
    end)
end

function EntityWakeFix.Init(env)
    InstallGlobalWakeSleepGuards()
    InstallEntityScriptGuards()
    InstallTeamAttackerGuards(env)
end

return EntityWakeFix
